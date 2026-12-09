package tv.km.nativeapp.music

data class MusicTrack(
    val id: String, val title: String, val artist: String, val coverUrl: String,
    val durationSeconds: Int = 0, val previewUrl: String = ""
) {
    val favoriteKey: String get() = "$id:$title:$artist"
}
data class MusicCollection(
    val id: String, val title: String, val subtitle: String, val coverUrl: String,
    val kind: CollectionKind
)
enum class CollectionKind { ALBUM, ARTIST, PLAYLIST }
enum class MusicSection { HOME, SEARCH, LIBRARY }
