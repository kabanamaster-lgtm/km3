package tv.km.nativeapp.extensions

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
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
    private fun encPath(value: String) = URLEncoder.encode(value, "UTF-8").replace("+", "%20")
}

private data class SubtitleHash(val hash: String, val size: Long)

private object OpenSubtitlesFileHash {
    private const val CHUNK = 64 * 1024

    fun fromUrl(address: String): SubtitleHash? {
        val url = URL(address)
        if (url.protocol != "https" && url.protocol != "http") return null

        // Do not trust Accept-Ranges alone: some CDNs support byte ranges but omit
        // the header. Probe a real range and read the total size from Content-Range.
        val head = (url.openConnection() as HttpURLConnection).apply {
            connectTimeout = 3500
            readTimeout = 4500
            requestMethod = "HEAD"
            instanceFollowRedirects = true
        }
        var size = -1L
        try {
            if (head.responseCode in 200..299) {
                size = head.getHeaderFieldLong("Content-Length", -1L)
            }
        } catch (_: Exception) {
            // A failed HEAD is not fatal; the range probe below may still work.
        } finally {
            head.disconnect()
        }

        val probe = readRange(url, 0, 0) ?: return null
        val probeSize = probe.second
        if (size <= CHUNK * 2L) size = probeSize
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
