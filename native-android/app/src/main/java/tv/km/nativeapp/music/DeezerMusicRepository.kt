package tv.km.nativeapp.music

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class DeezerMusicRepository(context: Context) {
    private val preferences = context.getSharedPreferences("km_music_v1", Context.MODE_PRIVATE)

    suspend fun portugalChart(): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseTracks(getJson("https://api.deezer.com/chart/84/tracks?limit=40").optJSONArray("data"))
    }

    suspend fun searchTracks(query: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        if (query.isBlank()) return@withContext emptyList()
        val encoded = URLEncoder.encode(query.trim(), "UTF-8")
        parseTracks(getJson("https://api.deezer.com/search/track?q=$encoded&limit=35").optJSONArray("data"))
    }

    suspend fun favorites(): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseTracks(JSONArray(preferences.getString(KEY_FAVORITES, "[]") ?: "[]"))
    }

    suspend fun toggleFavorite(track: MusicTrack): List<MusicTrack> = withContext(Dispatchers.IO) {
        val current = favorites()
        val updated = if (current.any { it.favoriteKey == track.favoriteKey }) {
            current.filterNot { it.favoriteKey == track.favoriteKey }
        } else listOf(track) + current
        val json = JSONArray()
        updated.forEach { item ->
            json.put(JSONObject().apply {
                put("id", item.id); put("title", item.title); put("artist", item.artist)
                put("cover", item.coverUrl); put("duration", item.durationSeconds); put("preview", item.previewUrl)
            })
        }
        preferences.edit().putString(KEY_FAVORITES, json.toString()).apply()
        updated
    }

    private fun getJson(address: String): JSONObject {
        val connection = URL(address).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "GET"
            connection.connectTimeout = 7000
            connection.readTimeout = 9000
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("User-Agent", "KM Music/1.0 Android TV")
            if (connection.responseCode != HttpURLConnection.HTTP_OK) {
                throw IllegalStateException("Deezer indisponível: HTTP " + connection.responseCode)
            }
            return JSONObject(connection.inputStream.bufferedReader().use { it.readText() })
        } finally { connection.disconnect() }
    }

    private fun parseTracks(rows: JSONArray?): List<MusicTrack> {
        if (rows == null) return emptyList()
        return buildList {
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                if (!row.optBoolean("readable", true)) continue
                val title = row.optString("title").trim()
                val id = row.optLong("id", 0L).toString()
                val artist = row.optJSONObject("artist")?.optString("name").orEmpty()
                val album = row.optJSONObject("album")
                val cover = album?.optString("cover_xl").orEmpty().ifBlank { album?.optString("cover_big").orEmpty() }
                if (title.isBlank() || id == "0") continue
                add(MusicTrack(id, title, artist.ifBlank { "Artista desconhecido" }, cover,
                    row.optInt("duration"), row.optString("preview")))
            }
        }
    }

    private companion object { const val KEY_FAVORITES = "favorite_tracks_json" }
}
