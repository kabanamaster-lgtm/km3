package com.example.km_app

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import com.github.se_bastiaan.torrentstream.StreamStatus
import com.github.se_bastiaan.torrentstream.Torrent
import com.github.se_bastiaan.torrentstream.TorrentOptions
import com.github.se_bastiaan.torrentstream.TorrentStream
import com.github.se_bastiaan.torrentstream.listeners.TorrentListener

/**
 * Owns one reusable libtorrent session for Stremio/Torrentio magnet sources.
 * Files are kept in the app cache and removed when playback is stopped.
 */
internal object KMTorrentBridge {
    private var stream: TorrentStream? = null
    private var listener: TorrentListener? = null
    @Volatile private var generation = 0
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeContext: Context? = null
    private var activeArgs: Map<*, *>? = null
    private var selectedFileIndex = -1

    @Synchronized
    fun start(context: Context, args: Map<*, *>?) {
        val torrentUri = args?.get("torrentUri")?.toString()?.trim().orEmpty()
        require(torrentUri.startsWith("magnet:") ||
            torrentUri.startsWith("https://") || torrentUri.startsWith("http://")) {
            "A fonte torrent não contém um magnet ou ficheiro .torrent válido."
        }

        stop()
        activeContext = context.applicationContext
        activeArgs = args
        selectedFileIndex = (args?.get("fileIndex") as? Number)?.toInt() ?: -1
        val currentGeneration = generation

        if (stream == null) {
            val saveDirectory = File(context.cacheDir, "km_torrent_cache")
            val memoryClassMb = (context.getSystemService(Context.ACTIVITY_SERVICE) as? android.app.ActivityManager)
                ?.memoryClass ?: 192
            // A slightly deeper startup window reduces early stalls on variable swarms.
            // Keep the amount bounded so lower-memory devices are not overloaded.
            // Smaller prebuffer lets ExoPlayer begin playback sooner while retaining a short safety window.
            val prepareBytes = if (memoryClassMb >= 256) 10L else 8L
            val options = TorrentOptions.Builder()
                .saveLocation(saveDirectory)
                .removeFilesAfterStop(true)
                .autoDownload(false)
                // Small bounded temporary prebuffer; files are removed after playback stops.
                .prepareSize(prepareBytes * 1024L * 1024L)
                .build()
            stream = TorrentStream.init(options)
        }

        val torrentListener = object : TorrentListener {
            override fun onStreamPrepared(torrent: Torrent) {
                if (currentGeneration != generation) return
                try {
                    val files = torrent.fileNames
                    val fileStorage = torrent.torrentHandle.torrentFile().files()
                    val fileCount = fileStorage.numFiles()
                    val videoExtensions = setOf(
                        "mkv", "mp4", "m4v", "avi", "mov", "webm",
                        "ts", "m2ts", "mpg", "mpeg", "wmv",
                    )
                    val videoIndices = (0 until fileCount).filter { index ->
                        val fileName = files.getOrNull(index).orEmpty().lowercase()
                        fileName.substringAfterLast('.', "") in videoExtensions
                    }
                    val chosenIndex = if (selectedFileIndex >= 0 &&
                        selectedFileIndex < fileCount) {
                        selectedFileIndex
                    } else {
                        val candidates = if (videoIndices.isNotEmpty())
                            videoIndices else (0 until fileCount).toList()
                        candidates.maxByOrNull { fileStorage.fileSize(it) } ?: 0
                    }
                    torrent.setSelectedFileIndex(chosenIndex)
                    val fileSize = fileStorage.fileSize(chosenIndex)
                    val playbackArgs = mutableMapOf<String, Any?>()
                    activeArgs?.forEach { (key, value) ->
                        if (key != null) playbackArgs[key.toString()] = value
                    }
                    playbackArgs["torrentFileSize"] = fileSize
                    activeArgs = playbackArgs
                    torrent.startDownload()
                } catch (error: Exception) {
                    mainHandler.post {
                        if (currentGeneration == generation) {
                            KMNativePlayer.reportError(error.message ?: "Não foi possível preparar o torrent.")
                        }
                    }
                }
            }

            override fun onStreamStarted(torrent: Torrent) = Unit

            override fun onStreamReady(torrent: Torrent) {
                if (currentGeneration != generation) return
                mainHandler.post {
                    if (currentGeneration != generation) return@post
                    val appContext = activeContext ?: return@post
                    try {
                        // ExoPlayer must be created and controlled on its application
                        // (main) looper; torrent callbacks may arrive on a worker thread.
                        KMNativePlayer.playTorrent(appContext, torrent, activeArgs)
                    } catch (error: Exception) {
                        KMNativePlayer.reportError(error.message ?: "Não foi possível iniciar a reprodução torrent.")
                    }
                }
            }

            override fun onStreamError(torrent: Torrent?, error: Exception) {
                mainHandler.post {
                    if (currentGeneration == generation) {
                        KMNativePlayer.reportError(error.message ?: "A fonte torrent falhou.")
                    }
                }
            }

            override fun onStreamProgress(torrent: Torrent, status: StreamStatus) = Unit
            override fun onStreamStopped() = Unit
        }

        listener = torrentListener
        stream?.addListener(torrentListener)
        stream?.startStream(torrentUri)
    }

    @Synchronized
    fun stop() {
        generation++
        listener?.let { current -> stream?.removeListener(current) }
        listener = null
        try {
            stream?.stopStream()
        } catch (_: Exception) {
        }
        activeArgs = null
        activeContext = null
        selectedFileIndex = -1
    }
}
