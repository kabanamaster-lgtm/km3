# KM Native TV (migration workspace)

Independent Android application module for the Kotlin + Jetpack Compose TV migration.

- This workspace is intentionally separate from the current Flutter app.
- It is a UI foundation only; existing catalog, playback, favorites and addon services are not yet connected.
- Do not package an APK during migration. Compile-only CI checks are used until the user authorizes the final build.
