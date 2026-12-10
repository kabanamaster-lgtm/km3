# KM Native Android TV — Kotlin + Jetpack Compose

This module is the **target application** for the KM Android TV and landscape-tablet experience.

## Architecture decision

- The final KM application is being migrated to **100% native Kotlin + Jetpack Compose**.
- Flutter/Dart files remain in the repository as a legacy reference during migration; they are not the target UI or the final application entry point.
- `native-android/app` is the Android application module and `MainActivity.kt` launches `KMNativeApp()`.
- The Compose UI is organized into Music, Movies/Series, TV/Radio, Extensions and playback modules.
- Native playback uses AndroidX Media3. The torrent-stream bridge is included as a source dependency.
- Music catalog and stream resolution, TMDb catalog, Stremio addons, OpenSubtitles and TV/radio repositories are being integrated and must be validated end-to-end before feature parity is declared.

## Product design

- Android TV with remote control is the primary target; horizontal tablets are the touch-enabled secondary target.
- Music: clean Spotify-inspired browse experience with album, artist, playlist and track shelves.
- Movies and series: Nuvio-inspired catalog, categories, detail pages, seasons/episodes, addon sources and subtitle selection.
- TV and Radio: one top-level destination with separate internal TV and Radio modes.
- Shared visual language: clean black surfaces, restrained red accents, readable typography and a clear focus indicator for every remote-selectable control.

## Validation and release policy

- GitHub Actions validates Kotlin, Compose, Java and unit tests without packaging an APK while the migration is in progress.
- Do not treat the legacy Flutter build as the final app.
- Do not package a partial APK. A single complete test APK should be produced only after the native feature set and integration checks are ready and the user explicitly authorizes that build.
- The stable and main branches must remain untouched during this migration.
