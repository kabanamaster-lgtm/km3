package tv.km.nativeapp.playback

import android.content.ComponentName
import android.content.Context
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.Executor
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

data class ResolvedMusicQueueItem(
    val streamUrl: String,
    val title: String,
    val artist: String,
    val artworkUrl: String
)

data class MusicPlaybackState(
    val title: String = "",
    val artist: String = "",
    val artworkUrl: String = "",
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val bufferedPositionMs: Long = 0L,
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    val queueIndex: Int = -1,
    val queueSize: Int = 0,
    val error: String? = null
)

/**
 * Activity/ViewModel-side bridge to the background MediaSession.
 * Stream extraction is deliberately kept outside this class: only a provider
 * that has resolved a playable URL may hand items to the player.
 */
class MusicPlaybackController(context: Context) {
    private val appContext = context.applicationContext
    private val executor = Executor { command -> command.run() }
    private var controllerFuture: ListenableFuture<MediaController>? = null
    private var controller: MediaController? = null
    private val mutableState = MutableStateFlow(MusicPlaybackState())
    val state: StateFlow<MusicPlaybackState> = mutableState.asStateFlow()

    private val playerListener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            publish()
        }

        override fun onPlayerError(error: PlaybackException) {
            val active = controller
            if (active != null && active.hasNextMediaItem()) {
                // A failed extraction must not leave the music queue stuck.
                // Move to the next already-resolved track and resume playback.
                active.seekToNextMediaItem()
                active.prepare()
                active.play()
                publish(null)
            } else {
                publish(error.message ?: "Erro durante a reprodução.")
            }
        }
    }

    private fun publish(error: String? = mutableState.value.error) {
        val active = controller
        if (active == null) {
            mutableState.value = MusicPlaybackState(error = error)
            return
        }
        val metadata = active.currentMediaItem?.mediaMetadata
        val duration = active.duration.takeIf { it != C.TIME_UNSET && it > 0L } ?: 0L
        mutableState.value = MusicPlaybackState(
            title = metadata?.title?.toString().orEmpty(),
            artist = metadata?.artist?.toString().orEmpty(),
            artworkUrl = metadata?.artworkUri?.toString().orEmpty(),
            positionMs = active.currentPosition.coerceAtLeast(0L),
            durationMs = duration,
            bufferedPositionMs = active.bufferedPosition.coerceAtLeast(0L),
            isPlaying = active.isPlaying,
            isBuffering = active.playbackState == Player.STATE_BUFFERING,
            queueIndex = active.currentMediaItemIndex,
            queueSize = active.mediaItemCount,
            error = error
        )
    }

    /** Refreshes the time fields; call periodically while the player is visible. */
    fun refreshPosition() = publish()

    suspend fun connect(): Boolean {
        controller?.let { return true }
        val token = SessionToken(
            appContext,
            ComponentName(appContext, KMPlaybackService::class.java)
        )
        val future = MediaController.Builder(appContext, token).buildAsync()
        controllerFuture = future
        return try {
            suspendCancellableCoroutine { continuation ->
                future.addListener({
                    try {
                        val connected = future.get()
                        controller = connected
                        connected.addListener(playerListener)
                        publish(null)
                        if (continuation.isActive) continuation.resume(true)
                    } catch (error: Exception) {
                        if (continuation.isActive) continuation.resumeWithException(error)
                    }
                }, executor)
                continuation.invokeOnCancellation { future.cancel(false) }
            }
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            controllerFuture = null
            throw cancelled
        } catch (error: Exception) {
            controllerFuture = null
            false
        }
    }

    fun playQueue(items: List<ResolvedMusicQueueItem>, startIndex: Int = 0): Boolean {
        val active = controller ?: return false
        if (items.isEmpty() || startIndex !in items.indices) return false
        val mediaItems = items.map { item ->
            runCatching {
                KMPlaybackService.mediaItem(item.streamUrl, item.title, item.artist, item.artworkUrl)
            }.getOrNull() ?: return false
        }
        active.setMediaItems(mediaItems, startIndex, C.TIME_UNSET)
        active.prepare()
        active.play()
        publish(null)
        return true
    }

    fun addQueueItems(items: List<ResolvedMusicQueueItem>): Boolean {
        val active = controller ?: return false
        if (items.isEmpty()) return true
        val mediaItems = items.map { item ->
            runCatching {
                KMPlaybackService.mediaItem(item.streamUrl, item.title, item.artist, item.artworkUrl)
            }.getOrNull() ?: return false
        }
        active.addMediaItems(mediaItems)
        publish()
        return true
    }

    fun stopAndClear() {
        controller?.let { active ->
            active.stop()
            active.clearMediaItems()
        }
        publish(null)
    }

    fun play() { controller?.play(); publish() }
    fun pause() { controller?.pause(); publish() }
    fun togglePlayPause() {
        controller?.let { if (it.isPlaying) it.pause() else it.play() }
        publish()
    }
    fun skipNext() { controller?.seekToNextMediaItem(); publish() }
    fun skipPrevious() { controller?.seekToPreviousMediaItem(); publish() }
    fun seekTo(positionMs: Long) { controller?.seekTo(positionMs.coerceAtLeast(0L)); publish() }
    fun currentPositionMs(): Long = controller?.currentPosition?.coerceAtLeast(0L) ?: 0L
    fun isPlaying(): Boolean = controller?.isPlaying == true

    fun release() {
        controller?.removeListener(playerListener)
        controller = null
        controllerFuture?.let { future -> MediaController.releaseFuture(future) }
        controllerFuture = null
    }
}
