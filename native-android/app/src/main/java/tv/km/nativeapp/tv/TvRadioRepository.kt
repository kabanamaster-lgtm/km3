package tv.km.nativeapp.tv

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

enum class TvRadioMode { TV, RADIO }

data class LiveChannel(
    val id: String,
    val name: String,
    val streamUrl: String,
    val logoUrl: String = "",
    val group: String = ""
)

class TvRadioRepository(
    private val playlistUrl: String = "https://m3upt.com/iptv"
) {
    suspend fun load(mode: TvRadioMode): List<LiveChannel> = withContext(Dispatchers.IO) {
        val connection = (URL(playlistUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10_000
            readTimeout = 15_000
            setRequestProperty("User-Agent", "KM-TV/1.0")
        }
        try {
            require(connection.responseCode in 200..299) { "A lista de canais respondeu com HTTP ${connection.responseCode}." }
            val channels = parseM3u(connection.inputStream.bufferedReader(Charsets.UTF_8).readLines())
            when (mode) {
                TvRadioMode.TV -> channels.filter(::isPortugueseTv)
                    .sortedWith(compareBy<LiveChannel>({ tvPriority(it) }, { it.name.lowercase(Locale.ROOT) }))
                TvRadioMode.RADIO -> channels.filter(::isAllowedRadio)
                    .distinctBy { radioRank(it) }
                    .sortedBy(::radioRank)
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun parseM3u(lines: List<String>): List<LiveChannel> {
        val result = mutableListOf<LiveChannel>()
        var name = ""
        var id = ""
        var logo = ""
        var group = ""
        lines.forEach { raw ->
            val line = raw.trim()
            if (line.startsWith("#EXTINF", ignoreCase = true)) {
                fun attr(key: String): String {
                    val marker = "$key=\""
                    val start = line.indexOf(marker, ignoreCase = true)
                    if (start < 0) return ""
                    val valueStart = start + marker.length
                    val end = line.indexOf('"', valueStart)
                    return if (end >= valueStart) line.substring(valueStart, end) else ""
                }
                id = attr("tvg-id")
                logo = attr("tvg-logo")
                group = attr("group-title")
                name = line.substringAfterLast(',', "Canal").trim()
                    .replace("&amp;", "&").replace("&quot;", "\"")
            } else if (line.isNotEmpty() && !line.startsWith("#") && name.isNotBlank()) {
                val url = runCatching { URL(line) }.getOrNull()
                if (url != null && (url.protocol == "http" || url.protocol == "https")) {
                    result += LiveChannel(id.ifBlank { "${name.lowercase(Locale.ROOT)}-${result.size}" }, name, line, logo, group)
                }
                name = ""; id = ""; logo = ""; group = ""
            }
        }
        return result
    }

    private fun normal(value: String) = value.lowercase(Locale.ROOT)
        .replace("á", "a").replace("à", "a").replace("ã", "a").replace("â", "a")
        .replace("é", "e").replace("ê", "e").replace("í", "i").replace("ó", "o")
        .replace("õ", "o").replace("ô", "o").replace("ú", "u").replace("ç", "c")
        .replace(Regex("[^a-z0-9]"), "")

    private fun isPortugueseTv(channel: LiveChannel): Boolean {
        val n = normal(channel.name)
        // Keep the main Portuguese national/news/cultural channels instead of
        // accidentally reducing the TV tab to TVI + CNN when the M3U is broad.
        val portuguesePrefixes = listOf(
            "rtp1", "rtp2", "rtp3", "rtpmemoria", "rtpafrica", "rtpinternacional",
            "sic", "now", "cmtv", "portocanal", "canal11", "benficatv", "sportingtv",
            "tvi", "vmaistvi", "vtvi", "cnnportugal"
        )
        return portuguesePrefixes.any { prefix -> n.startsWith(prefix) } ||
            n == "cnn" || n == "cnninternational" || n.startsWith("cnnint")
    }

    private fun radioRank(channel: LiveChannel): Int {
        val n = normal(channel.name)
        fun matches(vararg aliases: String) = aliases.any { alias ->
            val suffix = n.removePrefix(alias)
            n == alias || (n.startsWith(alias) && suffix in setOf("fm", "hd", "radio", "pt", "portugal"))
        }
        return when {
            matches("radiocomercial", "comercial") -> 0
            matches("megahits") -> 1
            matches("m80") -> 2
            matches("antena1") -> 3
            matches("smoothfm", "smooth") -> 4
            matches("observador") -> 5
            else -> Int.MAX_VALUE
        }
    }

    private fun isAllowedRadio(channel: LiveChannel): Boolean =
        // The six-station whitelist is authoritative; playlist group metadata is inconsistent.
        radioRank(channel) != Int.MAX_VALUE

    private fun tvPriority(channel: LiveChannel): Int {
        val n = normal(channel.name)
        return when {
            n.startsWith("cnnportugal") -> 0
            n.startsWith("rtp1") -> 1
            n.startsWith("tvi") || n.startsWith("vmaistvi") || n.startsWith("vtvi") -> 2
            n.startsWith("sic") -> 3
            n.startsWith("rtp2") || n.startsWith("rtp3") -> 4
            n == "cnninternational" || n.startsWith("cnnint") || n == "cnn" -> 9
            else -> 5
        }
    }
}
