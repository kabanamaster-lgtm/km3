package com.example.km_app
import android.content.Context
import android.graphics.Color
import android.view.View
import android.widget.FrameLayout
import com.google.android.exoplayer2.C
import com.google.android.exoplayer2.ExoPlayer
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

/** Minimal KM playback core using the same ExoPlayer 2.19.1 generation as NewPipe. */
internal object KMNativePlayer {
    @Volatile private var exoPlayer: ExoPlayer? = null
    private val views = linkedSetOf<PlayerView>()
    private var lastError: String? = null
    @Synchronized private fun getOrCreate(ctx: Context): ExoPlayer {
        exoPlayer?.let { return it }
        val http = DefaultHttpDataSource.Factory().setUserAgent("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            .setConnectTimeoutMs(12000).setReadTimeoutMs(20000).setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(mapOf("Referer" to "https://www.youtube.com/","Origin" to "https://www.youtube.com"))
        val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext,http))
        val p = ExoPlayer.Builder(ctx.applicationContext).setMediaSourceFactory(factory).build()
        p.repeatMode = Player.REPEAT_MODE_OFF
        p.addListener(object: Player.Listener {
            override fun onPlayerError(error: PlaybackException) { lastError = error.message ?: error.errorCodeName }
            override fun onPlaybackStateChanged(state: Int) { if(state==Player.STATE_READY) lastError=null }
        })
        exoPlayer=p; views.forEach { it.player=p }; return p
    }
    @Synchronized fun attach(v: PlayerView) { views.add(v); exoPlayer?.let { v.player=it } }
    @Synchronized fun detach(v: PlayerView) { views.remove(v); v.player=null }
    @Synchronized fun play(ctx: Context, args: Map<*, *>?): Boolean {
        require(args!=null) { "Faltam dados dos streams." }
        val vu=args["videoUrl"]?.toString().orEmpty(); val au=args["audioUrl"]?.toString().orEmpty()
        require(vu.startsWith("http")) { "URL de vídeo inválido." }
        val p=getOrCreate(ctx)
        val http=DefaultHttpDataSource.Factory().setUserAgent("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36")
            .setConnectTimeoutMs(12000).setReadTimeoutMs(20000).setAllowCrossProtocolRedirects(true)
            .setDefaultRequestProperties(mapOf("Referer" to "https://www.youtube.com/","Origin" to "https://www.youtube.com"))
        val f=DefaultMediaSourceFactory(DefaultDataSource.Factory(ctx.applicationContext,http))
        val vb=MediaItem.Builder().setUri(vu)
        args["videoMimeType"]?.toString()?.takeIf{it.isNotBlank()}?.let{vb.setMimeType(it)}
        val vs: MediaSource=f.createMediaSource(vb.build())
        val source=if(au.startsWith("http")) {
            val ab=MediaItem.Builder().setUri(au)
            args["audioMimeType"]?.toString()?.takeIf{it.isNotBlank()}?.let{ab.setMimeType(it)}
            MergingMediaSource(true,vs,f.createMediaSource(ab.build()))
        } else vs
        lastError=null; p.setMediaSource(source); p.prepare(); p.playWhenReady=true; p.play()
        views.forEach{it.player=p}; return true
    }
    @Synchronized fun state(): Map<String,Any?> {
        val p=exoPlayer ?: return mapOf("ready" to false,"playing" to false,"buffering" to false,"positionMs" to 0L,"durationMs" to 0L,"ended" to false,"error" to (lastError?:""))
        val d=p.duration.takeIf{it!=C.TIME_UNSET && it>0}?:0L
        return mapOf("ready" to (p.playbackState==Player.STATE_READY),"playing" to p.isPlaying,
            "buffering" to (p.playbackState==Player.STATE_BUFFERING),"positionMs" to p.currentPosition,
            "durationMs" to d,"ended" to (p.playbackState==Player.STATE_ENDED),"error" to (lastError?:""))
    }
    @Synchronized fun pause(){exoPlayer?.pause()}
    @Synchronized fun resume(){exoPlayer?.play()}
    @Synchronized fun seek(ms:Long){exoPlayer?.seekTo(ms.coerceAtLeast(0L))}
    @Synchronized fun stop(){exoPlayer?.stop();exoPlayer?.clearMediaItems();lastError=null}
}
internal class KMExoPlayerViewFactory: PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context:Context,viewId:Int,args:Any?):PlatformView=KMExoPlayerPlatformView(context)
}
internal class KMExoPlayerPlatformView(context:Context):PlatformView {
    private val pv=PlayerView(context).apply {
        setBackgroundColor(Color.BLACK); useController=false
        resizeMode=AspectRatioFrameLayout.RESIZE_MODE_FIT; setShutterBackgroundColor(Color.BLACK)
    }
    private val root=FrameLayout(context).apply {
        setBackgroundColor(Color.BLACK)
        addView(pv,FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT,FrameLayout.LayoutParams.MATCH_PARENT))
    }
    init{KMNativePlayer.attach(pv)}
    override fun getView():View=root
    override fun dispose(){KMNativePlayer.detach(pv)}
}
