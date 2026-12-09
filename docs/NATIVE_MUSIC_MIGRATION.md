# KM native music migration — YouTube Music

## Product decision
The native KM music area is moving away from Deezer and will use YouTube Music as its catalog and discovery source. The UI is designed specifically for landscape Android TV and D-pad navigation, taking architectural inspiration from Mochy Music without copying its application code or mobile-first layouts.

## Reference findings
- Mochy is a Kotlin/Jetpack Compose application and its TV area has dedicated Home, Search, Library and Player surfaces.
- Mochy's catalog is routed through its `CatalogBackend` abstraction and an installed `.mochypck` catalog module. It is not simply a direct call to InnertubeX for every catalog operation.
- Mochy uses Media3/ExoPlayer for playback and references the InnertubeX stream extraction engine.
- The Mochy repository is GPL-3.0. InnertubeX is also GPL-3.0. Do not copy their source into KM or add a GPL dependency without an explicit licensing decision. Prefer a clean, independently implemented adapter and review the licensing implications before selecting a dependency.

## KM home shelves
The home page should be populated by real YouTube Music data, not hard-coded fake playlists. Target shelves:
1. New Releases
2. Pop Hits
3. Today's Hits / Top Hits
4. 80s Hits
5. 90s Hits
6. Rock Classics
7. Dance / Electronic Hits
8. Portuguese Hits
9. Relax / Chill
10. Most listened / charts

Shelf availability and ordering should be driven by returned catalog data and region (Portugal), with graceful hiding of unavailable shelves. Use horizontal artwork cards suitable for TV, clear focus outlines, and a D-pad-friendly "Ver tudo" route. Selecting a playlist opens its track list and supports play-all, queue and save-to-library.

## Native architecture
- Catalog/search adapter: YouTube Music browse, search, playlists, artists, albums and tracks.
- Stream resolver: independently selected YouTube audio stream extraction implementation; evaluate InnertubeX APIs and license before integration.
- Playback: AndroidX Media3 ExoPlayer with a foreground MediaSession service, audio-first playback, queue, next/previous, retry, stream cache and next-track preloading.
- Persistence: local favorites, playlists and playback state. No mandatory account sign-in for basic favorites.
- UI: Compose TV navigation, remote-first focus graph, Music Home, Search, Library, Playlist/Artist/Album details, Player and Lyrics.

## Migration constraints
- Deezer is not to remain the long-term catalog or fallback. Remove its repository only after YouTube Music catalog/search and playback paths have passed validation.
- Do not use 30-second previews as full playback.
- Do not claim playback works until real full-length streams have been tested.
- Preserve LRCLIB synced lyrics where matching is reliable; evaluate YouTube Music captions as an additional source only if licensing and synchronization behavior are acceptable.
- Do not modify Movies, Series, TV or Radio as part of this music migration.
- Do not package an APK until the full native app migration is complete and the user explicitly authorizes the final build.


## Editorial authenticity and official YouTube Music playlists

The user requires an end-to-end premium music experience, not a generic list of user-generated compilations.

### Source trust policy
- Prefer YouTube Music editorial/official destinations and shelves surfaced by the YouTube Music browse experience for the Portugal locale.
- Do not treat a playlist as official merely because its title says "Official", "Hits", "New Releases", "80s" or "90s".
- A playlist is eligible for the "official/editorial" shelves only when its origin/curator/channel metadata is verifiably YouTube Music, YouTube Charts, or a recognized official label/artist channel. Keep the provenance metadata with the playlist.
- Exclude ordinary user-created playlists from editorial shelves. User-created playlists may appear only in a clearly separate community/user playlist area if that feature is later requested.
- If official editorial provenance cannot be verified for a shelf, hide it or show a truthful fallback label; never fabricate official playlists or seed fixed playlist IDs as if they were current.

### Dynamic refresh
- Fetch editorial shelves and their continuation pages from YouTube Music at runtime; cache responses with bounded freshness and stale-while-revalidate behavior.
- Refresh on app entry when stale, and provide pull/remote refresh; do not make a full network fetch block first paint.
- Respect locale/region Portugal and surface actual availability. Editorial playlists, chart lists and release collections change over time; do not hardcode their contents.
- Keep stable playlist IDs and provenance so saved items can be re-resolved when titles/artwork change.

### Whole-app experience
- Home: editorial shelves including New Releases, Pop Hits, current top hits, 80s, 90s, Rock, Dance/Electronic, Portuguese Hits and Chill, only when verified official/editorial data is available.
- Search: rank tracks, artists, albums and official/editorial playlists; identify official artist/label sources and do not silently elevate user-made compilations.
- Playlist detail: show source/curator, refreshed date, artwork, track list, play all, shuffle, queue and save.
- Artist/album detail: official artist/album identity, releases, top tracks and related catalog navigation.
- Library: local favorites and saved official playlists, with sync/refresh and graceful handling of removed content.
- Player: queue continuity, artwork, synchronized lyrics, remote-friendly controls and clear current source.
- Every list/detail surface must support D-pad focus, OK, Back and loading/error/empty states.

### Licensing and reliability gate
Do not vendor Mochy or InnertubeX GPL-3.0 source into KM. Before adding any GPL library dependency, make an explicit compatibility decision. Keep the catalog API behind an adapter so a separately licensed implementation can replace it. Verify the current upstream license and API contract before dependency integration.
