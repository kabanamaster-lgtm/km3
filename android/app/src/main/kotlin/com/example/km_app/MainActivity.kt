package com.example.km_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "km.newpipe/extractor"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "searchYouTube" -> {
                    val query = call.argument<String>("query")?.trim().orEmpty()
                    if (query.isEmpty()) {
                        result.success(emptyList<Map<String, String>>())
                    } else {
                        NewPipeExtractorBridge.searchYouTube(query, result)
                    }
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
                else -> result.notImplemented()
            }
        }
    }
}
