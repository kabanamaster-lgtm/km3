# KM Native Android TV migration

## Goal

Replace the Flutter presentation layer progressively with a native Android TV application built with Kotlin and Jetpack Compose. The migration is isolated on `km-native-tv-compose-20261209`; the stable branch and `main` are not modified.

## Product direction

- Android TV landscape only; remote-first interaction (D-pad, OK, Back and media keys).
- Nuvio-inspired navigation and focus behavior, implemented independently for KM.
- Spotify-inspired music experience for TV: Home/Música, Search, Library, Favorites, playlists, artist/album pages, queue and a persistent mini-player/full player.
- Movies and Series: progressive catalog loading, details, episodes, trailer discovery, source selection and subtitles.
- TV and Radio: fast channel lists, persistent playback state and remote-friendly fullscreen.
- Preserve KM integrations and product rules: TMDB metadata, Stremio addons, Torrentio disabled by default, MediaFusion removed, built-in OpenSubtitles only, Deezer catalog/search where currently supported, NewPipe/InnerTubeX extraction and native playback where suitable.

## Target architecture

- UI: Kotlin + Jetpack Compose for TV, a single navigation/state model, explicit focus restoration and predictable D-pad graphs.
- Playback: AndroidX Media3/ExoPlayer with dedicated playback services and shared player state.
- Data: repositories and use-cases for TMDB, addons, subtitles, Deezer/music, YouTube extraction, TV and radio.
- Persistence: Room/DataStore for favorites, playlists, preferences, playback position and caches.
- Performance: lifecycle-aware loading, bounded parallel requests, image-size-aware caching, lazy TV rails, stable keys, baseline profiles and frame/jank measurement.

## Migration sequence

1. Establish Compose/TV build configuration and native app entry point on this branch.
2. Build the shared TV shell, theme, remote focus system and navigation.
3. Migrate music end-to-end (search, favorites/library, playlists, artist/album views, queue and player) using a Spotify-for-TV interaction model.
4. Migrate Movies and Series, including details, episodes, trailers, addons, source selection and subtitles.
5. Migrate TV and Radio.
6. Port settings and remaining utilities, then remove Flutter UI/runtime dependencies only after native parity is verified.
7. Run static checks, unit/instrumentation tests and device/remote validation. Create one final APK only after the user explicitly authorizes it.

## Safety and compatibility

- Do not change `main` or the stable release branch.
- Do not remove the existing Flutter implementation or native playback bridges until equivalent native flows are implemented and tested.
- Do not claim zero lag: measure startup, navigation frame time, first-frame playback and network waits separately.
- No APK packaging during migration until the user explicitly authorizes the final build.

## Current implementation checkpoint

The first native workspace now exists under `native-android/`, independently of the Flutter app:

- Kotlin Android application entry point using `ComponentActivity` and Jetpack Compose.
- Dark KM visual theme and landscape TV shell.
- Remote-first navigation scaffold with visible focus state, initial focus, OK selection and Back handling.
- Initial music landing screen and persistent mini-player placeholder.
- Existing Android application ID is retained (`com.example.km_app`) to support a future in-place app migration.
- A dedicated CI job compiles the native Compose Kotlin sources without packaging an APK.

This is a UI/build foundation, not feature parity. Music catalog, Deezer, favorites persistence, playlists, search, lyrics, Media3 playback, TMDB, Stremio addons, OpenSubtitles, TV and radio integrations remain to be migrated and connected. The Flutter implementation remains intact as the reference and compatibility fallback.

## Safe repository cleanup

The migration branch no longer contains the legacy Flutter APK build workflows or the obsolete source-archive extraction workflow. This prevents accidentally generating an old Flutter APK from the native migration branch and removes a workflow that depended on an archived ZIP source.

The Flutter application source, Android player/extractor/torrent bridges, and torrentstream implementation are deliberately retained for now. They are still the compatibility reference and contain behavior that must be migrated before removal. Removing them now would risk losing playback, catalog, and addon functionality. Workflow cleanup reduces repository/CI clutter; it does not by itself reduce installed application size.

No APK was built as part of this cleanup.
