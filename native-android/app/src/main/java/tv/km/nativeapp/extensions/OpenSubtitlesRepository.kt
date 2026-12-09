package tv.km.nativeapp.extensions

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.util.zip.GZIPInputStream
import java.util.zip.ZipInputStream
import java.net.URL
import java.net.URLEncoder
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.text.Normalizer

enum class SubtitleLanguage(val rank: Int, val label: String) {
    PORTUGUESE_PORTUGAL(0, "Português (Portugal)"),
    PORTUGUESE_BRAZIL(1, "Português (Brasil)"),
    ENGLISH(2, "English"),
    OTHER(3, "Outro idioma")
}

data class OpenSubtitleMatch(
    val id: String,
    val url: String,
    val language: SubtitleLanguage,
    val format: String,
    val displayName: String
)

data class SubtitleLookupResult(
    val subtitles: List<OpenSubtitleMatch>,
    val warning: String? = null
)

/** Independent client for the Stremio OpenSubtitles v3 resource protocol. */
class OpenSubtitlesRepository {
    private val endpoint = "https://opensubtitles-v3.strem.io"

    suspend fun search(
        kind: String,
        contentId: String,
        mediaUrl: String? = null,
        filename: String? = null
    ): SubtitleLookupResult = withContext(Dispatchers.IO) {
        require(kind == "movie" || kind == "series") { "Tipo de legenda inválido." }
        require(contentId.isNotBlank()) { "Falta o identificador IMDb do conteúdo." }

        // Hashing is deliberately lazy and optional: torrent/debrid/proxy streams often
        // reject byte ranges. ID + filename lookup must still proceed in that case.
        val hash = mediaUrl?.let { runCatching { OpenSubtitlesFileHash.fromUrl(it) }.getOrNull() }
        val safeName = filename?.takeIf { it.isNotBlank() } ?: mediaUrl?.let(::filenameFromUrl)
        fun requestRows(includeHash: Boolean): JSONArray {
            val query = mutableListOf<String>()
            if (includeHash) hash?.let {
                query += "videoHash=${enc(it.hash)}"
                query += "videoSize=${it.size}"
            }
            safeName?.let { query += "filename=${enc(it)}" }
            val address = "$endpoint/subtitles/$kind/${encPath(contentId)}.json" +
                if (query.isEmpty()) "" else query.joinToString("&", prefix = "?")
            val connection = (URL(address).openConnection() as HttpURLConnection).apply {
                connectTimeout = 7000
                readTimeout = 11000
                requestMethod = "GET"
                setRequestProperty("Accept", "application/json")
                setRequestProperty("User-Agent", "KM-Android/1.0")
            }
            try {
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
                if (status !in 200..299) error("OpenSubtitles respondeu HTTP $status.")
                return JSONObject(body).optJSONArray("subtitles") ?: JSONArray()
            } finally {
                connection.disconnect()
            }
        }

        // Hash is the most precise lookup, but a stale/wrong file hash can hide
        // valid IMDb/episode matches. Retry without the hash before declaring no results.
        var hashFallback = false
        val rows = if (hash != null) {
            val hashedRows = try {
                requestRows(includeHash = true)
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (hashedRows == null || hashedRows.length() == 0) {
                hashFallback = true
                requestRows(includeHash = false)
            } else hashedRows
        } else requestRows(includeHash = false)
        val matches = (0 until rows.length()).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            val subtitleUrl = row.optString("url").takeIf { it.startsWith("https://") || it.startsWith("http://") }
                ?: return@mapNotNull null
            val rawLanguage = sequenceOf("lang", "language", "languageCode", "locale", "label")
                .map { row.optString(it) }.firstOrNull { it.isNotBlank() && it != "null" }.orEmpty()
            val language = classify(rawLanguage)
            OpenSubtitleMatch(
                id = row.optString("id").ifBlank { subtitleUrl },
                url = subtitleUrl,
                language = language,
                format = row.optString("format").ifBlank { subtitleUrl.substringAfterLast('.', "srt").substringBefore('?') },
                displayName = row.optString("name").ifBlank { row.optString("label") }.ifBlank { language.label }
            )
        }.distinctBy { it.url }
            .sortedWith(compareBy<OpenSubtitleMatch> { it.language.rank }.thenBy { it.displayName.lowercase(Locale.ROOT) })
        val warning = when {
            hashFallback -> "A pesquisa por hash não encontrou legendas; foram procuradas alternativas por ID e nome."
            hash == null -> "Pesquisa feita por ID e nome; hash do ficheiro indisponível."
            else -> null
        }
        SubtitleLookupResult(matches, warning)
    }

    /**
     * Downloads and normalizes a selected subtitle for Media3. Stremio subtitle
     * providers may return plain text, a gzip stream, or a ZIP archive; ExoPlayer
     * cannot parse archive containers directly.
     */
    suspend fun downloadForPlayback(match: OpenSubtitleMatch, cacheDir: File): File =
        withContext(Dispatchers.IO) {
            val connection = (URL(match.url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 15000
                requestMethod = "GET"
                instanceFollowRedirects = true
                setRequestProperty("Accept", "text/plain, application/x-subrip, text/vtt, application/zip, application/gzip, */*")
                setRequestProperty("Accept-Encoding", "identity")
                setRequestProperty("User-Agent", "KM-Android/1.0")
            }
            val downloaded = try {
                val status = connection.responseCode
                if (status !in 200..299) error("O servidor de legendas respondeu HTTP $status.")
                connection.inputStream.use { it.readBounded(MAX_DOWNLOAD_BYTES) }
            } finally {
                connection.disconnect()
            }
            require(downloaded.isNotEmpty()) { "O ficheiro de legendas está vazio." }

            val normalized: Pair<ByteArray, String> = when {
                downloaded.size >= 4 && downloaded[0] == 0x50.toByte() &&
                    downloaded[1] == 0x4b.toByte() -> {
                    ZipInputStream(ByteArrayInputStream(downloaded)).use { archive ->
                        var chosen: Pair<ByteArray, String>? = null
                        var entry = archive.nextEntry
                        while (entry != null && chosen == null) {
                            val extension = entry.name.substringAfterLast('.', "").lowercase(Locale.ROOT)
                            if (!entry.isDirectory && extension in SUPPORTED_FORMATS) {
                                chosen = archive.readBounded(MAX_EXTRACTED_BYTES) to extension
                            }
                            archive.closeEntry()
                            entry = archive.nextEntry
                        }
                        chosen ?: error("O ZIP não contém uma legenda SRT, VTT, ASS ou SSA compatível.")
                    }
                }
                downloaded.size >= 2 && downloaded[0] == 0x1f.toByte() && downloaded[1] == 0x8b.toByte() -> {
                    val bytes = GZIPInputStream(ByteArrayInputStream(downloaded)).use {
                        it.readBounded(MAX_EXTRACTED_BYTES)
                    }
                    bytes to (match.format.lowercase(Locale.ROOT).takeIf { it in SUPPORTED_FORMATS } ?: "srt")
                }
                else -> {
                    val extension = match.format.lowercase(Locale.ROOT).substringBefore(';')
                        .takeIf { it in SUPPORTED_FORMATS }
                        ?: URL(match.url).path.substringAfterLast('.', "srt").lowercase(Locale.ROOT)
                            .takeIf { it in SUPPORTED_FORMATS } ?: "srt"
                    downloaded to extension
                }
            }

            val text = decodeSubtitleText(normalized.first)
            require(text.isNotBlank() && text.take(2048).count { it == '\u0000' } == 0) {
                "O conteúdo recebido não parece ser uma legenda de texto válida."
            }
            val directory = File(cacheDir, "km-subtitles")
            if (!directory.exists() && !directory.mkdirs()) error("Não foi possível preparar a cache de legendas.")
            val safeId = Integer.toHexString(match.id.hashCode())
            File(directory, "${safeId}.${normalized.second}").apply { writeText(text, Charsets.UTF_8) }
        }

    private fun classify(raw: String): SubtitleLanguage {
        // Providers may return ISO codes, locale tags or human-readable labels.
        // Normalize accents/case without guessing the region for generic "Portuguese".
        val value = Normalizer.normalize(raw.lowercase(Locale.ROOT), Normalizer.Form.NFD)
            .replace(Regex("\\p{Mn}+"), "")
            .replace('_', '-')
            .trim()
        return when {
            value in setOf(
                "pt-pt", "ptpt", "por-pt", "portuguese-portugal",
                "portugues-portugal", "portuguese (portugal)", "portugues (portugal)",
                "european-portuguese", "portugal"
            ) || value.contains("portuguese (portugal)") ||
                value.contains("portugues (portugal)") || value.contains("european portuguese") ->
                SubtitleLanguage.PORTUGUESE_PORTUGAL
            value in setOf(
                "pt-br", "ptbr", "pob", "por-br", "brazilian",
                "brazilian-portuguese", "portuguese-brazil", "portugues-brasil",
                "portuguese (brazil)", "portugues (brasil)"
            ) || value.contains("portuguese (brazil)") ||
                value.contains("portugues (brasil)") || value.contains("brazilian portuguese") ->
                SubtitleLanguage.PORTUGUESE_BRAZIL
            value in setOf("en", "eng", "en-us", "en-gb", "english") ||
                value.startsWith("english ") -> SubtitleLanguage.ENGLISH
            else -> SubtitleLanguage.OTHER
        }
    }

    private fun filenameFromUrl(value: String): String? = runCatching {
        val raw = URL(value).path.substringAfterLast('/').takeIf { it.isNotBlank() } ?: return null
        java.net.URLDecoder.decode(raw, "UTF-8").takeIf {
            it.length in 3..180 && it.any(Char::isLetterOrDigit) && !it.contains('/') && !it.contains('\\')
        }
    }.getOrNull()

    private fun enc(value: String) = URLEncoder.encode(value, "UTF-8")
    private fun encPath(value: String) = URLEncoder.encode(value, "UTF-8").replace("+", "%20").replace("%3A", ":")
}

private fun decodeSubtitleText(bytes: ByteArray): String {
    // Subtitle providers commonly serve UTF-8, UTF-16 or legacy Windows-1252 files.
    // Normalize to UTF-8 before handing the file to Media3 so Portuguese accents survive.
    val decoded = when {
        bytes.size >= 2 && bytes[0] == 0xff.toByte() && bytes[1] == 0xfe.toByte() ->
            String(bytes, 2, bytes.size - 2, Charsets.UTF_16LE)
        bytes.size >= 2 && bytes[0] == 0xfe.toByte() && bytes[1] == 0xff.toByte() ->
            String(bytes, 2, bytes.size - 2, Charsets.UTF_16BE)
        bytes.size >= 3 && bytes[0] == 0xef.toByte() && bytes[1] == 0xbb.toByte() && bytes[2] == 0xbf.toByte() ->
            String(bytes, 3, bytes.size - 3, Charsets.UTF_8)
        else -> {
            val utf8 = runCatching {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes)).toString()
            }.getOrNull()
            utf8 ?: String(bytes, java.nio.charset.Charset.forName("windows-1252"))
        }
    }
    return decoded.removePrefix("\uFEFF")
}

private const val MAX_DOWNLOAD_BYTES = 12 * 1024 * 1024
private const val MAX_EXTRACTED_BYTES = 8 * 1024 * 1024
private val SUPPORTED_FORMATS = setOf("srt", "vtt", "ass", "ssa")

private fun InputStream.readBounded(limit: Int): ByteArray {
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    var total = 0
    while (true) {
        val count = read(buffer)
        if (count < 0) break
        total += count
        require(total <= limit) { "O ficheiro de legendas excede o limite de segurança." }
        output.write(buffer, 0, count)
    }
    return output.toByteArray()
}

private data class SubtitleHash(val hash: String, val size: Long)

private object OpenSubtitlesFileHash {
    private const val CHUNK = 64 * 1024

    fun fromUrl(address: String): SubtitleHash? {
        val url = URL(address)
        if (url.protocol != "https" && url.protocol != "http") return null

        // Use the total size reported by the actual identity-encoded range response.
        // HEAD Content-Length can describe a compressed representation and produce a bad hash.
        val probe = readRange(url, 0, 0) ?: return null
        val size = probe.second
        if (size <= CHUNK * 2L || probe.first.size != 1) return null

        val first = readRange(url, 0, CHUNK - 1L) ?: return null
        val last = readRange(url, size - CHUNK, size - 1) ?: return null
        if (first.first.size != CHUNK || last.first.size != CHUNK ||
            first.second != size || last.second != size) return null
        var hash = size
        hash = addWords(hash, first.first)
        hash = addWords(hash, last.first)
        return SubtitleHash(java.lang.String.format(Locale.ROOT, "%016x", hash), size)
    }

    private fun readRange(url: URL, start: Long, end: Long): Pair<ByteArray, Long>? {
        val connection = (url.openConnection() as HttpURLConnection).apply {
            connectTimeout = 3500
            readTimeout = 4500
            requestMethod = "GET"
            instanceFollowRedirects = true
            setRequestProperty("Range", "bytes=$start-$end")
            // A compressed response would make byte offsets/hash values invalid.
            setRequestProperty("Accept-Encoding", "identity")
        }
        return try {
            if (connection.responseCode != HttpURLConnection.HTTP_PARTIAL) return null
            val contentRange = connection.getHeaderField("Content-Range").orEmpty()
            val parsed = Regex("^bytes (\\d+)-(\\d+)/(\\d+)$")
                .matchEntire(contentRange) ?: return null
            val actualStart = parsed.groupValues[1].toLongOrNull() ?: return null
            val actualEnd = parsed.groupValues[2].toLongOrNull() ?: return null
            val total = parsed.groupValues[3].toLongOrNull() ?: return null
            if (actualStart != start || actualEnd != end || total <= actualEnd) return null
            val encoding = connection.getHeaderField("Content-Encoding")
            if (!encoding.isNullOrBlank() && !encoding.equals("identity", true)) return null
            val expectedLength = end - start + 1L
            val bytes = connection.inputStream.use { it.readBytes() }
            if (bytes.size.toLong() != expectedLength) return null
            bytes to total
        } finally {
            connection.disconnect()
        }
    }

    private fun addWords(initial: Long, bytes: ByteArray): Long {
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        var value = initial
        while (buffer.remaining() >= 8) value += buffer.long
        return value
    }
}
