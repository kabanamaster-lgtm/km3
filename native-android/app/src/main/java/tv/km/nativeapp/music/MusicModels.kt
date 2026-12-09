package tv.km.nativeapp.music

data class MusicTrack(
    val id: String, val title: String, val artist: String, val coverUrl: String,
    val durationSeconds: Int = 0, val previewUrl: String = ""
) {
    val favoriteKey: String get() = "$id:$title:$artist"
}

data class MusicArtist(
    val id: String, val name: String, val pictureUrl: String,
    val albumCount: Int = 0
)

data class MusicAlbum(
    val id: String, val title: String, val artist: String, val coverUrl: String,
    val trackCount: Int = 0
)

enum class PlaylistProvenance { DEEZER_CHARTS, DEEZER_SEARCH, YOUTUBE_MUSIC_EDITORIAL, YOUTUBE_CHARTS, ARTIST_OFFICIAL, UNVERIFIED }

data class MusicPlaylist(
    val id: String,
    val title: String,
    val curator: String,
    val coverUrl: String,
    val trackCount: Int = 0,
    val provenance: PlaylistProvenance = PlaylistProvenance.UNVERIFIED
)

data class MusicCollection(
    val id: String, val title: String, val subtitle: String, val coverUrl: String,
    val kind: CollectionKind
)
enum class CollectionKind { ALBUM, ARTIST, PLAYLIST }
enum class MusicSection { HOME, SEARCH, LIBRARY }

data class SyncedLyricLine(val timeMs: Long, val text: String)

/**
 * Catalog boundary shared by the native UI and any music provider.
 * Provider-specific network models must not leak into the Compose layer.
 */
interface MusicCatalogRepository {
    suspend fun portugalDiscovery(): List<MusicTrack>
    suspend fun searchTracks(query: String): List<MusicTrack>
    suspend fun searchArtists(query: String): List<MusicArtist>
    suspend fun searchAlbums(query: String): List<MusicAlbum>
    suspend fun artistAlbums(artistId: String): List<MusicAlbum>
    suspend fun albumTracks(albumId: String): List<MusicTrack>
    suspend fun favorites(): List<MusicTrack>
    suspend fun toggleFavorite(track: MusicTrack): List<MusicTrack>
    suspend fun searchPlaylists(query: String): List<MusicPlaylist> = emptyList()
    suspend fun playlistTracks(playlistId: String): List<MusicTrack> = emptyList()
    suspend fun cachedEditorialPlaylists(): List<MusicPlaylist> = emptyList()
    suspend fun editorialPlaylists(): List<MusicPlaylist> = emptyList()
}
