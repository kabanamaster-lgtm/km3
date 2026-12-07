package com.example.km_app

import android.content.Context
import android.os.Handler
import android.os.Looper
import fi.iki.elonen.NanoHTTPD
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.libtorrent4j.Priority
import org.libtorrent4j.SessionManager
import org.libtorrent4j.TorrentFlags
import org.libtorrent4j.TorrentHandle
import org.libtorrent4j.TorrentInfo
import java.io.File
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.URL

/**
 * Streams one selected torrent file through a loopback HTTP endpoint.
 * ExoPlayer consumes the local URL using its normal HTTP/HLS/DASH pipeline.
 */
internal class KMTorrentStreamEngine(
    private val context: Context,
    messenger: BinaryMessenger,
) {
    private val channel = MethodChannel(messenger, "km.torrent/engine")
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var session: SessionManager? = null
    @Volatile private var handle: TorrentHandle? = null
    @Volatile private var server: TorrentHttpServer? = null
    @Volatile private var stopped = true
    @Volatile private var activeId: String? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startStream" -> {
                    val uri = call.argument<String>("uri")?.trim().orEmpty()
                    val fileIndex = (call.argument<Number>("fileIndex"))?.toInt()
                    if (uri.isBlank()) {
                        result.error("BAD_ARGS", "Falta a ligação torrent.", null)
                    } else {
                        startStream(uri, fileIndex, result)
                    }
                }
                "stopStream" -> {
                    Thread {
                        stopInternal()
                        main.post { result.success(true) }
                    }.apply { isDaemon = true; start() }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun startStream(uri: String, requestedFile: Int?, result: MethodChannel.Result) {
        Thread {
            try {
                stopInternal()
                stopped = false
                val manager = SessionManager().also {
                    it.start()
                    session = it
                }
                val root = File(context.cacheDir, "km_torrent_stream").apply { mkdirs() }
                val torrentInfo = if (uri.startsWith("magnet:", true)) {
                    val metadata = manager.fetchMagnet(uri, 60, root)
                        ?: throw IllegalStateException("Não foi possível obter os metadados do torrent.")
                    TorrentInfo(metadata)
                } else {
                    TorrentInfo(URL(uri).readBytes())
                }
                val id = torrentInfo.infoHash().toString()
                activeId = id
                manager.download(torrentInfo, root)

                var found: TorrentHandle? = null
                val handleDeadline = System.currentTimeMillis() + 20000
                while ((found == null || !found.isValid) &&
                    System.currentTimeMillis() < handleDeadline && !stopped) {
                    found = manager.find(torrentInfo.infoHash())
                    if (found == null || !found.isValid) Thread.sleep(200)
                }
                val torrent = found?.takeIf { it.isValid }
                    ?: throw IllegalStateException("O torrent não iniciou.")
                handle = torrent
                torrent.setFlags(TorrentFlags.SEQUENTIAL_DOWNLOAD)

                val files = torrentInfo.files()
                val selected = chooseVideoFile(files, requestedFile)
                val fileOffset = files.fileOffset(selected)
                val fileSize = files.fileSize(selected)
                if (fileSize <= 0L) throw IllegalStateException("O ficheiro de vídeo está vazio.")
                for (i in 0 until files.numFiles()) {
                    torrent.filePriority(i, if (i == selected) Priority.DEFAULT else Priority.IGNORE)
                }
                val pieceLength = torrentInfo.pieceLength().toLong()
                val firstPiece = (fileOffset / pieceLength).toInt()
                val lastPiece = ((fileOffset + fileSize - 1) / pieceLength).toInt()
                val rootPath = root.canonicalPath + File.separator
                val file = File(root, files.filePath(selected)).canonicalFile
                if (!file.canonicalPath.startsWith(rootPath)) {
                    throw IllegalStateException("Caminho de ficheiro torrent inválido.")
                }
                file.parentFile?.mkdirs()
                torrent.resume()

                // Prioritise the opening bytes and the tail index (MP4 moov / MKV cues).
                for (piece in firstPiece..minOf(firstPiece + 7, lastPiece)) {
                    torrent.piecePriority(piece, Priority.TOP_PRIORITY)
                    torrent.setPieceDeadline(piece, 1200 + (piece - firstPiece) * 350)
                }
                for (piece in maxOf(firstPiece, lastPiece - 3)..lastPiece) {
                    torrent.piecePriority(piece, Priority.TOP_PRIORITY)
                    torrent.setPieceDeadline(piece, 2500)
                }

                val bufferDeadline = System.currentTimeMillis() + 75000
                while ((!file.exists() || !torrent.havePiece(firstPiece)) &&
                    System.currentTimeMillis() < bufferDeadline && !stopped) {
                    Thread.sleep(250)
                }
                if (stopped) throw IllegalStateException("A reprodução foi cancelada.")
                if (!file.exists()) throw IllegalStateException("O ficheiro torrent ainda não foi criado.")

                val mime = mimeType(file.name)
                val http = TorrentHttpServer(torrent, file, fileOffset, fileSize, pieceLength, mime)
                http.start(NanoHTTPD.SOCKET_READ_TIMEOUT, true)
                server = http
                val localUrl = "http://127.0.0.1:${http.listeningPort}/stream"
                main.post {
                    result.success(mapOf(
                        "id" to id,
                        "localUrl" to localUrl,
                        "mimeType" to mime,
                        "fileName" to file.name,
                    ))
                }
            } catch (error: Throwable) {
                val message = error.message ?: "Falha ao preparar o torrent."
                stopInternal()
                main.post { result.error("TORRENT_STREAM_ERROR", message, null) }
            }
        }.apply { isDaemon = true; start() }
    }

    private fun chooseVideoFile(files: org.libtorrent4j.FileStorage, requested: Int?): Int {
        val extensions = listOf(".mkv", ".mp4", ".webm", ".avi", ".mov", ".m4v", ".ts", ".mpg", ".mpeg")
        if (requested != null && requested in 0 until files.numFiles()) {
            val name = files.fileName(requested).lowercase()
            if (extensions.any { name.endsWith(it) }) return requested
        }
        var bestIndex = -1
        var bestSize = -1L
        for (index in 0 until files.numFiles()) {
            val name = files.fileName(index).lowercase()
            val size = files.fileSize(index)
            if (extensions.any { name.endsWith(it) } && size > bestSize) {
                bestIndex = index
                bestSize = size
            }
        }
        if (bestIndex < 0) throw IllegalStateException("O torrent não contém um ficheiro de vídeo reconhecido.")
        return bestIndex
    }

    private fun mimeType(name: String): String = when {
        name.endsWith(".mkv", true) -> "video/x-matroska"
        name.endsWith(".webm", true) -> "video/webm"
        name.endsWith(".avi", true) -> "video/x-msvideo"
        name.endsWith(".ts", true) -> "video/mp2t"
        name.endsWith(".mpg", true) || name.endsWith(".mpeg", true) -> "video/mpeg"
        else -> "video/mp4"
    }

    @Synchronized
    private fun stopInternal() {
        stopped = true
        try { server?.stop() } catch (_: Throwable) {}
        server = null
        val oldSession = session
        val oldHandle = handle
        try { if (oldSession != null && oldHandle != null) oldSession.remove(oldHandle) } catch (_: Throwable) {}
        try { oldSession?.stop() } catch (_: Throwable) {}
        handle = null
        session = null
        activeId = null
        try { File(context.cacheDir, "km_torrent_stream").deleteRecursively() } catch (_: Throwable) {}
    }

    fun dispose() {
        Thread { stopInternal() }.apply { isDaemon = true; start() }
    }

    private inner class TorrentHttpServer(
        private val torrent: TorrentHandle,
        private val file: File,
        private val fileOffset: Long,
        private val fileSize: Long,
        private val pieceLength: Long,
        private val mime: String,
    ) : NanoHTTPD("127.0.0.1", 0) {
        private val lastPiece = ((fileOffset + fileSize - 1) / pieceLength).toInt()

        override fun serve(session: IHTTPSession): Response {
            val range = session.headers["range"]
            var start = 0L
            var end = fileSize - 1
            if (range != null && range.startsWith("bytes=")) {
                val parts = range.removePrefix("bytes=").split("-", limit = 2)
                val first = parts.getOrNull(0).orEmpty()
                val last = parts.getOrNull(1).orEmpty()
                if (first.isEmpty()) {
                    val suffix = last.toLongOrNull() ?: fileSize
                    start = (fileSize - suffix).coerceAtLeast(0L)
                } else {
                    start = first.toLongOrNull() ?: 0L
                    end = last.toLongOrNull() ?: (fileSize - 1)
                }
            }
            start = start.coerceIn(0L, fileSize - 1)
            end = end.coerceIn(start, fileSize - 1)
            val length = end - start + 1
            val body = if (session.method == Method.HEAD) null else PieceStream(start, end)
            val status = if (range == null) Response.Status.OK else Response.Status.PARTIAL_CONTENT
            val response = if (body == null) {
                newFixedLengthResponse(status, mime, "")
            } else {
                newFixedLengthResponse(status, mime, body, length)
            }
            response.addHeader("Content-Length", length.toString())
            response.addHeader("Accept-Ranges", "bytes")
            if (range != null) response.addHeader("Content-Range", "bytes $start-$end/$fileSize")
            response.addHeader("Cache-Control", "no-store")
            return response
        }

        private inner class PieceStream(start: Long, private val end: Long) : InputStream() {
            @Volatile private var closed = false
            private var position = start
            private val access = RandomAccessFile(file, "r")

            private fun waitForPiece(bytePosition: Long) {
                val piece = ((fileOffset + bytePosition) / pieceLength).toInt()
                if (torrent.havePiece(piece)) return
                val windowEnd = minOf(piece + 5, lastPiece)
                for (next in piece..windowEnd) {
                    torrent.piecePriority(next, Priority.TOP_PRIORITY)
                    torrent.setPieceDeadline(next, 400 + (next - piece) * 300)
                }
                while (!stopped && !closed && !torrent.havePiece(piece)) Thread.sleep(100)
            }

            override fun read(): Int {
                if (position > end || closed || stopped) return -1
                waitForPiece(position)
                if (closed || stopped) return -1
                access.seek(position)
                val value = access.read()
                if (value >= 0) position++
                return value
            }

            override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
                if (position > end || closed || stopped) return -1
                waitForPiece(position)
                if (closed || stopped) return -1
                val nextPieceBoundary = (((fileOffset + position) / pieceLength) + 1) * pieceLength - fileOffset
                val count = minOf(length.toLong(), nextPieceBoundary - position, end - position + 1).toInt()
                if (count <= 0) return -1
                access.seek(position)
                val read = access.read(buffer, offset, count)
                if (read > 0) position += read
                return read
            }

            override fun close() {
                closed = true
                try { access.close() } catch (_: Throwable) {}
            }
        }
    }
}
