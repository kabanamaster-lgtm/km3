package com.example.km_app

import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import org.schabi.newpipe.extractor.NewPipe
import org.schabi.newpipe.extractor.downloader.Downloader
import org.schabi.newpipe.extractor.downloader.Request
import org.schabi.newpipe.extractor.downloader.Response
import org.schabi.newpipe.extractor.search.SearchExtractor
import org.schabi.newpipe.extractor.services.youtube.YoutubeService
import org.schabi.newpipe.extractor.stream.StreamInfo
import org.schabi.newpipe.extractor.stream.StreamInfoItem
import java.net.HttpURLConnection
import java.net.URL

internal object NewPipeExtractorBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile private var initialized = false

    private fun ensureInitialized() {
        if (initialized) return
        synchronized(this) {
            if (!initialized) {
                NewPipe.init(KMExtractorDownloader())
                initialized = true
            }
        }
    }

    fun searchYouTube(query: String, result: MethodChannel.Result) {
        Thread {
            try {
                ensureInitialized()
                val service = NewPipe.getService("YouTube") as YoutubeService
                val queryHandler = service.getSearchQHFactory().fromQuery(query)
                val extractor: SearchExtractor = service.getSearchExtractor(queryHandler)
                extractor.fetchPage()

                val items = extractor.getInitialPage().getItems()
                    .filterIsInstance<StreamInfoItem>()
                    .take(20)
                val output = items.mapNotNull { item ->
                    val url = item.getUrl()
                    val id = Uri.parse(url).getQueryParameter("v")
                        ?: Regex("""(?:youtu\.be/|/shorts/)([A-Za-z0-9_-]{6,})""")
                            .find(url)?.groupValues?.getOrNull(1)
                    if (id.isNullOrBlank()) null else mapOf(
                        "id" to id,
                        "title" to item.getName(),
                        "uploader" to item.getUploaderName(),
                        "durationSeconds" to item.getDuration(),
                        "url" to url
                    )
                }
                mainHandler.post { result.success(output) }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error(
                        "NEWPIPE_SEARCH_FAILED",
                        error.message ?: "NewPipe search failed",
                        null
                    )
                }
            }
        }.start()
    }


    fun extractYouTubeAudio(videoId: String, result: MethodChannel.Result) {
        Thread {
            try {
                ensureInitialized()
                val info = StreamInfo.getInfo("https://www.youtube.com/watch?v=$videoId")
                val selected = info.getAudioStreams()
                    .filter { it.getContent().startsWith("http") }
                    .maxByOrNull { it.getAverageBitrate() }
                    ?: throw IllegalStateException("NewPipe não encontrou uma stream de áudio.")
                val data = mapOf(
                    "audioUrl" to selected.getContent(),
                    "audioMimeType" to (selected.getFormat()?.getMimeType() ?: ""),
                    "bitrate" to selected.getAverageBitrate()
                )
                mainHandler.post { result.success(data) }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error("NEWPIPE_AUDIO_FAILED",
                        error.message ?: "NewPipe audio extraction failed", null)
                }
            }
        }.start()
    }

    fun extractYouTubeStreams(videoId: String, maxHeight: Int, result: MethodChannel.Result) {
        Thread {
            try {
                ensureInitialized()
                val info = StreamInfo.getInfo("https://www.youtube.com/watch?v=$videoId")
                val audios = info.getAudioStreams().filter { it.getContent().startsWith("http") }
                val videoCandidates = info.getVideoOnlyStreams().filter {
                    it.getContent().startsWith("http") && it.getHeight() > 0 && it.getHeight() <= maxHeight
                }
                // Prefer 720p or better; only use a lower resolution when
                // YouTube does not provide any stream at or above 720p.
                val preferredVideo = videoCandidates.filter { it.getHeight() >= 720 }
                val videoOnly = (if (preferredVideo.isNotEmpty()) preferredVideo else videoCandidates)
                    .maxByOrNull { it.getHeight() }
                val muxedCandidates = info.getVideoStreams().filter {
                    !it.isVideoOnly() && it.getContent().startsWith("http") &&
                        it.getHeight() > 0 && it.getHeight() <= maxHeight
                }
                val preferredMuxed = muxedCandidates.filter { it.getHeight() >= 720 }
                val muxed = (if (preferredMuxed.isNotEmpty()) preferredMuxed else muxedCandidates)
                    .maxByOrNull { it.getHeight() }
                val audio = audios.maxByOrNull { it.getAverageBitrate() }
                // Escolher a maior resolução disponível. Usar muxed quando tem
                // qualidade igual/superior; caso contrário juntar vídeo+áudio
                // de alta qualidade para não limitar a imagem à resolução muxed.
                val useSeparate = videoOnly != null && audio != null &&
                    (muxed == null || videoOnly.getHeight() > muxed.getHeight())
                val data = if (useSeparate) mapOf(
                    "videoUrl" to videoOnly!!.getContent(), "audioUrl" to audio!!.getContent(),
                    "videoMimeType" to (videoOnly!!.getFormat()?.getMimeType() ?: ""),
                    "audioMimeType" to (audio!!.getFormat()?.getMimeType() ?: ""),
                    "width" to videoOnly!!.getWidth(), "height" to videoOnly!!.getHeight(), "mode" to "separate"
                ) else if (muxed != null) mapOf(
                    "videoUrl" to muxed.getContent(), "audioUrl" to "",
                    "videoMimeType" to (muxed.getFormat()?.getMimeType() ?: ""),
                    "audioMimeType" to "",
                    "width" to muxed.getWidth(), "height" to muxed.getHeight(), "mode" to "muxed"
                ) else throw IllegalStateException("NewPipe não encontrou streams compatíveis.")
                mainHandler.post { result.success(data) }
            } catch (e: Throwable) {
                mainHandler.post { result.error("NEWPIPE_STREAMS_FAILED", e.message ?: "NewPipe stream extraction failed", null) }
            }
        }.start()
    }

    fun extractYouTubeStream(
        videoId: String,
        maxHeight: Int,
        preferHls: Boolean,
        result: MethodChannel.Result
    ) {
        Thread {
            try {
                ensureInitialized()
                val videoUrl = "https://www.youtube.com/watch?v=$videoId"
                val info = StreamInfo.getInfo(videoUrl)

                val hlsUrl = try {
                    info.getHlsUrl().orEmpty()
                } catch (_: Throwable) {
                    ""
                }
                if (preferHls && hlsUrl.startsWith("https://")) {
                    mainHandler.post {
                        result.success(mapOf(
                            "url" to hlsUrl,
                            "resolution" to "adaptive",
                            "type" to "hls"
                        ))
                    }
                    return@Thread
                }

                val muxed = info.getVideoStreams()
                    .filter { !it.isVideoOnly() && it.getContent().startsWith("http") }
                val compatible = muxed.filter {
                    val height = it.getHeight()
                    height > 0 && height <= maxHeight
                }
                // Never fall back to a stream above the requested ceiling.
                val selected = compatible.maxByOrNull { it.getHeight() }

                if (selected != null) {
                    mainHandler.post {
                        result.success(mapOf(
                            "url" to selected.getContent(),
                            "resolution" to selected.getResolution(),
                            "width" to selected.getWidth(),
                            "height" to selected.getHeight(),
                            "type" to "muxed"
                        ))
                    }
                    return@Thread
                }

                mainHandler.post {
                    result.error(
                        "NEWPIPE_NO_PLAYABLE_STREAM",
                        "No muxed stream was available at or below the requested resolution",
                        null
                    )
                }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error(
                        "NEWPIPE_EXTRACT_FAILED",
                        error.message ?: "NewPipe stream extraction failed",
                        null
                    )
                }
            }
        }.start()
    }

    private class KMExtractorDownloader : Downloader() {
        override fun execute(request: Request): Response {
            val connection = URL(request.url()).openConnection() as HttpURLConnection
            connection.requestMethod = request.httpMethod()
            connection.connectTimeout = 15000
            connection.readTimeout = 20000
            connection.instanceFollowRedirects = true

            request.headers().forEach { (name, values) ->
                if (values.isNotEmpty()) {
                    connection.setRequestProperty(name, values.joinToString(","))
                }
            }

            val payload = request.dataToSend()
            if (payload != null && payload.isNotEmpty()) {
                connection.doOutput = true
                connection.outputStream.use { it.write(payload) }
            }

            return try {
                val status = connection.responseCode
                val stream = if (status >= 400) connection.errorStream else connection.inputStream
                val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
                val headers = connection.headerFields.entries
                    .filter { it.key != null && it.value != null }
                    .associate { it.key!! to it.value!! }
                Response(
                    status,
                    connection.responseMessage ?: "",
                    headers,
                    body,
                    connection.url.toString()
                )
            } finally {
                connection.disconnect()
            }
        }
    }
}
