package tv.km.nativeapp.extensions

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URLEncoder
import java.net.URL

data class StremioStreamCandidate(
    val addonId: String,
    val addonName: String,
    val title: String,
    val url: String?,
    val infoHash: String?,
    val quality: String,
    val directlyPlayable: Boolean
)

data class AddonStreamResult(
    val addonId: String,
    val addonName: String,
    val candidates: List<StremioStreamCandidate>,
    val error: String? = null
)

/**
 * Independent Stremio manifest/resource client.
 * It discovers only streams from enabled addons and never treats magnet/infoHash
 * metadata as an immediately playable Media3 URL.
 */
class StremioAddonRepository(
    private val extensions: ExtensionRepository
) {
    suspend fun findStreams(kind: String, contentId: String): List<AddonStreamResult> {
        require(kind == "movie" || kind == "series") { "Tipo de conteúdo Stremio inválido." }
        require(contentId.isNotBlank()) { "É necessário indicar o ID do conteúdo." }
        val addons = extensions.entries().filter {
            it.type == ExtensionType.STREMIO_ADDON && it.enabledByDefault && !it.endpoint.isNullOrBlank()
        }
        return supervisorScope {
            addons.map { addon ->
                async {
                    runCatching {
                        withTimeout(12_000) { loadAddonStreams(addon, kind, contentId) }
                    }.getOrElse { error ->
                        AddonStreamResult(addon.id, addon.name, emptyList(), error.message ?: "Falha na consulta ao addon.")
                    }
                }
            }.awaitAll()
        }
    }

    private suspend fun loadAddonStreams(entry: ExtensionEntry, kind: String, contentId: String): AddonStreamResult =
        withContext(Dispatchers.IO) {
            val manifestUrl = entry.endpoint!!.let { if (it.endsWith("/manifest.json")) it else "${it.trimEnd('/')}/manifest.json" }
            val manifest = requestJson(manifestUrl)
            val resources = manifest.optJSONArray("resources")
            val supportsStreams = resources != null && (0 until resources.length()).any { index ->
                val resource = resources.opt(index)
                when (resource) {
                    is String -> resource == "stream"
                    is JSONObject -> resource.optString("name") == "stream" ||
                        resource.optJSONArray("types")?.let { types -> (0 until types.length()).any { types.optString(it) == kind } } == true &&
                        resource.optString("name") == "stream"
                    else -> false
                }
            }
            if (!supportsStreams) return@withContext AddonStreamResult(entry.id, entry.name, emptyList(), "O manifest não declara o recurso stream.")
            val encodedId = URLEncoder.encode(contentId, "UTF-8")
            val url = manifestUrl.removeSuffix("/manifest.json") + "/stream/$kind/$encodedId.json"
            val response = requestJson(url)
            val rows = response.optJSONArray("streams")
            val candidates = (0 until (rows?.length() ?: 0)).mapNotNull { index ->
                val row = rows?.optJSONObject(index) ?: return@mapNotNull null
                val streamUrl = row.optString("url").takeIf { it.startsWith("http://") || it.startsWith("https://") || it.startsWith("magnet:") }
                val infoHash = row.optString("infoHash").takeIf { it.isNotBlank() && it != "null" }
                if (streamUrl == null && infoHash == null) return@mapNotNull null
                val direct = streamUrl?.startsWith("http://") == true || streamUrl?.startsWith("https://") == true
                val title = row.optString("title").ifBlank { row.optString("name") }.ifBlank { "Fonte sem descrição" }
                val quality = Regex("(?i)(2160p|4k|1080p|720p|480p)").find(title)?.value?.uppercase() ?: "Desconhecida"
                StremioStreamCandidate(entry.id, entry.name, title, streamUrl, infoHash, quality, direct)
            }.sortedWith(compareByDescending<StremioStreamCandidate> { it.directlyPlayable }
                .thenByDescending { qualityRank(it.quality) })
            AddonStreamResult(entry.id, entry.name, candidates)
        }

    private fun qualityRank(value: String): Int = when (value) {
        "2160P", "4K" -> 4
        "1080P" -> 3
        "720P" -> 2
        "480P" -> 1
        else -> 0
    }

    private fun requestJson(address: String): JSONObject {
        val connection = (URL(address).openConnection() as HttpURLConnection).apply {
            connectTimeout = 6000
            readTimeout = 9000
            requestMethod = "GET"
            setRequestProperty("Accept", "application/json")
            setRequestProperty("User-Agent", "KM-Android/1.0")
        }
        try {
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (status !in 200..299) error("Addon respondeu HTTP $status.")
            return JSONObject(body)
        } finally {
            connection.disconnect()
        }
    }
}
