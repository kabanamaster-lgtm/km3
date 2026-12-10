plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "tv.km.nativeapp"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.example.km_app"
        minSdk = 23
        targetSdk = 28
        versionCode = 1
        versionName = "1.0-native-dev"
    }

    buildFeatures {
        compose = true
    }

    sourceSets {
        getByName("main") {
            // Reuse KM's existing Apache-2.0 torrent-stream bridge in the native app.
            java.srcDir("../../tools/torrentstream/src/main/java")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation("androidx.activity:activity-compose:1.10.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("io.coil-kt:coil-compose:2.7.0")
    implementation("androidx.media3:media3-exoplayer:1.5.1")
    implementation("androidx.media3:media3-datasource:1.5.1")
    implementation("androidx.media3:media3-database:1.5.1")
    // IPTV and addon sources commonly use adaptive streaming formats.
    implementation("androidx.media3:media3-exoplayer-hls:1.5.1")
    implementation("androidx.media3:media3-exoplayer-dash:1.5.1")
    implementation("androidx.media3:media3-ui:1.5.1")
    implementation("androidx.media3:media3-session:1.5.1")

    // Libtorrent4j engine and native binaries for Android TV boxes, phones and tablets.
    implementation("org.libtorrent4j:libtorrent4j:2.0.6-26")
    implementation("org.libtorrent4j:libtorrent4j-android-arm:2.0.6-26")
    implementation("org.libtorrent4j:libtorrent4j-android-arm64:2.0.6-26")
    implementation("org.libtorrent4j:libtorrent4j-android-x86:2.0.6-26")
    implementation("org.libtorrent4j:libtorrent4j-android-x86_64:2.0.6-26")

    debugImplementation("androidx.compose.ui:ui-tooling")
    testImplementation("junit:junit:4.13.2")
}
