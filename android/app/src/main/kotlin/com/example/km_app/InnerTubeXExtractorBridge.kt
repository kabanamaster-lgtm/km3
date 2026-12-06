package com.example.km_app

import android.os.Handler
import android.os.Looper
import com.metrolist.innertubex.InnerTube
import com.metrolist.innertubex.cipher.PlayerConfigRepository
import com.metrolist.innertubex.cipher.RemotePlayerConfigStore
import com.metrolist.innertubex.cipher.YouTubeCipherService
import com.metrolist.innertubex.extraction.AudioQuality
import com.metrolist.innertubex.extraction.ContentHints
import com.metrolist.innertubex.extraction.InnerTubeExtractor
import com.metrolist.innertubex.extraction.YtConfigParserImpl
import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.plugins.contentnegotiation.ContentNegotiation
import io.ktor.serialization.kotlinx.json.json
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import io.flutter.plugin.common.MethodChannel

internal object InnerTubeXExtractorBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val httpClient by lazy {
        HttpClient(OkHttp) {
            install(ContentNegotiation) { json(Json { ignoreUnknownKeys = true }) }
        }
    }
    private val innerTube by lazy { InnerTube(httpClient) }
    private val extractor by lazy {
        val configStore = RemotePlayerConfigStore(httpClient, PlayerConfigRepository.disabled())
        val cipher = YouTubeCipherService(httpClient, configStore)
        val parser = YtConfigParserImpl(httpClient, innerTube, configStore, cipherService = cipher)
        InnerTubeExtractor(configParser = parser, cipherService = cipher, innerTube = innerTube)
    }

    fun extractAudio(videoId: String, result: MethodChannel.Result) {
        Thread {
            try {
                val data = runBlocking(Dispatchers.IO) {
                    withTimeout(35_000L) {
                        val stream = extractor.extract(
                            videoId = videoId,
                            hints = ContentHints(wantVideo = false).withStreamCapabilities(
                                allowHls = true, allowSabr = false, allowBoundedRange = false,
                                allowProgressive = true, allowWebmVideo = false
                            ),
                            audioQuality = AudioQuality.HIGH
                        ) ?: throw IllegalStateException("InnerTubeX did not return a playable audio stream.")
                        require(stream.audioUrl.startsWith("http")) { "InnerTubeX returned an invalid audio URL." }
                        mapOf(
                            "audioUrl" to stream.audioUrl,
                            "audioMimeType" to (stream.mimeType ?: ""),
                            "headers" to stream.headers,
                            "bitrate" to (stream.bitrate ?: 0),
                            "videoId" to stream.videoId,
                            "clientName" to stream.clientName,
                            "profileId" to stream.profileId
                        )
                    }
                }
                mainHandler.post { result.success(data) }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error("INNERTUBEX_AUDIO_FAILED", error.message ?: "InnerTubeX audio extraction failed", null)
                }
            }
        }.start()
    }
}
