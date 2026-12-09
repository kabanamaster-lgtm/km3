# KM Native Android TV migration

## Goal

Replace the Flutter presentation layer progressively with a native Android application built with Kotlin and Jetpack Compose. Android TV is the primary target; Android tablets in landscape are a supported secondary target. The migration is isolated on `km-native-tv-compose-20261209`; the stable branch and `main` are not modified.

## Product direction

- **Primary platform: Android TV, landscape only.** Every core flow must be fully usable with a remote: D-pad navigation, visible focus, OK/Select, Back and media keys.
- **Secondary platform: Android tablet, landscape only.** The same screens and features must also support direct touch, with comfortable hit targets, spacing and scroll behavior. Touch must not be required for TV, and a remote must not be required for tablet.
- Do not provide a portrait layout or allow the app to rotate into portrait. Keep the experience landscape on both device types.
- Use one shared feature set and navigation model, with adaptive sizing/layout where necessary for TV distance and tablet touch ergonomics; do not create a reduced tablet-only app.
- Nuvio-inspired navigation and focus behavior, implemented independently for KM.
- Modern, clearly categorized sections and consistent visual language across the whole app. Every actionable control must be discoverable and operable by both remote and touch.
- Spotify-inspired music experience: Home/Música, Search, Library, Favorites, official/editorial playlists, artist/album pages, queue and persistent mini-player/full player.
- Movies and Series: progressive catalog loading, details, episodes, trailer discovery, source selection and subtitles.
- TV and Radio: fast channel lists, persistent playback state and remote-friendly fullscreen.
- Preserve KM integrations and product rules: TMDB metadata, Stremio addons, Torrentio disabled by default, MediaFusion removed, built-in OpenSubtitles only, YouTube Music catalog/search and official/editorial playlist discovery, LRCLIB lyrics where suitable, and native Media3 playback.

## Interaction and accessibility requirements

- TV focus order must be intentional across navigation, category rails, cards, dialogs, player controls and settings. No dead ends or controls that can only be reached by touch.
- Focus must be visually obvious at normal TV viewing distance, restored when returning from details/player, and move predictably with D-pad directions. OK activates the focused item; Back closes the current layer or returns to the previous screen without unexpectedly stopping playback.
- Tablet touch must activate the same actions. Use sufficiently large touch targets, generous spacing, clear pressed/selected states, and scrolling that does not conflict with horizontal carousels.
- Shared components should expose semantic click/focus behavior rather than implementing separate, inconsistent actions for touch and remote.
- Test both input methods on actual device/emulator profiles before declaring feature parity.

## Target architecture

- UI: Kotlin + Jetpack Compose, shared navigation/state model, adaptive landscape layouts, semantic controls, explicit focus restoration and predictable D-pad graphs.
- Playback: AndroidX Media3/ExoPlayer with dedicated playback services and shared player state.
- Data: repositories and use-cases for TMDB, addons, subtitles, YouTube Music, YouTube stream extraction, TV and radio.
- Persistence: Room/DataStore for favorites, playlists, preferences, playback position and caches.
- Performance: lifecycle-aware loading, bounded parallel requests, image-size-aware caching, lazy rails, stable keys, baseline profiles and frame/jank measurement.

## Migration sequence

1. Establish Compose/TV build configuration and native app entry point on this branch.
2. Build the shared landscape shell, theme, category navigation, remote focus system and touch interaction layer.
3. Migrate music end-to-end (YouTube Music search, official/editorial playlists, favorites/library, artist/album views, queue, lyrics and Media3 player).
4. Migrate Movies and Series, including details, episodes, trailers, addons, source selection and subtitles.
5. Migrate TV and Radio.
6. Port settings and remaining utilities, then remove Flutter UI/runtime dependencies only after native parity is verified.
7. Run static checks, unit/instrumentation tests and device validation on Android TV with a remote and on a landscape tablet with touch. Create one final APK only after the user explicitly authorizes it.

## Safety and compatibility

- Do not change `main` or the stable release branch.
- Do not remove the existing Flutter implementation or native playback bridges until equivalent native flows are implemented and tested.
- Do not claim zero lag: measure startup, navigation frame time, first-frame playback and network waits separately.
- Do not package an APK during migration until the user explicitly authorizes the final build.
- Do not copy GPL-licensed source or add GPL dependencies without an explicit licensing decision; use independent adapters and verify dependency terms.

## Current implementation checkpoint

The first native workspace exists under `native-android/`, independently of the Flutter app:

- Kotlin Android application entry point using `ComponentActivity` and Jetpack Compose.
- Dark KM visual theme and landscape TV shell.
- Remote-first navigation scaffold with visible focus state, initial focus, OK selection and Back handling.
- Initial music landing screen and persistent mini-player placeholder.
- Existing Android application ID is retained (`com.example.km_app`) to support a future in-place app migration.
- A dedicated CI job compiles native Compose Kotlin sources without packaging an APK.
- The manifest currently locks the activity to landscape and declares touchscreen hardware as optional, allowing installation on both TV devices and touch tablets.

This is a UI/build foundation, not feature parity. The current native music implementation is still an early scaffold and must be migrated from the temporary Deezer-backed implementation to the approved YouTube Music direction. Official playlist provenance, full-length stream extraction, Media3 playback, complete music navigation, TMDB, Stremio addons, OpenSubtitles, TV and radio integrations remain to be migrated and connected. The Flutter implementation remains intact as the reference and compatibility fallback.

## Safe repository cleanup

The migration branch no longer contains the legacy Flutter APK build workflows or the obsolete source-archive extraction workflow. This prevents accidentally generating an old Flutter APK from the native migration branch and removes a workflow that depended on an archived ZIP source.

The Flutter application source, Android player/extractor/torrent bridges, and torrentstream implementation are deliberately retained for now. They are still the compatibility reference and contain behavior that must be migrated before removal. Removing them now would risk losing playback, catalog, and addon functionality. Workflow cleanup reduces repository/CI clutter; it does not by itself reduce installed application size.

No APK was built as part of this cleanup.
