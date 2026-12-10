package tv.km.nativeapp.music

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Independent YouTube Music Innertube adapter.
 *
 * This uses the publicly reachable YouTube Music client endpoint and does not
 * embed or redistribute GPL client code. It is an unofficial integration:
 * endpoint behaviour and availability can change without notice.
 */
class YouTubeMusicRepository(context: Context) : MusicCatalogRepository {
    private val preferences = context.getSharedPreferences("km_music_youtube_v1", Context.MODE_PRIVATE)

    override suspend fun portugalDiscovery(): List<MusicTrack> = searchTracks("Top songs Portugal")

    override suspend fun searchTracks(query: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseSearch(search(query), ResultKind.SONG).tracks
            .sortedByDescending { trackQualityScore(it.title, it.artist) }
    }

    override suspend fun searchArtists(query: String): List<MusicArtist> = withContext(Dispatchers.IO) {
        parseSearch(search(query), ResultKind.ARTIST).artists
    }

    override suspend fun searchAlbums(query: String): List<MusicAlbum> = withContext(Dispatchers.IO) {
        parseSearch(search(query), ResultKind.ALBUM).albums
    }

    override suspend fun artistAlbums(artistId: String): List<MusicAlbum> = withContext(Dispatchers.IO) {
        val root = browse(artistId)
        parseBrowse(root).albums
    }

    override suspend fun albumTracks(albumId: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        val root = browse(albumId)
        parseBrowse(root).tracks
    }

    override suspend fun searchPlaylists(query: String): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        parsePlaylists(search(query))
    }

    override suspend fun cachedEditorialPlaylists(): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        readEditorialCache()
    }

    override suspend fun editorialPlaylists(): List<MusicPlaylist> = withContext(Dispatchers.IO) {
        val cached = readEditorialCache()
        val refreshedAt = preferences.getLong(KEY_EDITORIAL_REFRESHED_AT, 0L)
        if (cached.isNotEmpty() && System.currentTimeMillis() - refreshedAt < EDITORIAL_TTL_MS) {
            return@withContext cached
        }

        // Discover editorial shelves from live catalogue responses. We do not
        // manufacture playlist IDs or infer official status from a title.
        val queries = listOf("YouTube Music New Releases", "YouTube Music Pop Hits",
            "YouTube Music Rock Classics", "YouTube Music 80s Hits",
            "YouTube Music 90s Hits", "YouTube Music Dance Electronic",
            "YouTube Music Portugal")
        val fresh = queries.flatMap { query ->
            try {
                parsePlaylists(search(query))
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Keep usable cached editorial shelves when one query fails.
                emptyList()
            }
        }.filter {
            it.provenance == PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL ||
                it.provenance == PlaylistProvenance.YOUTUBE_CHARTS
        }.distinctBy { it.id }.take(24)

        // Never replace a useful stale cache with an empty result from a
        // temporary upstream failure or changed response format.
        if (fresh.isNotEmpty()) {
            writeEditorialCache(fresh)
            preferences.edit().putLong(KEY_EDITORIAL_REFRESHED_AT, System.currentTimeMillis()).apply()
            fresh
        } else cached
    }

    private fun readEditorialCache(): List<MusicPlaylist> {
        val rows = runCatching {
            JSONArray(preferences.getString(KEY_EDITORIAL_PLAYLISTS, "[]") ?: "[]")
        }.getOrDefault(JSONArray())
        return buildList {
            for (index in 0 until rows.length()) {
                val row = rows.optJSONObject(index) ?: continue
                val provenance = runCatching {
                    PlaylistProvenance.valueOf(row.optString("provenance"))
                }.getOrDefault(PlaylistProvenance.UNVERIFIED)
                add(MusicPlaylist(
                    id = row.optString("id"),
                    title = row.optString("title"),
                    curator = row.optString("curator"),
                    coverUrl = row.optString("cover"),
                    trackCount = row.optInt("trackCount"),
                    provenance = provenance
                ))
            }
        }.filter { it.id.isNotBlank() && it.title.isNotBlank() }
    }

    private fun writeEditorialCache(playlists: List<MusicPlaylist>) {
        val rows = JSONArray()
        playlists.forEach { playlist ->
            rows.put(JSONObject().apply {
                put("id", playlist.id)
                put("title", playlist.title)
                put("curator", playlist.curator)
                put("cover", playlist.coverUrl)
                put("trackCount", playlist.trackCount)
                put("provenance", playlist.provenance.name)
            })
        }
        preferences.edit().putString(KEY_EDITORIAL_PLAYLISTS, rows.toString()).apply()
    }

    override suspend fun playlistTracks(playlistId: String): List<MusicTrack> = withContext(Dispatchers.IO) {
        parseBrowse(browse(playlistId)).tracks
    }

    override suspend fun favorites(): List<MusicTrack> = withContext(Dispatchers.IO) {
        val rows = JSONArray(preferences.getString(KEY_FAVORITES, "[]") ?: "[]")
        buildList {
            for (i in 0 until rows.length()) {
                val row = rows.optJSONObject(i) ?: continue
                add(MusicTrack(row.optString("id"), row.optString("title"), row.optString("artist"),
                    row.optString("cover"), row.optInt("duration"), ""))
            }
        }
    }

    override suspend fun toggleFavorite(track: MusicTrack): List<MusicTrack> = withContext(Dispatchers.IO) {
        val current = favorites()
        val updated = if (current.any { it.favoriteKey == track.favoriteKey }) {
            current.filterNot { it.favoriteKey == track.favoriteKey }
        } else listOf(track) + current
        val rows = JSONArray()
        updated.forEach { item ->
            rows.put(JSONObject().apply {
                put("id", item.id); put("title", item.title); put("artist", item.artist)
                put("cover", item.coverUrl); put("duration", item.durationSeconds)
            })
        }
        preferences.edit().putString(KEY_FAVORITES, rows.toString()).apply()
        updated
    }

    private fun search(query: String): JSONObject = post("search", JSONObject().apply {
        put("query", query.trim())
    })

    private fun browse(browseId: String): JSONObject = post("browse", JSONObject().apply {
        put("browseId", browseId)
    })

    private fun post(endpoint: String, payload: JSONObject): JSONObject {
        val url = URL("https://music.youtube.com/youtubei/v1/$endpoint?alt=json")
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 8000
            connection.readTimeout = 12000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Origin", "https://music.youtube.com")
            connection.setRequestProperty("Referer", "https://music.youtube.com/")
            connection.setRequestProperty("User-Agent", USER_AGENT)
            val body = JSONObject().apply {
                put("context", JSONObject().apply {
                    put("client", JSONObject().apply {
                        put("clientName", "WEB_REMIX")
                        put("clientVersion", CLIENT_VERSION)
                        put("hl", "pt")
                        put("gl", "PT")
                    })
                })
                payload.keys().forEach { key -> put(key, payload.get(key)) }
            }.toString()
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val response = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (code !in 200..299) throw IllegalStateException("YouTube Music indisponível (HTTP $code).")
            return JSONObject(response)
        } finally {
            connection.disconnect()
        }
    }

    private enum class ResultKind { SONG, ARTIST, ALBUM }
    private data class Parsed(val tracks: List<MusicTrack> = emptyList(),
                              val artists: List<MusicArtist> = emptyList(),
                              val albums: List<MusicAlbum> = emptyList())

    private fun parseSearch(root: JSONObject, wanted: ResultKind): Parsed {
        val tracks = mutableListOf<MusicTrack>()
        val artists = mutableListOf<MusicArtist>()
        val albums = mutableListOf<MusicAlbum>()
        walk(root) { node ->
            val renderer = node.optJSONObject("musicResponsiveListItemRenderer") ?: return@walk
            val columns = renderer.optJSONArray("flexColumns") ?: JSONArray()
            val texts = mutableListOf<String>()
            for (i in 0 until columns.length()) {
                val text = columns.optJSONObject(i)?.let { findText(it) }.orEmpty()
                if (text.isNotBlank()) texts.add(text)
            }
            val title = texts.firstOrNull().orEmpty()
            if (title.isBlank()) return@walk
            val navigation = findNavigation(renderer)
            val browseId = navigation.first
            val videoId = navigation.second
            val thumbnail = findThumbnail(renderer)
            val subtitle = texts.drop(1).firstOrNull().orEmpty()
            val duration = parseDuration(texts.joinToString(" "))
            when {
                videoId.isNotBlank() && wanted == ResultKind.SONG -> {
                    if (isClearlyNonSongResult(title, subtitle, duration)) return@walk
                    val artist = subtitle.substringBefore(" • ").ifBlank { "Artista desconhecido" }
                    tracks.add(MusicTrack(videoId, title, artist, thumbnail, duration, ""))
                }
                browseId.startsWith("UC") && wanted == ResultKind.ARTIST -> {
                    artists.add(MusicArtist(browseId, title, thumbnail))
                }
                (browseId.startsWith("MPRE") || browseId.startsWith("OLAK")) && wanted == ResultKind.ALBUM -> {
                    albums.add(MusicAlbum(browseId, title, subtitle, thumbnail))
                }
            }
        }
        return Parsed(tracks.distinctBy { it.id }, artists.distinctBy { it.id }, albums.distinctBy { it.id })
    }

    private fun isClearlyNonSongResult(title: String, subtitle: String, durationSeconds: Int): Boolean {
        // Keep this deliberately conservative: reject unmistakable non-music
        // formats from metadata, without discarding ordinary songs with similar titles.
        val metadata = subtitle.lowercase(Locale.ROOT)
        val titleText = title.lowercase(Locale.ROOT)
        val excludedMetadata = listOf(
            "karaoke", "podcast", "full movie", "full episode", "movie clip",
            "film clip", "fan made", "fan-made", "tribute band", "reaction video",
            "cover by", "slowed", "nightcore"
        )
        if (excludedMetadata.any(metadata::contains)) return true
        if (excludedMetadata.any(titleText::contains)) return true
        // Reject live/fan performances whether the marker appears in the title
        // or in the secondary metadata returned by YouTube Music.
        val searchableMetadata = "$titleText $metadata"
        if (Regex("\\b(live|cover|reaction|karaoke)\\b").containsMatchIn(searchableMetadata)) return true
        // Very long search results are usually mixes, performances or non-song uploads.
        // Unknown durations are retained rather than guessed.
        return durationSeconds > 10 * 60
    }

    private fun trackQualityScore(title: String, artist: String): Int {
        val metadata = "$title $artist".lowercase(Locale.ROOT)
        return when {
            "official audio" in metadata -> 5
            " - topic" in metadata || "topic" == artist.trim().lowercase(Locale.ROOT) -> 4
            "official artist channel" in metadata -> 4
            "official lyrics" in metadata || "lyrics" in metadata -> 2
            else -> 0
        }
    }

    private fun parsePlaylists(root: JSONObject): List<MusicPlaylist> {
        val playlists = mutableListOf<MusicPlaylist>()
        walk(root) { node ->
            val renderer = node.optJSONObject("musicResponsiveListItemRenderer") ?: return@walk
            val columns = renderer.optJSONArray("flexColumns") ?: JSONArray()
            val texts = (0 until columns.length()).mapNotNull { index ->
                columns.optJSONObject(index)?.let(::findText)?.takeIf(String::isNotBlank)
            }
            val title = texts.firstOrNull().orEmpty()
            if (title.isBlank()) return@walk
            val browseId = findNavigation(renderer).first
            if (!browseId.startsWith("VL") && !browseId.startsWith("PL")) return@walk
            val curator = texts.drop(1).firstOrNull().orEmpty()
            val provenance = classifyPlaylistCurator(curator)
            playlists.add(MusicPlaylist(browseId, title, curator, findThumbnail(renderer), provenance = provenance))
        }
        return playlists.distinctBy { it.id }
    }

    /**
     * Only explicit, recognizable curator identities receive an official label.
     * A playlist title alone is never evidence of editorial ownership.
     */
    private fun classifyPlaylistCurator(curator: String): PlaylistProvenance {
        val normalized = curator.trim().lowercase()
        return when {
            normalized == "youtube music" || normalized.startsWith("youtube music •") ->
                PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL
            normalized == "youtube charts" || normalized.startsWith("youtube charts •") ->
                PlaylistProvenance.YOUTUBE_CHARTS
            normalized.endsWith(" - topic") || normalized.contains("official artist channel") ->
                PlaylistProvenance.ARTIST_OFFICIAL
            else -> PlaylistProvenance.UNVERIFIED
        }
    }

    private fun parseBrowse(root: JSONObject): Parsed {
        val tracks = mutableListOf<MusicTrack>()
        val albums = mutableListOf<MusicAlbum>()
        walk(root) { node ->
            val renderer = node.optJSONObject("musicResponsiveListItemRenderer") ?: return@walk
            val columns = renderer.optJSONArray("flexColumns") ?: JSONArray()
            val texts = mutableListOf<String>()
            for (i in 0 until columns.length()) {
                val value = columns.optJSONObject(i)?.let { findText(it) }.orEmpty()
                if (value.isNotBlank()) texts.add(value)
            }
            val title = texts.firstOrNull().orEmpty()
            if (title.isBlank()) return@walk
            val (browseId, videoId) = findNavigation(renderer)
            val image = findThumbnail(renderer)
            if (videoId.isNotBlank()) {
                tracks.add(MusicTrack(videoId, title, texts.getOrNull(1).orEmpty(), image,
                    parseDuration(texts.joinToString(" ")), ""))
            } else if (browseId.startsWith("MPRE") || browseId.startsWith("OLAK")) {
                albums.add(MusicAlbum(browseId, title, texts.getOrNull(1).orEmpty(), image))
            }
        }
        return Parsed(tracks.distinctBy { it.id }, albums = albums.distinctBy { it.id })
    }

    private fun walk(value: JSONObject, visit: (JSONObject) -> Unit) {
        visit(value)
        val keys = value.keys()
        while (keys.hasNext()) {
            val child = value.opt(keys.next())
            when (child) {
                is JSONObject -> walk(child, visit)
                is JSONArray -> for (i in 0 until child.length()) child.optJSONObject(i)?.let { walk(it, visit) }
            }
        }
    }

    /**
     * YouTube Music wraps column text in several renderer layers. Resolve the
     * actual simpleText/runs node recursively instead of assuming it is at the
     * top level of musicResponsiveListItemFlexColumnRenderer.
     */
    private fun findText(value: JSONObject): String {
        value.optString("simpleText").takeIf { it.isNotBlank() }?.let { return it.trim() }

        value.optJSONArray("runs")?.let { runs ->
            val text = (0 until runs.length())
                .mapNotNull { index -> runs.optJSONObject(index)?.optString("text")?.takeIf(String::isNotBlank) }
                .joinToString("").trim()
            if (text.isNotBlank()) return text
        }

        value.optJSONObject("text")?.let { nested ->
            val text = findText(nested)
            if (text.isNotBlank()) return text
        }

        val keys = value.keys()
        while (keys.hasNext()) {
            val child = value.opt(keys.next())
            val text = when (child) {
                is JSONObject -> findText(child)
                is JSONArray -> (0 until child.length()).firstNotNullOfOrNull { index ->
                    child.optJSONObject(index)?.let(::findText)?.takeIf(String::isNotBlank)
                }.orEmpty()
                else -> ""
            }
            if (text.isNotBlank()) return text
        }
        return ""
    }

    private fun findNavigation(value: JSONObject): Pair<String, String> {
        var browseId = ""
        var videoId = ""
        walk(value) { node ->
            val endpoint = node.optJSONObject("navigationEndpoint") ?: return@walk
            val browse = endpoint.optJSONObject("browseEndpoint")?.optString("browseId").orEmpty()
            val watch = endpoint.optJSONObject("watchEndpoint")?.optString("videoId").orEmpty()
            if (browseId.isBlank() && browse.isNotBlank()) browseId = browse
            if (videoId.isBlank() && watch.isNotBlank()) videoId = watch
        }
        return browseId to videoId
    }

    private fun findThumbnail(value: JSONObject): String {
        var result = ""
        walk(value) { node ->
            if (result.isNotBlank()) return@walk
            val thumbs = node.optJSONObject("thumbnail")?.optJSONArray("thumbnails")
                ?: node.optJSONObject("thumbnailRenderer")?.optJSONObject("musicThumbnailRenderer")
                    ?.optJSONObject("thumbnail")?.optJSONArray("thumbnails")
            if (thumbs != null && thumbs.length() > 0) {
                val last = thumbs.optJSONObject(thumbs.length() - 1)
                result = last?.optString("url").orEmpty()
            }
        }
        return result
    }

    private fun parseDuration(value: String): Int {
        // YouTube Music can return either MM:SS or HH:MM:SS. Match a complete
        // time token so we do not mistake the tail of a long duration for MM:SS.
        val match = Regex("""(?<!\d)(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?!\d)""")
            .find(value) ?: return 0
        val hours = match.groupValues[1].takeIf(String::isNotBlank)?.toIntOrNull() ?: 0
        val minutes = match.groupValues[2].toIntOrNull() ?: return 0
        val seconds = match.groupValues[3].toIntOrNull() ?: return 0
        if (seconds !in 0..59 || (hours > 0 && minutes !in 0..59)) return 0
        return hours * 3600 + minutes * 60 + seconds
    }

    private companion object {
        const val KEY_FAVORITES = "favorite_tracks_json"
        const val KEY_EDITORIAL_PLAYLISTS = "editorial_playlists_json"
        const val KEY_EDITORIAL_REFRESHED_AT = "editorial_playlists_refreshed_at"
        const val EDITORIAL_TTL_MS = 6 * 60 * 60 * 1000L
        const val CLIENT_VERSION = "1.20261203.01.00"
        const val USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
    }
}
