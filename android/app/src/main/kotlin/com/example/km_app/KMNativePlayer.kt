package com.example.km_app
import android.content.Context
import android.net.Uri
import android.graphics.Color
import android.view.View
import android.widget.FrameLayout
import com.google.android.exoplayer2.C
import com.google.android.exoplayer2.audio.AudioAttributes
import com.google.android.exoplayer2.ExoPlayer
import com.google.android.exoplayer2.DefaultLoadControl
import com.google.android.exoplayer2.MediaItem
import com.google.android.exoplayer2.Player
import com.google.android.exoplayer2.PlaybackException
import com.google.android.exoplayer2.source.MediaSource
import com.google.android.exoplayer2.source.MergingMediaSource
import com.google.android.exoplayer2.source.DefaultMediaSourceFactory
import com.google.android.exoplayer2.upstream.DefaultDataSource
import com.google.android.exoplayer2.upstream.DefaultHttpDataSource
import com.google.android.exoplayer2.ui.AspectRatioFrameLayout
import com.google.android.exoplayer2.ui.PlayerView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** KM audio-first playback core. Audio is independent; video is attached only on request. */
internal object KMNativePlayer {
    @Volatile private var exoPlayer: ExoPlayer? = null
    private val views = linkedSetOf<PlayerView>()
    private var lastError: String? = null

    @Synchronized private fun getOrCreate(ctx: Context): ExoPlayer {
        exoPlayer?.let { return it }
        val http = DefaultHttpDataSource.Factory()
            .setUserAgent("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            .setConnectTimeoutMs(12000).setReadTimeoutMs(20000).setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(mapOf("Referer" to "https://www.youtube.com/", "Origin" to "https://www.youtube.com"))
        val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext, http))
        // Audio-first tuning: begin promptly, then keep a healthy reserve to
        // reduce repeated rebuffering on variable Wi-Fi connections.
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(20_000, 90_000, 1_200, 5_000)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()
        val p = ExoPlayer.Builder(ctx.applicationContext)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(factory)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .build()
        p.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                .build(),
            true
        )
        p.repeatMode = Player.REPEAT_MODE_OFF
        // KM intentionally plays without subtitles/captions in both audio
        // and video modes.
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        p.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                // Preserve ExoPlayer's error code so Flutter can abandon a
                // broken URL promptly and try the next resolver candidate.
                lastError = "${error.errorCodeName}: ${error.message ?: error.cause?.message ?: "Playback failed"}"
            }
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) lastError = null
            }
        })
        exoPlayer = p
        views.forEach { it.player = p }
        return p
    }

    @Synchronized fun attach(v: PlayerView) {
        views.add(v)
        exoPlayer?.let { v.player = it }
    }

    @Synchronized fun detach(v: PlayerView) {
        views.remove(v)
        v.player = null
    }

    private fun mediaFactory(
        ctx: Context,
        requestHeaders: Map<*, *>? = null,
        mediaUrl: String? = null
    ): DefaultMediaSourceFactory {
        val headers = linkedMapOf(
            "User-Agent" to "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36",
            "Accept" to "*/*"
        )
        // YouTube/googlevideo stream URLs require the same origin context
        // used by the previous working audio-first player. Keep resolver-
        // supplied headers authoritative, but restore safe YouTube defaults.
        val host = runCatching { Uri.parse(mediaUrl.orEmpty()).host?.lowercase().orEmpty() }.getOrDefault("")
        if (host.endsWith("youtube.com") || host.endsWith("googlevideo.com") ||
            host.endsWith("youtube-nocookie.com")) {
            headers["Referer"] = "https://www.youtube.com/"
            headers["Origin"] = "https://www.youtube.com"
        }
        requestHeaders?.forEach { (key, value) ->
            if (key != null && value != null) headers[key.toString()] = value.toString()
        }
        val http = DefaultHttpDataSource.Factory()
            .setConnectTimeoutMs(15000)
            .setReadTimeoutMs(30000)
            .setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(headers)
        return DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext, http))
    }

    @Synchronized fun playAudio(ctx: Context, args: Map<*, *>?): Boolean {
        require(args != null) { "Faltam dados do áudio." }
        val audioUrl = args["audioUrl"]?.toString().orEmpty()
        require(audioUrl.startsWith("http")) { "URL de áudio inválido." }
        val p = getOrCreate(ctx)
        val builder = MediaItem.Builder().setUri(audioUrl)
        args["audioMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { builder.setMimeType(it) }
        val headers = args["headers"] as? Map<*, *>
        val source = mediaFactory(ctx, headers, audioUrl).createMediaSource(builder.build())
        lastError = null
        p.setMediaSource(source)
        p.prepare()
        val start = (args["startPositionMs"] as? Number)?.toLong() ?: 0L
        if (start > 0) p.seekTo(start)
        val shouldPlay = args["playWhenReady"] as? Boolean ?: true
        p.playWhenReady = shouldPlay
        if (shouldPlay) {
            p.play()
            KMPlaybackService.start(ctx.applicationContext,
                args["title"]?.toString() ?: "KM Music",
                args["artist"]?.toString() ?: "")
        } else p.pause()
        return true
    }

    @Synchronized fun play(ctx: Context, args: Map<*, *>?): Boolean {
        require(args != null) { "Faltam dados dos streams." }
        val videoUrl = args["videoUrl"]?.toString().orEmpty()
        val audioUrl = args["audioUrl"]?.toString().orEmpty()
        require(videoUrl.startsWith("http")) { "URL de vídeo inválido." }
        val p = getOrCreate(ctx)
        val factory = mediaFactory(ctx, args["headers"] as? Map<*, *>, videoUrl)
        val videoBuilder = MediaItem.Builder().setUri(videoUrl)
        args["videoMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { videoBuilder.setMimeType(it) }
        val drmScheme = args["drmScheme"]?.toString()?.lowercase()
        val drmLicenseUrl = args["drmLicenseUrl"]?.toString().orEmpty()
        val drmUuid = when (drmScheme) {
            "widevine" -> C.WIDEVINE_UUID
            "clearkey", "clear_key" -> C.CLEARKEY_UUID
            else -> null
        }
        if (drmUuid != null && drmLicenseUrl.startsWith("https://")) {
            val drmHeaders = (args["drmHeaders"] as? Map<*, *>)?.entries
                ?.filter { it.key != null && it.value != null }
                ?.associate { it.key.toString() to it.value.toString() } ?: emptyMap()
            val drmConfig = MediaItem.DrmConfiguration.Builder(drmUuid)
                .setLicenseUri(drmLicenseUrl)
                .setLicenseRequestHeaders(drmHeaders)
                .build()
            videoBuilder.setDrmConfiguration(drmConfig)
        }
        val videoSource: MediaSource = factory.createMediaSource(videoBuilder.build())
        val source = if (audioUrl.startsWith("http")) {
            val audioBuilder = MediaItem.Builder().setUri(audioUrl)
            args["audioMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { audioBuilder.setMimeType(it) }
            MergingMediaSource(true, videoSource, factory.createMediaSource(audioBuilder.build()))
        } else videoSource
        lastError = null
        p.setMediaSource(source)
        p.prepare()
        val start = (args["startPositionMs"] as? Number)?.toLong() ?: 0L
        if (start > 0) p.seekTo(start)
        val shouldPlay = args["playWhenReady"] as? Boolean ?: true
        p.playWhenReady = shouldPlay
        if (shouldPlay) {
            p.play()
            if (args["startMediaService"] != false) {
                KMPlaybackService.start(ctx.applicationContext,
                    args["title"]?.toString() ?: "KM Music",
                    args["artist"]?.toString() ?: "")
            }
        } else p.pause()
        views.forEach { it.player = p }
        return true
    }

    @Synchronized fun isPlaying(): Boolean = exoPlayer?.isPlaying == true
    @Synchronized fun positionMs(): Long = exoPlayer?.currentPosition ?: 0L

    @Synchronized fun state(): Map<String, Any?> {
        val p = exoPlayer ?: return mapOf(
            "ready" to false, "playing" to false, "buffering" to false,
            "positionMs" to 0L, "durationMs" to 0L, "ended" to false,
            "error" to (lastError ?: "")
        )
        val duration = p.duration.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        return mapOf(
            "ready" to (p.playbackState == Player.STATE_READY),
            "playing" to p.isPlaying,
            "buffering" to (p.playbackState == Player.STATE_BUFFERING),
            "positionMs" to p.currentPosition,
            "durationMs" to duration,
            "ended" to (p.playbackState == Player.STATE_ENDED),
            "playWhenReady" to p.playWhenReady,
            "error" to (lastError ?: "")
        )
    }

    @Synchronized fun pause() { exoPlayer?.pause() }
    @Synchronized fun resume() { exoPlayer?.play() }
    @Synchronized fun setVolume(volume: Float) { exoPlayer?.volume = volume.coerceIn(0f, 1f) }
    @Synchronized fun seek(ms: Long) { exoPlayer?.seekTo(ms.coerceAtLeast(0L)) }
    @Synchronized fun stop() { exoPlayer?.stop(); exoPlayer?.clearMediaItems(); lastError = null }
}

internal class KMExoPlayerViewFactory(
    private val playerEvents: io.flutter.plugin.common.MethodChannel
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        KMExoPlayerPlatformView(context, playerEvents)
}

internal class KMExoPlayerPlatformView(
    context: Context,
    playerEvents: io.flutter.plugin.common.MethodChannel
) : PlatformView {
    private val playerView = PlayerView(context).apply {
        setBackgroundColor(Color.BLACK)
        useController = false
        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
        setShutterBackgroundColor(Color.BLACK)
    }
    private val root = FrameLayout(context).apply {
        setBackgroundColor(Color.BLACK)
        addView(playerView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))
    }
    init {
        playerView.isClickable = true
        playerView.isFocusable = false
        playerView.isFocusableInTouchMode = false
        playerView.setOnClickListener {
            playerEvents.invokeMethod("interaction", "tap")
        }
        KMNativePlayer.attach(playerView)
    }
    override fun getView(): View = root
    override fun dispose() { KMNativePlayer.detach(playerView) }
}
