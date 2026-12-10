package tv.km.nativeapp.media

import android.content.Context
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.TransferListener
import com.github.se_bastiaan.torrentstream.Torrent
import com.github.se_bastiaan.torrentstream.TorrentOptions
import com.github.se_bastiaan.torrentstream.TorrentStream
import com.github.se_bastiaan.torrentstream.StreamStatus
import com.github.se_bastiaan.torrentstream.listeners.TorrentListener
import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * Owns the native libtorrent session for Stremio magnet and infoHash sources.
 * The engine is started only after the user selects a torrent source.
 */
object TorrentPlaybackController {
    @Volatile private var stream: TorrentStream? = null
    @Volatile private var listener: TorrentListener? = null
    @Volatile private var selectedSize: Long = 0L
    @Volatile private var generation: Long = 0L

    @Synchronized
    fun start(
        context: Context,
        torrentUri: String,
        preferredFileName: String? = null,
        preferredFileIndex: Int = -1,
        onReady: (Torrent, Long) -> Unit,
        onError: (String) -> Unit
    ) {
        check(context.applicationContext.getSharedPreferences("km_torrent_settings", Context.MODE_PRIVATE)
            .getBoolean("p2p_enabled", false)) {
            "A reprodução P2P está desligada nas Definições."
        }
        require(torrentUri.startsWith("magnet:") || torrentUri.startsWith("https://") || torrentUri.startsWith("http://")) {
            "A fonte não contém um magnet ou ficheiro torrent válido."
        }
        stop()
        val activeGeneration = generation
        val directory = File(context.cacheDir, "km_native_torrent")
        val options = TorrentOptions.Builder()
            .saveLocation(directory)
            .removeFilesAfterStop(true)
            .autoDownload(false)
            .prepareSize(6L * 1024L * 1024L)
            .maxConnections(120)
            .maxActiveDHT(64)
            .build()
        val engine = stream ?: TorrentStream.init(options).also { stream = it }
        // A previous opt-out pauses the whole libtorrent session, including its DHT activity.
        // Resume only after the user has explicitly enabled P2P again and selects a source.
        engine.resumeSession()
        val currentListener = object : TorrentListener {
            override fun onStreamPrepared(torrent: Torrent) {
                if (generation != activeGeneration) return
                try {
                    val storage = torrent.torrentHandle.torrentFile().files()
                    val names = torrent.fileNames
                    val videoExtensions = setOf("mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "mpg", "mpeg", "wmv")
                    fun isVideoFile(index: Int): Boolean =
                        names.getOrNull(index).orEmpty().substringAfterLast('.', "").lowercase() in videoExtensions
                    // Addon fileIdx is only a hint: reject it if it points to a subtitle,
                    // sample, archive, or another non-video payload.
                    val exact = if (preferredFileIndex in 0 until storage.numFiles() &&
                        isVideoFile(preferredFileIndex)) preferredFileIndex else -1
                    val named = if (exact < 0 && !preferredFileName.isNullOrBlank()) {
                        names.indexOfFirst { name ->
                            (name.equals(preferredFileName, true) || name.endsWith("/$preferredFileName", true)) &&
                                name.substringAfterLast('.', "").lowercase() in videoExtensions
                        }
                    } else -1
                    val candidates = (0 until storage.numFiles()).filter(::isVideoFile)
                    val chosen = when {
                        exact >= 0 -> exact
                        named >= 0 -> named
                        candidates.isNotEmpty() -> candidates.maxByOrNull { storage.fileSize(it) } ?: candidates.first()
                        else -> throw IllegalStateException("O torrent não contém um ficheiro de vídeo compatível.")
                    }
                    torrent.setSelectedFileIndex(chosen)
                    selectedSize = storage.fileSize(chosen)
                    torrent.startDownload()
                } catch (error: Exception) {
                    // A preparation failure must not leave the torrent session downloading
                    // in the background after the UI has switched to its recovery state.
                    val message = error.message ?: "Não foi possível preparar o ficheiro torrent."
                    stop()
                    onError(message)
                }
            }

            override fun onStreamStarted(torrent: Torrent) = Unit

            override fun onStreamReady(torrent: Torrent) {
                if (generation != activeGeneration) return
                onReady(torrent, selectedSize.takeIf { it > 0L } ?: torrent.videoFile.length())
            }

            override fun onStreamError(torrent: Torrent?, error: Exception) {
                if (generation != activeGeneration) return
                val message = error.message ?: "A fonte torrent falhou."
                // Stop the failed stream and detach its listener before exposing recovery.
                stop()
                onError(message)
            }

            override fun onStreamProgress(torrent: Torrent, status: StreamStatus) = Unit
            override fun onStreamStopped() = Unit
        }
        listener = currentListener
        engine.addListener(currentListener)
        engine.startStream(torrentUri)
    }

    @Synchronized
    fun stop() {
        generation += 1L
        val engine = stream
        val currentListener = listener
        if (engine != null) {
            if (currentListener != null) engine.removeListener(currentListener)
            runCatching { engine.stopStream() }
        }
        listener = null
        // Keep the session available for reuse while P2P remains enabled.
        selectedSize = 0L
    }

    /**
     * Full opt-out: stop the active torrent and pause the libtorrent session so
     * DHT/peer activity does not continue after the user disables P2P in Settings.
     */
    @Synchronized
    fun stopAndPauseSession() {
        stop()
        stream?.let { engine -> runCatching { engine.pauseSession() } }
    }
}

/** Media3 data source that waits for libtorrent pieces as the player reads. */
class TorrentMediaDataSource(
    private val torrent: Torrent,
    private val totalLength: Long
) : DataSource {
    private var input: InputStream? = null
    private var currentUri: Uri? = null
    private var bytesRemaining = C.LENGTH_UNSET.toLong()

    override fun addTransferListener(transferListener: TransferListener) = Unit

    override fun open(dataSpec: DataSpec): Long {
        currentUri = dataSpec.uri
        if (dataSpec.position < 0L) {
            throw IOException("A posição pedida no torrent é inválida.")
        }
        val actualLength = totalLength.takeIf { it > 0L }
            ?: torrent.videoFile.length().takeIf { it > 0L }
            ?: C.LENGTH_UNSET.toLong()
        if (actualLength != C.LENGTH_UNSET.toLong() && dataSpec.position > actualLength) {
            throw IOException("A posição pedida ultrapassa o fim do ficheiro torrent.")
        }
        val available = if (actualLength != C.LENGTH_UNSET.toLong()) {
            actualLength - dataSpec.position
        } else C.LENGTH_UNSET.toLong()
        bytesRemaining = when {
            dataSpec.length != C.LENGTH_UNSET.toLong() && available != C.LENGTH_UNSET.toLong() ->
                minOf(dataSpec.length, available)
            dataSpec.length != C.LENGTH_UNSET.toLong() -> dataSpec.length
            else -> available
        }

        val source = torrent.videoStream
        try {
            if (available == C.LENGTH_UNSET.toLong() || available > 0L) {
                torrent.setInterestedBytes(dataSpec.position)
            }
            var skipRemaining = dataSpec.position
            while (skipRemaining > 0L) {
                val skipped = source.skip(skipRemaining)
                if (skipped > 0L) {
                    skipRemaining -= skipped
                } else {
                    if (source.read() < 0) {
                        throw IOException("O stream torrent terminou antes da posição pedida.")
                    }
                    skipRemaining--
                }
            }
            input = source
            return bytesRemaining
        } catch (failure: Exception) {
            runCatching { source.close() }
            throw failure
        }
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
        val source = input ?: throw IOException("A ligação ao torrent não está aberta.")
        val requested = if (bytesRemaining > 0L) minOf(length.toLong(), bytesRemaining).toInt() else length
        var count = source.read(buffer, offset, requested)
        if (count < 0) {
            if (bytesRemaining > 0L) {
                throw IOException("O stream torrent terminou antes de entregar todos os bytes do ficheiro.")
            }
            return C.RESULT_END_OF_INPUT
        }
        // InputStream implementations should not return zero for a positive request,
        // but handle it defensively to avoid a zero-progress Media3 read loop.
        if (count == 0) {
            val single = source.read()
            if (single < 0) {
                if (bytesRemaining > 0L) {
                    throw IOException("O stream torrent terminou antes de entregar todos os bytes do ficheiro.")
                }
                return C.RESULT_END_OF_INPUT
            }
            buffer[offset] = single.toByte()
            count = 1
        }
        if (bytesRemaining != C.LENGTH_UNSET.toLong()) bytesRemaining -= count
        return count
    }

    override fun getUri(): Uri? = currentUri
    override fun getResponseHeaders(): Map<String, List<String>> = emptyMap()

    override fun close() {
        runCatching { input?.close() }
        input = null
        currentUri = null
        bytesRemaining = C.LENGTH_UNSET.toLong()
    }

    class Factory(
        private val torrent: Torrent,
        private val totalLength: Long
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource = TorrentMediaDataSource(torrent, totalLength)
    }
}
