package tv.km.nativeapp.media

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

enum class MediaKind { MOVIE, SERIES }

data class MediaItem(
    val id: Int,
    val kind: MediaKind,
    val title: String,
    val overview: String,
    val posterPath: String?,
    val backdropPath: String?,
    val date: String,
    val rating: Double
) {
    val year: String get() = date.take(4)
    val posterUrl: String get() = posterPath?.let { "https://image.tmdb.org/t/p/w500$it" }.orEmpty()
    val backdropUrl: String get() = backdropPath?.let { "https://image.tmdb.org/t/p/w1280$it" }.orEmpty()

    companion object {
        fun fromJson(json: JSONObject, kind: MediaKind) = MediaItem(
            id = json.optInt("id"),
            kind = kind,
            title = json.optString(if (kind == MediaKind.MOVIE) "title" else "name"),
            overview = json.optString("overview"),
            posterPath = json.optString("poster_path").takeIf { it.isNotBlank() && it != "null" },
            backdropPath = json.optString("backdrop_path").takeIf { it.isNotBlank() && it != "null" },
            date = json.optString(if (kind == MediaKind.MOVIE) "release_date" else "first_air_date"),
            rating = json.optDouble("vote_average")
        )
    }
}

data class MediaSeason(val number: Int, val name: String, val episodes: Int)
data class MediaEpisode(val id: Int, val number: Int, val name: String, val overview: String, val stillPath: String?)

class TmdbRepository(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("km_tmdb", Context.MODE_PRIVATE)
    private val cache = context.applicationContext.getSharedPreferences("km_tmdb_cache", Context.MODE_PRIVATE)
    private val base = "https://api.themoviedb.org/3"

    fun credential(): String = prefs.getString("read_token", "").orEmpty()
    fun saveCredential(value: String) { prefs.edit().putString("read_token", value.trim()).apply() }
    fun configured(): Boolean = credential().isNotBlank()

    private suspend fun get(path: String, params: Map<String, String> = emptyMap()): JSONObject =
        withContext(Dispatchers.IO) {
            require(configured()) { "Configura o token de acesso TMDb nas opções abaixo." }
            // Explicit endpoint parameters (for example trailer language) take precedence.
            val queryParams = mapOf("language" to "pt-PT") + params
            val query = queryParams.entries.joinToString("&") {
                "${enc(it.key)}=${enc(it.value)}"
            }
            val connection = (URL("$base$path?$query").openConnection() as HttpURLConnection).apply {
                connectTimeout = 9000
                readTimeout = 14000
                requestMethod = "GET"
                setRequestProperty("Accept", "application/json")
                setRequestProperty("Authorization", "Bearer ${credential()}")
            }
            try {
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
                if (status !in 200..299) error("TMDb respondeu HTTP $status.")
                JSONObject(body)
            } finally { connection.disconnect() }
        }

    private fun enc(value: String) = URLEncoder.encode(value, "UTF-8")

    private suspend fun cached(key: String, ttl: Long, block: suspend () -> JSONObject): JSONObject {
        val raw = cache.getString(key, null)
        val saved = runCatching { JSONObject(raw ?: "{}") }.getOrNull()
        val timestamp = saved?.optLong("at") ?: 0L
        val payload = saved?.optJSONObject("data")
        if (payload != null && System.currentTimeMillis() - timestamp <= ttl) return payload
        return try {
            block().also {
                cache.edit().putString(key, JSONObject().put("at", System.currentTimeMillis()).put("data", it).toString()).apply()
            }
        } catch (error: Exception) {
            if (payload != null && System.currentTimeMillis() - timestamp < 30L * 24 * 60 * 60 * 1000) payload else throw error
        }
    }

    suspend fun catalogue(kind: MediaKind, category: String): List<MediaItem> {
        val type = if (kind == MediaKind.MOVIE) "movie" else "tv"
        val providerIds = mapOf("Netflix" to "8", "Max" to "1899", "Prime Video" to "119", "Disney+" to "337", "Apple TV+" to "350", "SkyShowtime" to "1773", "Filmin" to "63")
        val path: String
        val params = mutableMapOf("region" to "PT")
        when (category) {
            "Em destaque" -> path = "/trending/$type/week"
            "A estrear" -> path = if (kind == MediaKind.MOVIE) "/movie/upcoming" else "/tv/on_the_air"
            "Mais populares" -> path = "/$type/popular"
            "Mais bem classificados" -> path = "/$type/top_rated"
            "A ver agora" -> path = if (kind == MediaKind.MOVIE) "/movie/now_playing" else "/tv/on_the_air"
            else -> {
                path = "/discover/$type"
                params["watch_region"] = "PT"
                params["with_watch_monetization_types"] = "flatrate"
                params["sort_by"] = "popularity.desc"
                providerIds[category]?.let { params["with_watch_providers"] = it }
            }
        }
        val data = cached("catalogue:${kind.name}:$category", 8 * 60 * 60 * 1000L) { get(path, params) }
        return data.optJSONArray("results").toItems(kind)
    }

    suspend fun search(kind: MediaKind, query: String): List<MediaItem> {
        if (query.isBlank()) return emptyList()
        val type = if (kind == MediaKind.MOVIE) "movie" else "tv"
        val data = cached("search:${kind.name}:${query.lowercase()}", 30 * 60 * 1000L) {
            get("/search/$type", mapOf("query" to query, "region" to "PT", "include_adult" to "false"))
        }
        return data.optJSONArray("results").toItems(kind)
    }

    suspend fun details(item: MediaItem): JSONObject {
        val type = if (item.kind == MediaKind.MOVIE) "movie" else "tv"
        return cached("details:${item.kind}:${item.id}", 7 * 24 * 60 * 60 * 1000L) {
            get("/$type/${item.id}", mapOf("append_to_response" to "videos,credits,external_ids,recommendations,similar"))
        }
    }

    suspend fun seasons(seriesId: Int): List<MediaSeason> {
        val data = cached("series:$seriesId", 12 * 60 * 60 * 1000L) { get("/tv/$seriesId") }
        val seasons = data.optJSONArray("seasons") ?: JSONArray()
        return (0 until seasons.length()).mapNotNull { i ->
            seasons.optJSONObject(i)?.let { MediaSeason(it.optInt("season_number"), it.optString("name"), it.optInt("episode_count")) }
        }.filter { it.number > 0 }
    }

    suspend fun episodes(seriesId: Int, season: Int): List<MediaEpisode> {
        val data = cached("episodes:$seriesId:$season", 12 * 60 * 60 * 1000L) { get("/tv/$seriesId/season/$season") }
        val rows = data.optJSONArray("episodes") ?: JSONArray()
        return (0 until rows.length()).mapNotNull { i ->
            rows.optJSONObject(i)?.let {
                MediaEpisode(it.optInt("id"), it.optInt("episode_number"), it.optString("name"), it.optString("overview"), it.optString("still_path").takeIf(String::isNotBlank))
            }
        }
    }

    suspend fun trailer(item: MediaItem): String? {
        val type = if (item.kind == MediaKind.MOVIE) "movie" else "tv"
        val data = cached("videos:${item.kind}:${item.id}", 7 * 24 * 60 * 60 * 1000L) {
            get("/$type/${item.id}/videos", mapOf("language" to "en-US"))
        }
        val rows = data.optJSONArray("results") ?: JSONArray()
        val candidates = (0 until rows.length()).mapNotNull { rows.optJSONObject(it) }
        return candidates.firstOrNull { it.optString("site") == "YouTube" && it.optString("type") == "Trailer" && it.optBoolean("official") }?.optString("key")
            ?: candidates.firstOrNull { it.optString("site") == "YouTube" && it.optString("type") == "Trailer" }?.optString("key")
    }

    private fun JSONArray?.toItems(kind: MediaKind): List<MediaItem> {
        val rows = this ?: return emptyList()
        return (0 until rows.length()).mapNotNull { rows.optJSONObject(it)?.let { row -> MediaItem.fromJson(row, kind) } }
            .filter { it.id > 0 && it.title.isNotBlank() }
    }
}
