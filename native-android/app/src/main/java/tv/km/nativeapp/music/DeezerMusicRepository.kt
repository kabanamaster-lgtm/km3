package tv.km.nativeapp.music

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class DeezerMusicRepository(context: Context) : MusicCatalogRepository {
    private val preferences = context.getSharedPreferences("km_music_v1", Context.MODE_PRIVATE)

    override suspend fun portugalDiscovery(): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseTracks(getJson("https://api.deezer.com/chart/84/tracks?limit=40").optJSONArray("data"))
    }

    override suspend fun searchTracks(query: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        if (query.isBlank()) return@withContext emptyList()
        parseTracks(searchJson("track", query).optJSONArray("data"))
    }

    override suspend fun searchArtists(query: String): List<MusicArtist> = withContext(Dispatchers.IO) {
        if (query.isBlank()) return@withContext emptyList()
        val rows = searchJson("artist", query).optJSONArray("data") ?: return@withContext emptyList()
        buildList {
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val id = row.optLong("id", 0).toString()
                val name = row.optString("name").trim()
                if (id != "0" && name.isNotBlank()) add(
                    MusicArtist(id, name, row.optString("picture_xl").ifBlank { row.optString("picture_big") },
                        row.optInt("nb_album"))
                )
            }
        }
    }

    override suspend fun searchAlbums(query: String): List<MusicAlbum> = withContext(Dispatchers.IO) {
        if (query.isBlank()) return@withContext emptyList()
        val rows = searchJson("album", query).optJSONArray("data") ?: return@withContext emptyList()
        buildList {
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val id = row.optLong("id", 0).toString()
                val title = row.optString("title").trim()
                if (id != "0" && title.isNotBlank()) {
                    val artist = row.optJSONObject("artist")?.optString("name").orEmpty()
                    add(MusicAlbum(id, title, artist, row.optString("cover_xl").ifBlank { row.optString("cover_big") },
                        row.optInt("nb_tracks")))
                }
            }
        }
    }

    override suspend fun artistAlbums(artistId: String): List<MusicAlbum> = withContext(Dispatchers.IO) {
        val rows = getJson("https://api.deezer.com/artist/${artistId}/albums?limit=50").optJSONArray("data")
            ?: return@withContext emptyList()
        buildList {
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val id = row.optLong("id", 0).toString()
                val title = row.optString("title").trim()
                if (id != "0" && title.isNotBlank()) add(
                    MusicAlbum(id, title, "", row.optString("cover_xl").ifBlank { row.optString("cover_big") },
                        row.optInt("nb_tracks"))
                )
            }
        }
    }

    override suspend fun albumTracks(albumId: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        val album = getJson("https://api.deezer.com/album/${albumId}")
        val rows = getJson("https://api.deezer.com/album/${albumId}/tracks?limit=100").optJSONArray("data")
            ?: return@withContext emptyList()
        val artist = album.optJSONObject("artist")?.optString("name").orEmpty().ifBlank { "Artista desconhecido" }
        val cover = album.optString("cover_xl").ifBlank { album.optString("cover_big") }
        buildList {
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                val id = row.optLong("id", 0).toString()
                val title = row.optString("title").trim()
                if (id != "0" && title.isNotBlank()) add(
                    MusicTrack(id, title, artist, cover, row.optInt("duration"), row.optString("preview"))
                )
            }
        }
    }

    override suspend fun searchPlaylists(query: String): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        if (query.isBlank()) return@withContext emptyList()
        parsePlaylists(searchJson("playlist", query).optJSONArray("data"), PlaylistProvenance.DEEZER_SEARCH)
    }

    override suspend fun playlistTracks(playlistId: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        require(playlistId.matches(Regex("\\d+"))) { "Identificador de playlist Deezer inválido." }
        parseTracks(getJson("https://api.deezer.com/playlist/$playlistId/tracks?limit=100").optJSONArray("data"))
    }

    override suspend fun cachedEditorialPlaylists(): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        readEditorialPlaylistCache()
    }

    override suspend fun editorialPlaylists(): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        val cached = readEditorialPlaylistCache()
        val refreshedAt = preferences.getLong(KEY_EDITORIAL_REFRESHED_AT, 0L)
        if (cached.isNotEmpty() && System.currentTimeMillis() - refreshedAt < EDITORIAL_TTL_MS) return@withContext cached
        val fresh = runCatching {
            parsePlaylists(getJson("https://api.deezer.com/chart/84/playlists?limit=24").optJSONArray("data"), PlaylistProvenance.DEEZER_CHARTS)
        }.getOrDefault(emptyList())
        if (fresh.isNotEmpty()) {
            writeEditorialPlaylistCache(fresh)
            preferences.edit().putLong(KEY_EDITORIAL_REFRESHED_AT, System.currentTimeMillis()).apply()
            fresh
        } else cached
    }

    private fun parsePlaylists(rows: JSONArray?, provenance: PlaylistProvenance): List<MusicPlaylist> {
        if (rows == null) return emptyList()
        return buildList {
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                val id = row.optLong("id", 0L).toString()
                val title = row.optString("title").trim()
                if (id == "0" || title.isBlank()) continue
                val curator = row.optJSONObject("user")?.optString("name").orEmpty().ifBlank { "Deezer" }
                val cover = row.optString("picture_xl").ifBlank { row.optString("picture_big") }
                add(MusicPlaylist(id, title, curator, cover, row.optInt("nb_tracks"), provenance))
            }
        }.distinctBy { it.id }
    }

    private fun readEditorialPlaylistCache(): List<MusicPlaylist> {
        val rows = runCatching { JSONArray(preferences.getString(KEY_EDITORIAL_PLAYLISTS, "[]") ?: "[]") }.getOrDefault(JSONArray())
        return buildList {
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                add(MusicPlaylist(row.optString("id"), row.optString("title"), row.optString("curator"),
                    row.optString("cover"), row.optInt("trackCount"), PlaylistProvenance.DEEZER_CHARTS))
            }
        }.filter { it.id.isNotBlank() && it.title.isNotBlank() }
    }

    private fun writeEditorialPlaylistCache(playlists: List<MusicPlaylist>) {
        val rows = JSONArray()
        playlists.forEach { playlist -> rows.put(JSONObject().apply {
            put("id", playlist.id); put("title", playlist.title); put("curator", playlist.curator)
            put("cover", playlist.coverUrl); put("trackCount", playlist.trackCount)
        }) }
        preferences.edit().putString(KEY_EDITORIAL_PLAYLISTS, rows.toString()).apply()
    }
    override suspend fun favorites(): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseTracks(JSONArray(preferences.getString(KEY_FAVORITES, "[]") ?: "[]"))
    }

    override suspend fun toggleFavorite(track: MusicTrack): List<MusicTrack> = withContext(Dispatchers.IO) {
        val current = favorites()
        val updated = if (current.any { it.favoriteKey == track.favoriteKey }) current.filterNot {
            it.favoriteKey == track.favoriteKey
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

    private fun searchJson(type: String, query: String): JSONObject {
        val encoded = URLEncoder.encode(query.trim(), "UTF-8")
        return getJson("https://api.deezer.com/search/$type?q=$encoded&limit=35")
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

    private companion object {
        const val KEY_FAVORITES = "favorite_tracks_json"
        const val KEY_EDITORIAL_PLAYLISTS = "deezer_editorial_playlists_json"
        const val KEY_EDITORIAL_REFRESHED_AT = "deezer_editorial_refreshed_at"
        const val EDITORIAL_TTL_MS = 6 * 60 * 60 * 1000L
    }
}
