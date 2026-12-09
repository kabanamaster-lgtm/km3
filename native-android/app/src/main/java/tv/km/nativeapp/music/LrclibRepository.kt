package tv.km.nativeapp.music

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

class LrclibRepository {
    suspend fun findSyncedLyrics(track: MusicTrack, playbackDurationSeconds: Double = 0.0): List<SyncedLyricLine> =
        withContext(Dispatchers.IO) {
            val query = "artist_name=${URLEncoder.encode(track.artist, "UTF-8")}" +
                "&track_name=${URLEncoder.encode(track.title, "UTF-8")}"
            val connection = URL("https://lrclib.net/api/search?$query").openConnection() as HttpURLConnection
            try {
                connection.requestMethod = "GET"
                connection.connectTimeout = 7000
                connection.readTimeout = 12000
                connection.setRequestProperty("Accept", "application/json")
                connection.setRequestProperty("User-Agent", "KM Music/1.0 Android")
                if (connection.responseCode != HttpURLConnection.HTTP_OK) {
                    throw IllegalStateException("LRCLIB indisponível: HTTP ${connection.responseCode}")
                }
                val rows = JSONArray(connection.inputStream.bufferedReader().use { it.readText() })
                val wantedTitle = normalize(track.title)
                val wantedArtist = normalize(track.artist)
                data class Candidate(val lrc: String, val score: Int)
                val candidates = ArrayList<Candidate>()
                for (i in 0 until rows.length()) {
                    val row = rows.optJSONObject(i) ?: continue
                    val lrc = row.optString("syncedLyrics").trim()
                    if (lrc.isEmpty()) continue
                    val title = normalize(row.optString("trackName"))
                    val artist = normalize(row.optString("artistName"))
                    var score = 0
                    if (title == wantedTitle) score += 100
                    else if (title.isNotEmpty() && (title.contains(wantedTitle) || wantedTitle.contains(title))) score += 35
                    if (artist == wantedArtist) score += 100
                    else if (artist.isNotEmpty() && (artist.contains(wantedArtist) || wantedArtist.contains(artist))) score += 35
                    val duration = row.optDouble("duration", -1.0)
                    if (playbackDurationSeconds > 0 && duration > 0) {
                        val difference = kotlin.math.abs(duration - playbackDurationSeconds)
                        score += when {
                            difference <= 2 -> 100
                            difference <= 5 -> 75
                            difference <= 10 -> 45
                            difference <= 15 -> 10
                            else -> -100
                        }
                    } else if (duration > 0) score += 5
                    val version = "${row.optString("trackName")} ${row.optString("albumName")}".lowercase()
                    if (Regex("""\\b(live|remix|karaoke|cover|demo|acoustic|sped up|slowed|reverb)\\b""").containsMatchIn(version)) {
                        score -= 35
                    }
                    val titleMatches = title == wantedTitle ||
                        (title.isNotEmpty() && wantedTitle.isNotEmpty() &&
                            (title.contains(wantedTitle) || wantedTitle.contains(title)))
                    val artistMatches = artist == wantedArtist ||
                        (artist.isNotEmpty() && wantedArtist.isNotEmpty() &&
                            (artist.contains(wantedArtist) || wantedArtist.contains(artist)))
                    if (titleMatches && artistMatches && (playbackDurationSeconds <= 0 || duration <= 0 ||
                            kotlin.math.abs(duration - playbackDurationSeconds) <= 15) && score >= 150) {
                        candidates.add(Candidate(lrc, score))
                    }
                }
                val selected = candidates.maxByOrNull { it.score }
                    ?: throw IllegalStateException("Não encontrei uma letra sincronizada compatível com esta versão.")
                val stamp = Regex("""\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?]""")
                buildList {
                    selected.lrc.lineSequence().forEach { raw ->
                        val matches = stamp.findAll(raw).toList()
                        if (matches.isEmpty()) return@forEach
                        val text = stamp.replace(raw, "").trim()
                        if (text.isEmpty()) return@forEach
                        matches.forEach { match ->
                            val minutes = match.groupValues[1].toLongOrNull() ?: 0L
                            val seconds = match.groupValues[2].toLongOrNull() ?: 0L
                            val fraction = match.groupValues[3].padEnd(3, '0').take(3).toLongOrNull() ?: 0L
                            add(SyncedLyricLine((minutes * 60 + seconds) * 1000 + fraction, text))
                        }
                    }
                }.sortedBy { it.timeMs }
            } finally {
                connection.disconnect()
            }
        }

    private fun normalize(value: String): String = value.lowercase()
        .replace(Regex("""\\([^)]*\\)|\\[[^]]*]"""), " ")
        .replace(Regex("""\\b(feat|featuring|ft)\\.?\\b.*$"""), "")
        .replace(Regex("""[^a-z0-9]+"""), " ")
        .trim()
        .replace(Regex("""\\s+"""), " ")
}
