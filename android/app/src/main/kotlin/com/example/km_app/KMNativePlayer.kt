package com.example.km_app
import android.app.ActivityManager
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.view.View
import android.widget.FrameLayout
import com.google.android.exoplayer2.C
import com.google.android.exoplayer2.ExoPlayer
import com.google.android.exoplayer2.DefaultLoadControl
import com.google.android.exoplayer2.DefaultRenderersFactory
import com.google.android.exoplayer2.MediaItem
import com.google.android.exoplayer2.Player
import com.google.android.exoplayer2.trackselection.TrackSelectionOverride
import com.google.android.exoplayer2.PlaybackException
import com.google.android.exoplayer2.analytics.AnalyticsListener
import com.google.android.exoplayer2.video.VideoSize
import com.google.android.exoplayer2.source.MediaSource
import com.google.android.exoplayer2.source.MergingMediaSource
import com.google.android.exoplayer2.source.DefaultMediaSourceFactory
import com.google.android.exoplayer2.upstream.DefaultDataSource
import com.google.android.exoplayer2.upstream.DefaultHttpDataSource
import com.google.android.exoplayer2.upstream.DataSource
import com.google.android.exoplayer2.upstream.DataSpec
import com.google.android.exoplayer2.upstream.TransferListener
import com.google.android.exoplayer2.ui.AspectRatioFrameLayout
import com.github.se_bastiaan.torrentstream.Torrent
import java.io.IOException
import java.io.InputStream
import com.google.android.exoplayer2.ui.CaptionStyleCompat
import com.google.android.exoplayer2.ui.PlayerView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** KM audio-first playback core. Audio is independent; video is attached only on request. */
internal object KMNativePlayer {
    @Volatile private var exoPlayer: ExoPlayer? = null
    private val views = linkedSetOf<PlayerView>()
    @Volatile private var playbackRequested = false
    private var lastError: String? = null
    @Volatile private var pendingSeekPositionMs: Long? = null
    @Volatile private var renderedFirstVideoFrame = false
    @Volatile private var renderedVideoWidth = 0
    @Volatile private var renderedVideoHeight = 0
    @Volatile private var subtitleTextSize = 0.052f

    private fun applySubtitleStyle(view: PlayerView) {
        view.subtitleView?.apply {
            setStyle(CaptionStyleCompat(
                Color.WHITE,
                Color.TRANSPARENT,
                Color.TRANSPARENT,
                CaptionStyleCompat.EDGE_TYPE_OUTLINE,
                Color.BLACK,
                Typeface.create("Arial", Typeface.NORMAL)
            ))
            // Reduce the default bottom inset so captions sit slightly lower,
            // while retaining a small safe margin from the screen edge.
            setBottomPaddingFraction(0.035f)
            setFractionalTextSize(subtitleTextSize)
        }
    }

    @Synchronized fun setSubtitleSize(size: Float) {
        subtitleTextSize = size.coerceIn(0.035f, 0.085f)
        views.forEach { applySubtitleStyle(it) }
    }

    @Synchronized private fun getOrCreate(ctx: Context): ExoPlayer {
        exoPlayer?.let { return it }
        val http = DefaultHttpDataSource.Factory()
            .setUserAgent("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            .setConnectTimeoutMs(15000).setReadTimeoutMs(60000).setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(mapOf("Referer" to "https://www.youtube.com/", "Origin" to "https://www.youtube.com"))
        // Keep buffering bounded and adapt it to the device memory class.
        // ExoPlayer buffers in RAM; it must not try to preload the whole film.
        val memoryClassMb = (ctx.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager)
            ?.memoryClass ?: 192
        val highMemoryDevice = memoryClassMb >= 256
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                // Start promptly, then keep a bounded forward buffer to absorb
                // short network dips without retaining excessive video in RAM.
                if (highMemoryDevice) 18_000 else 12_000,
                if (highMemoryDevice) 65_000 else 45_000,
                if (highMemoryDevice) 1_800 else 2_000,
                if (highMemoryDevice) 4_000 else 4_500
            )
            .setTargetBufferBytes(if (highMemoryDevice) 40 * 1024 * 1024 else 20 * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()
        val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext, http))
        // Fall back to another compatible decoder when the preferred hardware
        // decoder cannot handle a particular stream on this device.
        val renderersFactory = DefaultRenderersFactory(ctx.applicationContext)
            .setEnableDecoderFallback(true)
        val p = ExoPlayer.Builder(ctx.applicationContext)
            .setRenderersFactory(renderersFactory)
            .setLoadControl(loadControl)
            .setMediaSourceFactory(factory)
            .build()
        p.repeatMode = Player.REPEAT_MODE_OFF
        p.addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                lastError = error.message ?: error.errorCodeName
            }
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) {
                    lastError = null
                    // A seek can arrive before the media timeline is known.
                    val pending = pendingSeekPositionMs
                    if (pending != null) {
                        val duration = p.duration.takeIf {
                            it != C.TIME_UNSET && it > 0
                        } ?: 0L
                        if (duration > 0L) {
                            p.seekTo(pending.coerceAtMost(duration))
                            pendingSeekPositionMs = null
                        }
                    }
                }
            }
            override fun onTimelineChanged(
                timeline: com.google.android.exoplayer2.Timeline,
                reason: Int
            ) {
                val pending = pendingSeekPositionMs ?: return
                val duration = p.duration.takeIf {
                    it != C.TIME_UNSET && it > 0
                } ?: 0L
                if (duration > 0L) {
                    p.seekTo(pending.coerceAtMost(duration))
                    pendingSeekPositionMs = null
                }
            }
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                renderedVideoWidth = videoSize.width
                renderedVideoHeight = videoSize.height
            }
        })
        p.addAnalyticsListener(object : AnalyticsListener {
            override fun onRenderedFirstFrame(
                eventTime: AnalyticsListener.EventTime,
                output: Any,
                renderTimeMs: Long
            ) {
                renderedFirstVideoFrame = true
            }
        })
        exoPlayer = p
        views.forEach { it.player = p }
        return p
    }

    @Synchronized fun attach(v: PlayerView) {
        views.add(v)
        applySubtitleStyle(v)
        exoPlayer?.let { v.player = it }
    }

    @Synchronized fun detach(v: PlayerView) {
        views.remove(v)
        v.player = null
    }

    private fun applyPreferredAudioLanguage(player: ExoPlayer, args: Map<*, *>?) {
        val language = args?.get("preferredAudioLanguage")?.toString()?.trim().orEmpty()
        if (language.isNotEmpty()) {
            player.trackSelectionParameters = player.trackSelectionParameters
                .buildUpon()
                .setPreferredAudioLanguage(language)
                .build()
        }
    }

    private fun mediaFactory(
        ctx: Context,
        requestHeaders: Map<String, String> = emptyMap(),
        useYoutubeHeaders: Boolean = true
    ): DefaultMediaSourceFactory {
        val headers = mutableMapOf<String, String>()
        if (useYoutubeHeaders) {
            headers["Referer"] = "https://www.youtube.com/"
            headers["Origin"] = "https://www.youtube.com"
        }
        headers.putAll(requestHeaders)
        val http = DefaultHttpDataSource.Factory()
            .setUserAgent("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            .setConnectTimeoutMs(15000).setReadTimeoutMs(60000).setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(headers)
        return DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext, http))
    }

    @Synchronized fun playAudio(ctx: Context, args: Map<*, *>?): Boolean {
        KMTorrentBridge.stop()
        require(args != null) { "Faltam dados do áudio." }
        val audioUrl = args["audioUrl"]?.toString().orEmpty()
        require(audioUrl.startsWith("http")) { "URL de áudio inválido." }
        val p = getOrCreate(ctx)
        applyPreferredAudioLanguage(p, args)
        val requestHeaders = (args["headers"] as? Map<*, *>)?.entries
            ?.mapNotNull { entry ->
                val key = entry.key?.toString()?.trim().orEmpty()
                val value = entry.value?.toString()?.trim().orEmpty()
                if (key.isEmpty() || value.isEmpty()) null else key to value
            }?.toMap() ?: emptyMap()
        val useYoutubeHeaders = args["useYoutubeHeaders"] as? Boolean ?: true
        val factory = mediaFactory(ctx, requestHeaders, useYoutubeHeaders)
        val builder = MediaItem.Builder().setUri(audioUrl)
        args["audioMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { builder.setMimeType(it) }
        val audioSource = factory.createMediaSource(builder.build())
        lastError = null
        renderedFirstVideoFrame = false
        renderedVideoWidth = 0
        renderedVideoHeight = 0
        p.setMediaSource(audioSource)
        p.prepare()
        val start = (args["startPositionMs"] as? Number)?.toLong() ?: 0L
        pendingSeekPositionMs = start.takeIf { it > 0L }
        if (start > 0) p.seekTo(start)
        val shouldPlay = args["playWhenReady"] as? Boolean ?: true
        playbackRequested = shouldPlay
        p.playWhenReady = shouldPlay
        if (shouldPlay) p.play() else p.pause()
        return true
    }

    @Synchronized fun play(ctx: Context, args: Map<*, *>?): Boolean {
        KMTorrentBridge.stop()
        require(args != null) { "Faltam dados dos streams." }
        val videoUrl = args["videoUrl"]?.toString().orEmpty()
        val audioUrl = args["audioUrl"]?.toString().orEmpty()
        require(videoUrl.startsWith("http")) { "URL de vídeo inválido." }
        val p = getOrCreate(ctx)
        applyPreferredAudioLanguage(p, args)
        val requestHeaders = (args["headers"] as? Map<*, *>)?.entries
            ?.mapNotNull { entry ->
                val key = entry.key?.toString()?.trim().orEmpty()
                val value = entry.value?.toString()?.trim().orEmpty()
                if (key.isEmpty() || value.isEmpty()) null else key to value
            }?.toMap() ?: emptyMap()
        val useYoutubeHeaders = args["useYoutubeHeaders"] as? Boolean ?: true
        val factory = mediaFactory(ctx, requestHeaders, useYoutubeHeaders)
        val videoBuilder = MediaItem.Builder().setUri(videoUrl)

        val subtitleUrl = args["subtitleUrl"]?.toString().orEmpty()
        if (subtitleUrl.startsWith("http")) {
            val subtitleMime = args?.get("subtitleMimeType")?.toString()
                ?.takeIf { it.isNotBlank() } ?: "application/x-subrip"
            val subtitle = MediaItem.SubtitleConfiguration.Builder(Uri.parse(subtitleUrl))
                .setMimeType(subtitleMime)
                .setLanguage(args?.get("subtitleLanguage")?.toString() ?: "por")
                .setLabel(args?.get("subtitleLabel")?.toString() ?: "Português")
                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                .build()
            videoBuilder.setSubtitleConfigurations(listOf(subtitle))
        }
        args["videoMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { videoBuilder.setMimeType(it) }
        val videoSource: MediaSource = factory.createMediaSource(videoBuilder.build())
        val source = if (audioUrl.startsWith("http")) {
            val audioBuilder = MediaItem.Builder().setUri(audioUrl)
            args["audioMimeType"]?.toString()?.takeIf { it.isNotBlank() }?.let { audioBuilder.setMimeType(it) }
            MergingMediaSource(true, videoSource, factory.createMediaSource(audioBuilder.build()))
        } else videoSource
        lastError = null
        renderedFirstVideoFrame = false
        renderedVideoWidth = 0
        renderedVideoHeight = 0
        p.setMediaSource(source)
        p.prepare()
        val start = (args["startPositionMs"] as? Number)?.toLong() ?: 0L
        pendingSeekPositionMs = start.takeIf { it > 0L }
        if (start > 0) p.seekTo(start)
        val shouldPlay = args["playWhenReady"] as? Boolean ?: true
        playbackRequested = shouldPlay
        p.playWhenReady = shouldPlay
        if (shouldPlay) p.play() else p.pause()
        views.forEach { it.player = p }
        return true
    }

    @Synchronized fun clearForTorrent() {
        playbackRequested = true
        pendingSeekPositionMs = null
        exoPlayer?.stop()
        exoPlayer?.clearMediaItems()
        lastError = null
        renderedFirstVideoFrame = false
        renderedVideoWidth = 0
        renderedVideoHeight = 0
    }

    @Synchronized fun reportError(message: String) {
        lastError = message
        playbackRequested = false
    }

    @Synchronized fun playTorrent(ctx: Context, torrent: Torrent, args: Map<*, *>?): Boolean {
        val p = getOrCreate(ctx)
        applyPreferredAudioLanguage(p, args)
        val file = torrent.videoFile
        val uri = Uri.parse("km-torrent://stream/${Uri.encode(file.name)}")
        val itemBuilder = MediaItem.Builder().setUri(uri)
        val mimeType = when (file.extension.lowercase()) {
            "mp4", "m4v" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "avi" -> "video/x-msvideo"
            "mov" -> "video/quicktime"
            "ts" -> "video/mp2t"
            else -> null
        }
        if (!mimeType.isNullOrBlank()) itemBuilder.setMimeType(mimeType)
        val subtitleUrl = args?.get("subtitleUrl")?.toString().orEmpty()
        if (subtitleUrl.startsWith("http")) {
            val subtitleMime = args?.get("subtitleMimeType")?.toString()
                ?.takeIf { it.isNotBlank() } ?: "application/x-subrip"
            itemBuilder.setSubtitleConfigurations(listOf(
                MediaItem.SubtitleConfiguration.Builder(Uri.parse(subtitleUrl))
                    .setMimeType(subtitleMime)
                    .setLanguage(args?.get("subtitleLanguage")?.toString() ?: "por")
                    .setLabel(args?.get("subtitleLabel")?.toString() ?: "Português")
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()
            ))
        }
        val torrentFileSize = (args?.get("torrentFileSize") as? Number)?.toLong()
            ?: file.length()
        val source = DefaultMediaSourceFactory(
            TorrentInputDataSource.Factory(torrent, torrentFileSize)
        ).createMediaSource(itemBuilder.build())
        lastError = null
        renderedFirstVideoFrame = false
        renderedVideoWidth = 0
        renderedVideoHeight = 0
        p.setMediaSource(source)
        p.prepare()
        val start = (args?.get("startPositionMs") as? Number)?.toLong() ?: 0L
        pendingSeekPositionMs = start.takeIf { it > 0L }
        if (start > 0) p.seekTo(start)
        playbackRequested = args?.get("playWhenReady") as? Boolean ?: true
        p.playWhenReady = playbackRequested
        if (playbackRequested) p.play() else p.pause()
        views.forEach { it.player = p }
        return true
    }

    @Synchronized fun state(): Map<String, Any?> {
        val p = exoPlayer ?: return mapOf(
            "ready" to false, "playing" to false, "playWhenReady" to playbackRequested,
            "playbackState" to Player.STATE_IDLE, "buffering" to false,
            "positionMs" to 0L, "durationMs" to 0L, "ended" to false,
            "error" to (lastError ?: ""),
            "renderedFirstFrame" to renderedFirstVideoFrame,
            "videoWidth" to renderedVideoWidth,
            "videoHeight" to renderedVideoHeight
        )
        val duration = p.duration.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        return mapOf(
            "ready" to (p.playbackState == Player.STATE_READY),
            "playing" to p.isPlaying,
            // Dart needs this flag to distinguish an intentional pause from a
            // stream that has silently stalled while playback is still wanted.
            "playWhenReady" to playbackRequested,
            "playbackState" to p.playbackState,
            "buffering" to (p.playbackState == Player.STATE_BUFFERING),
            "positionMs" to p.currentPosition,
            "durationMs" to duration,
            "ended" to (p.playbackState == Player.STATE_ENDED),
            "error" to (lastError ?: ""),
            "renderedFirstFrame" to renderedFirstVideoFrame,
            "videoWidth" to renderedVideoWidth,
            "videoHeight" to renderedVideoHeight
        )
    }

    /** Playback state accessors used by the foreground media notification service. */
    @Synchronized fun isPlaying(): Boolean = exoPlayer?.isPlaying == true
    @Synchronized fun positionMs(): Long = exoPlayer?.currentPosition?.coerceAtLeast(0L) ?: 0L

    @Synchronized fun pause() {
        playbackRequested = false
        exoPlayer?.pause()
    }
    @Synchronized fun resume() {
        playbackRequested = true
        exoPlayer?.let { player ->
            // Re-prepare a failed/ended/idle item before asking ExoPlayer to play.
            val hadError = lastError != null
            lastError = null
            if (player.mediaItemCount > 0 &&
                (hadError || player.playbackState == Player.STATE_IDLE ||
                 player.playbackState == Player.STATE_ENDED)) {
                if (player.playbackState == Player.STATE_ENDED) {
                    player.seekToDefaultPosition()
                } else {
                    player.seekTo(player.currentPosition.coerceAtLeast(0L))
                }
                player.prepare()
            }
            player.playWhenReady = true
            player.play()
        }
    }
    @Synchronized fun setVolume(volume: Float) {
        exoPlayer?.volume = volume.coerceIn(0f, 1f)
    }

    @Synchronized fun setPlaybackSpeed(speed: Float) {
        exoPlayer?.setPlaybackSpeed(speed.coerceIn(0.5f, 2.0f))
    }

    @Synchronized fun audioTracks(): List<Map<String, Any>> {
        val player = exoPlayer ?: return emptyList()
        val result = mutableListOf<Map<String, Any>>()
        player.currentTracks.groups.forEachIndexed { groupIndex, group ->
            if (group.type != C.TRACK_TYPE_AUDIO) return@forEachIndexed
            for (trackIndex in 0 until group.length) {
                val format = group.getTrackFormat(trackIndex)
                val language = format.language?.takeIf { it.isNotBlank() && it != "und" } ?: "Idioma desconhecido"
                val label = format.label?.takeIf { it.isNotBlank() }
                    ?: format.codecs?.takeIf { it.isNotBlank() }
                    ?: language
                result.add(mapOf(
                    "groupIndex" to groupIndex,
                    "trackIndex" to trackIndex,
                    "language" to language,
                    "label" to label,
                    "selected" to group.isTrackSelected(trackIndex),
                    "channels" to (format.channelCount.takeIf { it > 0 } ?: 0),
                ))
            }
        }
        return result
    }

    @Synchronized fun selectAudioTrack(groupIndex: Int, trackIndex: Int): Boolean {
        val player = exoPlayer ?: return false
        val group = player.currentTracks.groups.getOrNull(groupIndex) ?: return false
        if (group.type != C.TRACK_TYPE_AUDIO || trackIndex !in 0 until group.length) return false
        player.trackSelectionParameters = player.trackSelectionParameters
            .buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .addOverride(TrackSelectionOverride(group.mediaTrackGroup, listOf(trackIndex)))
            .build()
        return true
    }

    @Synchronized fun setVideoResizeMode(mode: String) {
        val resizeMode = when (mode) {
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            "zoom" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "stretch" -> AspectRatioFrameLayout.RESIZE_MODE_FIT
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
        views.forEach { it.resizeMode = resizeMode }
    }
    @Synchronized fun seek(ms: Long) {
        val player = exoPlayer ?: return
        val target = ms.coerceAtLeast(0L)
        val duration = player.duration.takeIf {
            it != C.TIME_UNSET && it > 0L
        } ?: 0L
        if (duration > 0L) {
            pendingSeekPositionMs = null
            player.seekTo(target.coerceAtMost(duration))
        } else {
            // Do not seek against an unknown/zero-duration timeline: ExoPlayer
            // may clamp that request to zero. Apply it when the real timeline arrives.
            pendingSeekPositionMs = target
        }
    }
    @Synchronized fun stop() {
        KMTorrentBridge.stop()
        playbackRequested = false
        pendingSeekPositionMs = null
        exoPlayer?.stop()
        exoPlayer?.clearMediaItems()
        lastError = null
    }
}

internal class KMExoPlayerViewFactory(
    private val playerEvents: io.flutter.plugin.common.MethodChannel
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val resizeMode = (args as? Map<*, *>)?.get("resizeMode")?.toString()
        return KMExoPlayerPlatformView(context, playerEvents, resizeMode == "zoom")
    }
}

internal class KMExoPlayerPlatformView(
    context: Context,
    playerEvents: io.flutter.plugin.common.MethodChannel,
    private val zoomToFill: Boolean
) : PlatformView {
    private val playerView = PlayerView(context).apply {
        setBackgroundColor(Color.BLACK)
        useController = false
        // Mobile video fills the square music frame; Android TV preserves
        // the complete cinematic frame without cropping.
        resizeMode = if (zoomToFill) AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            else AspectRatioFrameLayout.RESIZE_MODE_FIT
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

private class TorrentInputDataSource(
    private val torrent: Torrent,
    private val totalLength: Long
) : DataSource {
    private var input: InputStream? = null
    private var currentUri: Uri? = null
    private var bytesRemaining = C.LENGTH_UNSET.toLong()

    override fun addTransferListener(transferListener: TransferListener) = Unit

    override fun open(dataSpec: DataSpec): Long {
        currentUri = dataSpec.uri
        val actualLength = totalLength.takeIf { it > 0L }
            ?: torrent.videoFile.length().takeIf { it > 0L }
            ?: C.LENGTH_UNSET.toLong()
        val lengthFromPosition = if (actualLength != C.LENGTH_UNSET.toLong()) {
            (actualLength - dataSpec.position).coerceAtLeast(0L)
        } else {
            C.LENGTH_UNSET.toLong()
        }
        bytesRemaining = when {
            dataSpec.length != C.LENGTH_UNSET.toLong() &&
                lengthFromPosition != C.LENGTH_UNSET.toLong() ->
                minOf(dataSpec.length, lengthFromPosition)
            dataSpec.length != C.LENGTH_UNSET.toLong() -> dataSpec.length
            else -> lengthFromPosition
        }

        val stream = torrent.videoStream
        if (lengthFromPosition == C.LENGTH_UNSET.toLong() ||
            lengthFromPosition > 0L) {
            torrent.setInterestedBytes(dataSpec.position)
        }
        var remaining = dataSpec.position
        while (remaining > 0L) {
            val skipped = stream.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
            } else {
                val one = stream.read()
                if (one < 0) break
                remaining--
            }
        }
        input = stream
        return bytesRemaining
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        if (bytesRemaining == 0L) return C.RESULT_END_OF_INPUT
        val stream = input ?: throw IOException("Torrent stream is not open.")
        val requested = if (bytesRemaining > 0L) {
            minOf(length.toLong(), bytesRemaining).toInt()
        } else {
            length
        }
        val count = stream.read(buffer, offset, requested)
        if (count < 0) return C.RESULT_END_OF_INPUT
        if (bytesRemaining != C.LENGTH_UNSET.toLong()) bytesRemaining -= count
        return count
    }

    override fun getUri(): Uri? = currentUri

    override fun getResponseHeaders(): Map<String, List<String>> = emptyMap()

    override fun close() {
        try {
            input?.close()
        } finally {
            input = null
            currentUri = null
            bytesRemaining = C.LENGTH_UNSET.toLong()
        }
    }

    class Factory(
        private val torrent: Torrent,
        private val totalLength: Long
    ) : DataSource.Factory {
        override fun createDataSource(): DataSource =
            TorrentInputDataSource(torrent, totalLength)
    }
}

