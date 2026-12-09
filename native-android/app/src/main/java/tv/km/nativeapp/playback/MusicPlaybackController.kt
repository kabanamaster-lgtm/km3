package tv.km.nativeapp.playback

import android.content.ComponentName
import android.content.Context
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.concurrent.Executor
import com.google.common.util.concurrent.ListenableFuture
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

data class ResolvedMusicQueueItem(
    val streamUrl: String,
    val title: String,
    val artist: String,
    val artworkUrl: String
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
                        if (continuation.isActive) continuation.resume(true)
                    } catch (error: Exception) {
                        if (continuation.isActive) continuation.resumeWithException(error)
                    }
                }, executor)
                continuation.invokeOnCancellation { future.cancel(false) }
            }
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
                KMPlaybackService.mediaItem(
                    item.streamUrl, item.title, item.artist, item.artworkUrl
                )
            }.getOrNull() ?: return false
        }
        active.setMediaItems(mediaItems, startIndex, C.TIME_UNSET)
        active.prepare()
        active.play()
        return true
    }

    fun addQueueItems(items: List<ResolvedMusicQueueItem>): Boolean {
        val active = controller ?: return false
        if (items.isEmpty()) return true
        val mediaItems = items.map { item ->
            runCatching {
                KMPlaybackService.mediaItem(
                    item.streamUrl, item.title, item.artist, item.artworkUrl
                )
            }.getOrNull() ?: return false
        }
        active.addMediaItems(mediaItems)
        return true
    }

    fun play() { controller?.play() }
    fun pause() { controller?.pause() }
    fun togglePlayPause() {
        controller?.let { if (it.isPlaying) it.pause() else it.play() }
    }
    fun skipNext() { controller?.seekToNextMediaItem() }
    fun skipPrevious() { controller?.seekToPreviousMediaItem() }
    fun seekTo(positionMs: Long) { controller?.seekTo(positionMs.coerceAtLeast(0L)) }
    fun currentPositionMs(): Long = controller?.currentPosition?.coerceAtLeast(0L) ?: 0L
    fun isPlaying(): Boolean = controller?.isPlaying == true

    fun release() {
        controller = null
        controllerFuture?.let { future -> MediaController.releaseFuture(future) }
        controllerFuture = null
    }
}
