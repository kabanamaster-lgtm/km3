package tv.km.nativeapp.music

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Resolves a direct audio URL using independent YouTube player clients.
 *
 * Only explicit HTTPS audio URLs are returned. Cipher-only formats are
 * intentionally rejected rather than being presented as playable streams.
 * YouTube's unofficial Innertube interface can change at any time.
 */
class YouTubeStreamResolver {
    private data class Client(val name: String, val version: String, val userAgent: String, val host: String = "www.youtube.com")

    private val clients = listOf(
        Client("ANDROID_MUSIC", "7.29.52", "com.google.android.apps.youtube.music/7.29.52 (Linux; U; Android 14)", "music.youtube.com"),
        Client("ANDROID", "19.09.37", "com.google.android.youtube/19.09.37 (Linux; U; Android 14) gzip"),
        Client("IOS", "19.45.4", "com.google.ios.youtube/19.45.4 (iPhone16,2; U; CPU iOS 18_0 like Mac OS X)"),
        Client("WEB_REMIX", "1.20241202.01.00", "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36")
    )

    suspend fun resolve(track: MusicTrack): String = withContext(Dispatchers.IO) {
        require(track.id.matches(Regex("[A-Za-z0-9_-]{11}"))) {
            "Identificador de música inválido."
        }
        val failures = mutableListOf<String>()
        for (client in clients) {
            try {
                val url = resolveWithClient(track.id, client)
                if (url != null) return@withContext url
                failures += "${client.name}: sem URL de áudio direto."
            } catch (cancelled: CancellationException) {
                // Do not continue trying other clients after the caller cancels playback.
                throw cancelled
            } catch (error: Exception) {
                failures += "${client.name}: ${error.message ?: "falha na resolução"}"
            }
        }
        error(
            failures.firstOrNull { it.contains("HTTP 403") || it.contains("HTTP 429") }
                ?: failures.firstOrNull { it.contains("não está disponível") }
                ?: "Não foi possível obter um stream de áudio válido. Tenta outra faixa ou novamente mais tarde."
        )
    }

    private fun resolveWithClient(videoId: String, client: Client): String? {
        val connection = (URL("https://${client.host}/youtubei/v1/player?prettyPrint=false")
            .openConnection() as HttpURLConnection)
        try {
            connection.requestMethod = "POST"
            // Keep each fallback attempt bounded: a dead Innertube client
            // must not stall music playback while the resolver tries the next one.
            connection.connectTimeout = 4000
            connection.readTimeout = 6000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("User-Agent", client.userAgent)
            connection.setRequestProperty("Origin", "https://${client.host}")
            connection.setRequestProperty("Referer", "https://${client.host}/")
            val body = JSONObject().apply {
                put("videoId", videoId)
                put("contentCheckOk", true)
                put("racyCheckOk", true)
                put("playbackContext", JSONObject().apply {
                    put("contentPlaybackContext", JSONObject().apply {
                        put("html5Preference", "HTML5_PREF_WANTS")
                    })
                })
                put("context", JSONObject().apply {
                    put("client", JSONObject().apply {
                        put("clientName", client.name)
                        put("clientVersion", client.version)
                        put("hl", "pt")
                        put("gl", "PT")
                    })
                })
            }
            connection.outputStream.use {
                it.write(body.toString().toByteArray(Charsets.UTF_8))
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val response = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (status !in 200..299) error("HTTP $status")
            val root = JSONObject(response)
            val playability = root.optJSONObject("playabilityStatus")
                ?.optString("status").orEmpty()
            if (playability != "OK") {
                val reason = root.optJSONObject("playabilityStatus")
                    ?.optString("reason").orEmpty()
                error(reason.ifBlank { "Esta faixa não está disponível para reprodução." })
            }
            val streaming = root.optJSONObject("streamingData") ?: return null
            val formats = streaming.optJSONArray("adaptiveFormats") ?: return null
            val candidates = buildList {
                for (index in 0 until formats.length()) {
                    val item = formats.optJSONObject(index) ?: continue
                    val mime = item.optString("mimeType")
                    val directUrl = item.optString("url")
                    if (mime.startsWith("audio/") && directUrl.startsWith("https://") &&
                        runCatching { URL(directUrl).host.isNotBlank() }.getOrDefault(false)) {
                        add(
                            Triple(
                                directUrl,
                                item.optInt("bitrate", 0),
                                mime
                            )
                        )
                    }
                }
            }
            return candidates.maxWithOrNull(
                compareBy<Triple<String, Int, String>> { it.second }
                    .thenBy { if (it.third.contains("mp4")) 1 else 0 }
            )?.first
        } finally {
            connection.disconnect()
        }
    }
}
