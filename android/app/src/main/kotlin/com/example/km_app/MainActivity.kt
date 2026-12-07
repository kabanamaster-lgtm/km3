package com.example.km_app

import android.content.res.Configuration
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val playerEvents = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "km.player/events")
        flutterEngine.platformViewsController.registry.registerViewFactory("km.exoplayer/player", KMExoPlayerViewFactory(playerEvents))

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "km.newpipe/extractor"
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                "isTvDevice" -> {
                    val uiMode = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK
                    result.success(
                        packageManager.hasSystemFeature("android.software.leanback") ||
                            uiMode == Configuration.UI_MODE_TYPE_TELEVISION
                    )
                }
                "searchYouTube" -> {
                    val query = call.argument<String>("query")?.trim().orEmpty()
                    if (query.isEmpty()) {
                        result.success(emptyList<Map<String, String>>())
                    } else {
                        NewPipeExtractorBridge.searchYouTube(query, result)
                    }
                }
                "extractYouTubeAudio" -> {
                    val id = call.argument<String>("videoId")?.trim().orEmpty()
                    if (id.isEmpty()) result.error("INVALID_VIDEO_ID", "Missing YouTube video ID", null)
                    else {
                        InnerTubeXExtractorBridge.extractAudio(id, object : MethodChannel.Result {
                            override fun success(value: Any?) { result.success(value) }
                            override fun error(code: String, message: String?, details: Any?) {
                                NewPipeExtractorBridge.extractYouTubeAudio(id, result)
                            }
                            override fun notImplemented() {
                                NewPipeExtractorBridge.extractYouTubeAudio(id, result)
                            }
                        })
                    }
                }
                "extractYouTubeStreams" -> {
                    val id = call.argument<String>("videoId")?.trim().orEmpty()
                    val height = call.argument<Int>("maxHeight") ?: 4320
                    if (id.isEmpty()) result.error("INVALID_VIDEO_ID", "Missing YouTube video ID", null)
                    else NewPipeExtractorBridge.extractYouTubeStreams(id, height, result)
                }
                "extractYouTubeStream" -> {
                    val videoId = call.argument<String>("videoId")?.trim().orEmpty()
                    val maxHeight = call.argument<Int>("maxHeight") ?: 1080
                    val preferHls = call.argument<Boolean>("preferHls") ?: true
                    if (videoId.isEmpty()) {
                        result.error("INVALID_VIDEO_ID", "Missing YouTube video ID", null)
                    } else {
                        NewPipeExtractorBridge.extractYouTubeStream(
                            videoId, maxHeight, preferHls, result
                        )
                    }
                }
                "playAudioNative" -> result.success(KMNativePlayer.playAudio(this, call.arguments as? Map<*, *>))
                "playNative" -> result.success(KMNativePlayer.play(this, call.arguments as? Map<*, *>))
                "playTorrentNative" -> {
                    // Clear the previous ExoPlayer item before starting the
                    // torrent. Otherwise nativeState() can report the old
                    // source as READY and Flutter may mistake it for the new
                    // torrent becoming playable.
                    KMNativePlayer.clearForTorrent()
                    KMTorrentBridge.start(this, call.arguments as? Map<*, *>)
                    result.success(true)
                }
                "nativeState" -> result.success(KMNativePlayer.state())
                "pauseNative" -> { KMNativePlayer.pause(); result.success(true) }
                "resumeNative" -> { KMNativePlayer.resume(); result.success(true) }
                "audioTracksNative" -> result.success(KMNativePlayer.audioTracks())
                "selectAudioTrackNative" -> {
                    val group = call.argument<Number>("groupIndex")?.toInt() ?: -1
                    val track = call.argument<Number>("trackIndex")?.toInt() ?: -1
                    result.success(KMNativePlayer.selectAudioTrack(group, track))
                }
                "setPlaybackSpeedNative" -> {
                    val speed = call.argument<Number>("speed")?.toFloat() ?: 1f
                    KMNativePlayer.setPlaybackSpeed(speed)
                    result.success(true)
                }
                "setVideoResizeModeNative" -> {
                    KMNativePlayer.setVideoResizeMode(call.argument<String>("mode") ?: "fit")
                    result.success(true)
                }
                "setVolumeNative" -> {
                    val volume = call.argument<Number>("volume")?.toFloat() ?: 1f
                    KMNativePlayer.setVolume(volume)
                    result.success(true)
                }
                "seekNative" -> { KMNativePlayer.seek(call.argument<Number>("positionMs")?.toLong() ?: 0L); result.success(true) }
                "stopNative" -> { KMNativePlayer.stop(); result.success(true) }
                "setSubtitleSize" -> {
                    val size = call.argument<Number>("size")?.toFloat() ?: 0.052f
                    KMNativePlayer.setSubtitleSize(size)
                    result.success(true)
                }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                // Invalid playback arguments or a transient ExoPlayer failure
                // must be returned to Flutter, never crash the Android process.
                result.error("KM_NATIVE_ERROR", error.message ?: "Native playback failed", null)
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
    }
}
