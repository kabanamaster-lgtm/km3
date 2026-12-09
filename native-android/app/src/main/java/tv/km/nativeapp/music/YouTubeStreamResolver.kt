package tv.km.nativeapp.music

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Resolves a direct audio URL from YouTube's player response.
 *
 * Cipher-only formats are deliberately rejected until signature deciphering
 * is implemented. Returning a guessed watch URL as if it were playable would
 * create a broken player experience.
 */
class YouTubeStreamResolver {
    suspend fun resolve(track: MusicTrack): String = withContext(Dispatchers.IO) {
        require(track.id.matches(Regex("[A-Za-z0-9_-]{11}"))) {
            "Identificador de música inválido."
        }
        val endpoint = URL("https://www.youtube.com/youtubei/v1/player? prettyPrint=false")
        val connection = (URL(endpoint.toString().replace("? prettyPrint=false", "?prettyPrint=false"))
            .openConnection() as HttpURLConnection)
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 8000
            connection.readTimeout = 15000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("User-Agent", USER_AGENT)
            connection.setRequestProperty("Origin", "https://www.youtube.com")
            connection.setRequestProperty("Referer", "https://www.youtube.com/")
            val body = JSONObject().apply {
                put("videoId", track.id)
                put("context", JSONObject().apply {
                    put("client", JSONObject().apply {
                        put("clientName", "ANDROID")
                        put("clientVersion", "19.09.37")
                        put("hl", "pt")
                        put("gl", "PT")
                    })
                })
            }
            connection.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val response = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (status !in 200..299) error("O serviço de reprodução respondeu com HTTP $status.")
            val root = JSONObject(response)
            val playability = root.optJSONObject("playabilityStatus")?.optString("status").orEmpty()
            if (playability != "OK") {
                val reason = root.optJSONObject("playabilityStatus")?.optString("reason").orEmpty()
                error(reason.ifBlank { "Esta faixa não está disponível para reprodução." })
            }
            val formats = root.optJSONObject("streamingData")?.optJSONArray("adaptiveFormats")
                ?: error("O YouTube não disponibilizou formatos de áudio.")
            val candidates = buildList {
                for (index in 0 until formats.length()) {
                    val item = formats.optJSONObject(index) ?: continue
                    val mime = item.optString("mimeType")
                    val directUrl = item.optString("url")
                    if (mime.startsWith("audio/") && directUrl.startsWith("https://")) {
                        val bitrate = item.optInt("bitrate", 0)
                        add(Triple(directUrl, mime, bitrate))
                    }
                }
            }
            candidates.maxByOrNull { it.third }?.first
                ?: error("O YouTube só devolveu formatos protegidos; não foi possível obter um stream direto.")
        } finally {
            connection.disconnect()
        }
    }

    private companion object {
        const val USER_AGENT = "com.google.android.youtube/19.09.37 (Linux; U; Android 14) gzip"
    }
}
