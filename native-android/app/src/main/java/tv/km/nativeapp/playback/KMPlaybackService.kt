package tv.km.nativeapp.playback

import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.exoplayer.ExoPlayer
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
        val exoPlayer = ExoPlayer.Builder(this)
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
