package tv.km.nativeapp.extensions

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URLEncoder
import java.net.URL
import java.net.URI
import java.net.InetAddress
import java.security.MessageDigest

data class StremioStreamCandidate(
    val addonId: String,
    val addonName: String,
    val title: String,
    val url: String?,
    val infoHash: String?,
    val quality: String,
    val directlyPlayable: Boolean,
    val torrentUri: String? = null,
    val fileIndex: Int = -1,
    val fileName: String? = null,
    val seeders: Int = 0,
    val externalUrl: String? = null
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
    suspend fun installCustomAddon(rawAddress: String): ExtensionEntry = withContext(Dispatchers.IO) {
        val supplied = rawAddress.trim()
        require(supplied.startsWith("https://", ignoreCase = true)) {
            "Por segurança, só são aceites addons com endereço HTTPS."
        }
        val parsed = URI(supplied)
        val host = parsed.host?.takeIf { it.isNotBlank() }
            ?: throw IllegalArgumentException("O endereço do addon não é válido.")
        require(parsed.userInfo == null && parsed.port in listOf(-1, 443) &&
            parsed.rawQuery == null && parsed.rawFragment == null) {
            "O endereço do addon não pode incluir credenciais, parâmetros, fragmentos ou portas personalizadas."
        }
        require(!host.equals("localhost", true) && !host.endsWith(".local", true)) {
            "O endereço aponta para uma rede local e não pode ser instalado."
        }
        val addresses = try { InetAddress.getAllByName(host) } catch (_: Exception) {
            throw IllegalArgumentException("Não foi possível resolver o servidor do addon.")
        }
        require(addresses.isNotEmpty() && addresses.none {
            it.isAnyLocalAddress || it.isLoopbackAddress || it.isLinkLocalAddress ||
                it.isSiteLocalAddress || it.isMulticastAddress
        }) { "O servidor do addon não pode apontar para uma rede privada ou local." }

        val base = supplied.trimEnd('/')
        val manifestUrl = if (base.endsWith("/manifest.json", true)) base else "$base/manifest.json"
        val connection = (URL(manifestUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = 6000
            readTimeout = 9000
            instanceFollowRedirects = false
            requestMethod = "GET"
            setRequestProperty("Accept", "application/json")
            setRequestProperty("User-Agent", "KM-Android/1.0")
        }
        val manifest = try {
            val status = connection.responseCode
            require(status in 200..299) {
                if (status in 300..399) "O servidor redirecionou o manifest; introduz o endereço HTTPS final."
                else "O servidor respondeu HTTP $status."
            }
            JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
        } finally {
            connection.disconnect()
        }

        val addonId = manifest.optString("id").takeIf { it.isNotBlank() && it != "null" }
            ?: throw IllegalArgumentException("O manifest não contém um ID de addon válido.")
        val addonName = manifest.optString("name").takeIf { it.isNotBlank() && it != "null" }
            ?: throw IllegalArgumentException("O manifest não contém o nome do addon.")
        val types = manifest.optJSONArray("types")
        require(types != null && (0 until types.length()).any {
            types.optString(it) == "movie" || types.optString(it) == "series"
        }) { "O addon não declara suporte a filmes ou séries." }
        val resources = manifest.optJSONArray("resources")
        require(resources != null && (0 until resources.length()).any { index ->
            when (val resource = resources.opt(index)) {
                is String -> resource == "stream"
                is JSONObject -> resource.optString("name") == "stream" &&
                    (resource.optJSONArray("types")?.let { supportedTypes ->
                        (0 until supportedTypes.length()).any {
                            supportedTypes.optString(it) == "movie" || supportedTypes.optString(it) == "series"
                        }
                    } ?: true)
                else -> false
            }
        }) { "O manifest não declara o recurso stream para filmes ou séries." }

        val digest = MessageDigest.getInstance("SHA-256")
            .digest(manifestUrl.toByteArray(Charsets.UTF_8))
            .take(10).joinToString("") { "%02x".format(it) }
        val entry = ExtensionEntry(
            id = "custom_$digest",
            name = addonName.take(80),
            description = "Addon Stremio personalizado: $addonId",
            type = ExtensionType.STREMIO_ADDON,
            enabledByDefault = true,
            endpoint = manifestUrl,
            status = "Manifest validado — suporte a filmes/séries e streams confirmado."
        )
        extensions.addCustomAddon(entry)
        entry
    }

    suspend fun findStreams(
        kind: String,
        contentId: String,
        onAddonResult: (AddonStreamResult) -> Unit = {}
    ): List<AddonStreamResult> {
        require(kind == "movie" || kind == "series") { "Tipo de conteúdo Stremio inválido." }
        require(contentId.isNotBlank()) { "É necessário indicar o ID do conteúdo." }
        val addons = extensions.entries()
            .filter {
                it.type == ExtensionType.STREMIO_ADDON && it.enabledByDefault && !it.endpoint.isNullOrBlank()
            }
            // Keep the configured preference explicit: HDHub, then Torrentio,
            // then any other enabled Stremio addons.
            .sortedBy { addonPriority(it.id) }
        return supervisorScope {
            addons.map { addon ->
                async {
                    val result = try {
                        withTimeout(12_000) { loadAddonStreams(addon, kind, contentId) }
                    } catch (cancelled: CancellationException) {
                        // Preserve structured cancellation; a timed-out/closed
                        // screen must not leave sibling addon requests running.
                        throw cancelled
                    } catch (error: Exception) {
                        AddonStreamResult(addon.id, addon.name, emptyList(), error.message ?: "Falha na consulta ao addon.")
                    }
                    // Publish each provider as soon as it responds instead of making
                    // the UI wait for the slowest addon before showing usable sources.
                    onAddonResult(result)
                    result
                }
            }.awaitAll()
        }
    }

    private fun addonPriority(id: String): Int = when (id) {
        "hdhub" -> 0
        "torrentio" -> 1
        else -> 2
    }

    private suspend fun loadAddonStreams(entry: ExtensionEntry, kind: String, contentId: String): AddonStreamResult =
        withContext(Dispatchers.IO) {
            val manifestUrl = entry.endpoint!!.let { if (it.endsWith("/manifest.json")) it else "${it.trimEnd('/')}/manifest.json" }
            val manifest = requestJson(manifestUrl)
            val addonTypes = manifest.optJSONArray("types")
            if (addonTypes != null && (0 until addonTypes.length()).none { addonTypes.optString(it) == kind }) {
                return@withContext AddonStreamResult(entry.id, entry.name, emptyList(), "O addon não suporta conteúdo do tipo $kind.")
            }
            val resources = manifest.optJSONArray("resources")
            val supportsStreams = resources != null && (0 until resources.length()).any { index ->
                when (val resource = resources.opt(index)) {
                    is String -> resource == "stream"
                    is JSONObject -> resource.optString("name") == "stream" &&
                        (resource.optJSONArray("types")?.let { types ->
                            (0 until types.length()).any { types.optString(it) == kind }
                        } ?: true)
                    else -> false
                }
            }
            if (!supportsStreams) return@withContext AddonStreamResult(entry.id, entry.name, emptyList(), "O manifest não declara stream para $kind.")
            val encodedId = URLEncoder.encode(contentId, "UTF-8").replace("%3A", ":")
            val url = manifestUrl.removeSuffix("/manifest.json") + "/stream/$kind/$encodedId.json"
            val response = requestJson(url)
            val rows = response.optJSONArray("streams")
            val candidates = (0 until (rows?.length() ?: 0)).mapNotNull { index ->
                val row = rows?.optJSONObject(index) ?: return@mapNotNull null
                val streamUrl = row.optString("url").takeIf { it.startsWith("http://") || it.startsWith("https://") || it.startsWith("magnet:") }
                val externalUrl = row.optString("externalUrl").takeIf { it.startsWith("http://") || it.startsWith("https://") }
                val infoHash = row.optString("infoHash").takeIf { it.isNotBlank() && it != "null" }
                if (streamUrl == null && infoHash == null && externalUrl == null) return@mapNotNull null
                val direct = streamUrl?.startsWith("http://") == true || streamUrl?.startsWith("https://") == true
                val title = row.optString("title").ifBlank { row.optString("name") }.ifBlank { "Fonte sem descrição" }
                val quality = Regex("(?i)(2160p|4k|1080p|720p|480p)").find(title)?.value?.uppercase() ?: "Desconhecida"
                val fileName = row.optString("fileName").takeIf { it.isNotBlank() && it != "null" }
                val fileIndex = row.optInt("fileIdx", -1)
                val titleSeeders = Regex("(?i)(?:👤\\s*|seeders?\\s*[:=]?\\s*)(\\d+)").find(title)?.groupValues?.getOrNull(1)?.toIntOrNull() ?: 0
                val seeders = row.optInt("seeders", titleSeeders).coerceAtLeast(0)
                val torrentUri = when {
                    streamUrl?.startsWith("magnet:") == true -> streamUrl
                    infoHash != null -> buildMagnet(infoHash, fileName, row.optJSONArray("sources"))
                    else -> null
                }
                StremioStreamCandidate(entry.id, entry.name, title, streamUrl, infoHash, quality, direct, torrentUri, fileIndex, fileName, seeders, externalUrl)
            }.distinctBy { it.url ?: it.torrentUri ?: it.infoHash ?: it.externalUrl }
                .sortedWith(compareByDescending<StremioStreamCandidate> { qualityRank(it.quality) }
                    // Prefer 1080p, then 720p. For equal quality, prefer an in-app
                    // direct stream over a torrent, then the source with more seeders.
                    .thenByDescending { it.directlyPlayable }
                    .thenByDescending { it.seeders })
            AddonStreamResult(entry.id, entry.name, candidates)
        }

    private fun buildMagnet(infoHash: String, fileName: String?, sources: org.json.JSONArray?): String? {
        val hash = infoHash.trim().removePrefix("urn:btih:").takeIf {
            it.matches(Regex("(?i)^[a-f0-9]{40}$")) || it.matches(Regex("(?i)^[a-z2-7]{32}$"))
        } ?: return null
        val parts = mutableListOf("xt=urn:btih:$hash")
        fileName?.takeIf { it.isNotBlank() }?.let {
            parts += "dn=" + URLEncoder.encode(it, "UTF-8")
        }
        if (sources != null) {
            for (index in 0 until sources.length()) {
                val source = sources.optString(index)
                val tracker = when {
                    source.startsWith("tracker:") -> source.removePrefix("tracker:")
                    source.startsWith("tr=") -> source.removePrefix("tr=")
                    else -> null
                }?.takeIf { it.startsWith("udp://") || it.startsWith("https://") || it.startsWith("http://") }
                tracker?.let { parts += "tr=" + URLEncoder.encode(it, "UTF-8") }
            }
        }
        return "magnet:?" + parts.joinToString("&")
    }

    private fun qualityRank(value: String): Int = when (value) {
        "1080P" -> 4
        "720P" -> 3
        "2160P", "4K" -> 2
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
