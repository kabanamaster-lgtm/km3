package com.example.km_app

import android.content.Intent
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
            when (call.method) {
                "extractInnerTubeAudio" -> {
                    val id = call.argument<String>("videoId")?.trim().orEmpty()
                    if (id.isEmpty()) result.error("INVALID_VIDEO_ID", "Missing YouTube video ID", null)
                    else InnerTubeXExtractorBridge.extractAudio(id, result)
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
                    else NewPipeExtractorBridge.extractYouTubeAudio(id, result)
                }
                "extractYouTubeStreams" -> {
                    val id = call.argument<String>("videoId")?.trim().orEmpty()
                    val height = call.argument<Int>("maxHeight") ?: 1080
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
                "nativeState" -> result.success(KMNativePlayer.state())
                "pauseNative" -> {
                    KMNativePlayer.pause()
                    KMPlaybackService.refresh(this)
                    result.success(true)
                }
                "resumeNative" -> {
                    KMNativePlayer.resume()
                    KMPlaybackService.refresh(this)
                    result.success(true)
                }
                "seekNative" -> { KMNativePlayer.seek(call.argument<Number>("positionMs")?.toLong() ?: 0L); result.success(true) }
                "setVolumeNative" -> {
                    KMNativePlayer.setVolume(call.argument<Number>("volume")?.toFloat() ?: 1f)
                    result.success(true)
                }
                "stopNative" -> {
                    KMNativePlayer.stop()
                    stopService(Intent(this, KMPlaybackService::class.java))
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }
}
