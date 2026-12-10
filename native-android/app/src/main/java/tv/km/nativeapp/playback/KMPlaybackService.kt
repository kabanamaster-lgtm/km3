package tv.km.nativeapp.playback

import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.database.StandaloneDatabaseProvider
import java.io.File
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

/**
 * Native audio playback host. MediaSessionService owns the player lifecycle and
 * exposes system media controls while KM is backgrounded.
 *
 * Only resolved, playable stream URLs should be submitted to this service.
 */
class KMPlaybackService : MediaSessionService() {
    private var player: ExoPlayer? = null
    private var mediaSession: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val cacheFactory = CacheDataSource.Factory()
            .setCache(MusicStreamCache.get(this))
            .setUpstreamDataSourceFactory(
                DefaultHttpDataSource.Factory()
                    .setUserAgent("KM-Music/1.0")
                    .setConnectTimeoutMs(8_000)
                    .setReadTimeoutMs(15_000)
            )
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        val exoPlayer = ExoPlayer.Builder(this)
            .setMediaSourceFactory(DefaultMediaSourceFactory(cacheFactory))
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                true
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
        player = exoPlayer
        mediaSession = MediaSession.Builder(this, exoPlayer)
            .setId("km-music-session")
            .build()
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    override fun onTaskRemoved(rootIntent: android.content.Intent?) {
        val activePlayer = player
        if (activePlayer == null || !activePlayer.playWhenReady || activePlayer.mediaItemCount == 0) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        val session = mediaSession
        val activePlayer = player
        mediaSession = null
        player = null
        session?.release()
        activePlayer?.release()
        super.onDestroy()
    }

    companion object {
        fun mediaItem(
            streamUrl: String,
            title: String,
            artist: String,
            artworkUrl: String
        ): MediaItem {
            require(streamUrl.startsWith("https://") || streamUrl.startsWith("http://")) {
                "URL de reprodução inválido."
            }
            return MediaItem.Builder()
                .setUri(streamUrl)
                .setMediaMetadata(
                    MediaMetadata.Builder()
                        .setTitle(title)
                        .setArtist(artist)
                        .setArtworkUri(artworkUrl.takeIf { it.isNotBlank() }?.let(android.net.Uri::parse))
                        .build()
                )
                .build()
        }
    }
}


/**
 * A single bounded cache shared by the background music session.
 * It keeps recently buffered audio available for short replays/seeks while
 * preventing the music cache from growing without limit.
 */
private object MusicStreamCache {
    @Volatile
    private var instance: SimpleCache? = null

    fun get(context: android.content.Context): SimpleCache =
        instance ?: synchronized(this) {
            instance ?: SimpleCache(
                File(context.applicationContext.cacheDir, "km_music_stream_cache"),
                LeastRecentlyUsedCacheEvictor(200L * 1024L * 1024L),
                StandaloneDatabaseProvider(context.applicationContext)
            ).also { instance = it }
        }
}
