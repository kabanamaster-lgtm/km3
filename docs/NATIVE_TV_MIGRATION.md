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

## Preinstalled extensions, torrent sources and addon management

The extension experience must be part of the native KM app, not an empty directory that requires users to discover and install every integration manually.

- Ship the supported KM plugin integrations and Stremio addon definitions/catalog entries with the app, ready to configure. Each entry must have an individual enable/disable control in Settings.
- Keep two clearly separated groups: **KM/Nuvio-style plugin integrations** (native provider adapters and services) and **Stremio addons** (manifest-based catalog/stream providers). Do not present them as one interchangeable protocol.
- Every extension entry must expose its name, purpose, provider/type, enabled state, configuration status and a useful error/health state. Settings must allow enabling/disabling without uninstalling the app or losing unrelated preferences.
- Extensions must be disabled by default where required by the product rules. In particular, Torrentio remains disabled until the user enables it; MediaFusion must not be included. OpenSubtitles remains a built-in subtitle provider and must not be removable or replaceable by third-party subtitle sources.
- The bundled optional Stremio list currently includes Torrentio (torrent discovery; disabled by default) and WatchHub (official Stremio directory entry for external streaming-service discovery; disabled by default). WatchHub `externalUrl` results open outside the KM player and must never be mislabeled as direct Media3 streams. Do not claim a provider is integrated merely because it appears in the official directory; validate its manifest and response shape first.
- OpenSubtitles must appear in the same Settings > Addons/Extensions area as a **preinstalled, built-in and locked** entry, enabled by default for subtitle lookup. It is not a user-removable third-party addon. Use the Stremio OpenSubtitles v3 subtitle resource endpoint (`https://opensubtitles-v3.strem.io`) as the compatible service endpoint, but implement KM's client independently.
- Subtitle lookup must follow the proven Nuvio request strategy: send the canonical content type, IMDb/content ID, and for series the exact episode ID (`imdbId:season:episode`). Include the actual media filename whenever available. If stream metadata omits it, derive a conservative filename from the selected playback URL (decode the final path segment, strip query/fragment, and reject opaque or unsafe values). Compute the OpenSubtitles file hash and file size lazily from the selected stream only when the server supports byte-range requests and exposes a valid content length; use the standard first/last 64 KiB hash algorithm. If hashing is impossible (common with some torrent/debrid/proxy streams), do not abort the search: still query by episode/movie ID and filename.
- Do not use the torrent info-hash as an OpenSubtitles file hash. Keep these identifiers separate. Reuse a valid computed subtitle hash in the stream cache so episode/source revisits do not repeat range probes unnecessarily.
- For subtitle requests, use bounded parallelism and per-request timeouts, emit results progressively as the built-in OpenSubtitles provider responds, deduplicate by stable subtitle identity/URL, and cancel stale searches when the user changes movie, episode or source. Preserve request headers where the subtitle download requires them.
- Parse subtitle language from provider fields including `lang`, `language`, `languageCode`, `locale` and `label`, and normalize ISO-639 aliases. Language ranking is PT-PT first; if no PT-PT result exists, PT-BR is an accepted automatic fallback. English is the final fallback only when neither PT-PT nor PT-BR is available. If multiple matches exist, preserve manual selection. Never label PT-BR as PT-PT or English as Portuguese. Never silently label an English file as Portuguese. Keep manual selection available and expose a clear loading/no-results/error state.
- The player must correctly load common subtitle formats (SRT/WebVTT/ASS where supported), handle redirects and provider headers, and retain the subtitle track when the player switches source only if the new source is compatible. Subtitle discovery and subtitle rendering are separate test gates: a returned URL is not success until the file downloads and displays in Media3.
- Preinstalled does not mean silently active: do not contact providers or resolve streams for a disabled extension. Enabling one must be an explicit user action, with configuration/consent shown where needed.
- Implement a common provider interface for catalog discovery, stream candidates, health checks, timeouts, cancellation and source ranking. Keep protocol-specific adapters for Stremio manifests and any compatible Nuvio-style plugin API; do not assume a Nuvio plugin can be loaded directly as a Stremio addon.
- For torrent playback, evaluate available enabled providers in parallel with strict concurrency/time limits, rank usable candidates using measured response/availability/quality metadata, and start the best valid source without waiting for every slow provider. Preserve a manual source picker and a clear retry/fallback path. Never claim a source is playable until its stream has been resolved and validated.
- Stremio manifest validation must check both top-level addon `types` and per-resource `types` before issuing `/stream/{type}/{id}.json`. Parse direct `url`, torrent `infoHash`/magnet, and `externalUrl` as distinct candidate types. Rank playable results using direct-playability, reported seeders and quality; deduplicate by stable URL/hash. External service links open in the external handler, not in Media3.
- Inspect Nuvio's public architecture and behavior as a reference for responsiveness, provider orchestration, caching, player hand-off and remote navigation. Reimplement the useful behavior independently for KM; do not copy incompatible or GPL-licensed code/dependencies without an explicit licensing decision.
- Add contract tests for malformed manifests, disabled providers, provider timeouts, duplicate results, invalid stream URLs, empty results and fallback behavior. Verify that turning one extension off does not disable other providers.

## Feature migration order

1. Complete music catalog, official playlist discovery, real stream resolution and Media3 playback.
2. Migrate TV and Radio end-to-end, including channel/radio data, remote controls and playback continuity.
3. Migrate Movies and Series end-to-end: TMDB catalog/details, seasons/episodes, trailers, source selection, Media3 playback and built-in OpenSubtitles.
4. Implement the preinstalled extension manager and provider orchestration described above, then connect it to Movies/Series source resolution.
5. Migrate remaining settings and utilities, remove legacy code only after parity and tests, then run TV-remote and landscape-tablet touch validation.


## OpenSubtitles discovery and matching

NuvioTV's public implementation provides a useful behavioral reference: it installs `https://opensubtitles-v3.strem.io` by default, discovers subtitle-capable addon resources from manifests, and requests subtitles using content type/ID plus optional episode ID, OpenSubtitles hash, file size and filename. It computes the file hash lazily from the active stream using HTTP range reads, then searches subtitle providers concurrently with a bounded timeout and emits results as they arrive. For KM, preserve the reliable matching and progressive-loading behavior, but constrain subtitle lookup to the built-in OpenSubtitles provider to respect the KM requirement that no other subtitle services are used.

NuvioTV is GPL-3.0. KM will not copy its source files or link its GPL implementation into the app under the current licensing direction. Reimplement the documented Stremio subtitle protocol and the matching/hash behavior independently; the service endpoint and wire protocol are used for interoperability, not copied implementation code.

Acceptance tests must cover: a movie with IMDb ID; a series episode with season/episode-specific ID; filename-only fallback when hashing is unavailable; valid hash/size from byte-range-capable streams; servers rejecting HEAD/range; hash never confused with torrent info-hash; PT-PT preferred; PT-BR automatically accepted when PT-PT is absent; English shown only when neither Portuguese variant is available; duplicate subtitle URLs; delayed/empty/failed provider responses; cancellation on episode/source change; download with required headers; and actual rendering in the player.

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

### Recent native UX and reliability refinements (9 December 2026)

- The native navigation has one home destination: **Música**. The duplicate **Início** entry was removed; initial focus and Back-to-root now return to Música.
- TV/Rádio restores D-pad focus to the active mode control when entering the screen and to the **Voltar** control in clean fullscreen mode. The fullscreen return control has the same visible focus treatment as the other TV actions.
- Radio discovery uses the six-station KM whitelist as the source of truth instead of depending on inconsistent M3U group metadata. It still orders Comercial, Mega Hits, M80, Antena 1, Smooth FM and Observador, with Mega Hits first.
- OpenSubtitles lookups are invalidated when the selected title, season or episode changes, preventing late responses for an old episode from replacing current results. The preferred available subtitle is selected in this order: PT-PT, PT-BR, then English; other languages remain manually selectable and are not auto-selected.
- These are source-level changes. TV stream availability, subtitle downloads/rendering and D-pad behavior still require device testing; CI Kotlin compilation alone does not establish runtime correctness.
