package tv.km.nativeapp.media

import android.view.ViewGroup
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.SingleSampleMediaSource
import androidx.media3.datasource.DefaultDataSource
import com.github.se_bastiaan.torrentstream.Torrent
import kotlinx.coroutines.delay
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView

@Composable
fun NativeMediaPlayerScreen(url: String, title: String, subtitleUrl: String? = null, subtitleFormat: String? = null, subtitleLanguage: String? = null, torrent: Torrent? = null, torrentFileSize: Long = 0L, onBack: () -> Unit) {
    val context = LocalContext.current
    val recoveryFocusRequester = remember { FocusRequester() }
    var playbackError by remember(url, torrent) { mutableStateOf("") }
    var isBuffering by remember(url, torrent) { mutableStateOf(false) }
    val bufferingTimeoutMessage = "A fonte continua a carregar há mais de 20 segundos. Podes escolher outra fonte."
    val player = remember(url, torrent) {
        ExoPlayer.Builder(context).build().apply {
            val subtitleConfig = subtitleUrl?.let { address ->
                val mime = when (subtitleFormat?.lowercase()) {
                    "srt" -> "application/x-subrip"
                    "vtt", "webvtt" -> "text/vtt"
                    "ass", "ssa" -> "text/x-ssa"
                    else -> "application/x-subrip"
                }
                MediaItem.SubtitleConfiguration.Builder(Uri.parse(address))
                    .setMimeType(mime)
                    .setLanguage(subtitleLanguage ?: "und")
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()
            }
            if (torrent != null) {
                val file = torrent.videoFile
                val mime = when (file.extension.lowercase()) {
                    "mp4", "m4v" -> "video/mp4"
                    "mkv" -> "video/x-matroska"
                    "webm" -> "video/webm"
                    "avi" -> "video/x-msvideo"
                    "mov" -> "video/quicktime"
                    "ts", "m2ts" -> "video/mp2t"
                    else -> null
                }
                val item = MediaItem.Builder().setUri(Uri.parse("km-torrent://stream/" + Uri.encode(file.name)))
                    .apply { if (mime != null) setMimeType(mime) }.build()
                val videoSource = ProgressiveMediaSource.Factory(
                    TorrentMediaDataSource.Factory(torrent, torrentFileSize)
                ).createMediaSource(item)
                val combined = if (subtitleConfig != null) {
                    val subtitleSource = SingleSampleMediaSource.Factory(DefaultDataSource.Factory(context))
                        .createMediaSource(subtitleConfig, C.TIME_UNSET)
                    MergingMediaSource(videoSource, subtitleSource)
                } else videoSource
                setMediaSource(combined)
            } else {
                val mediaItem = MediaItem.Builder().setUri(url).apply {
                    if (subtitleConfig != null) setSubtitleConfigurations(listOf(subtitleConfig))
                }.build()
                setMediaItem(mediaItem)
            }
            addListener(object : Player.Listener {
                override fun onPlaybackStateChanged(playbackState: Int) {
                    isBuffering = playbackState == Player.STATE_BUFFERING
                    if (playbackState == Player.STATE_READY && playbackError == bufferingTimeoutMessage) {
                        playbackError = ""
                    }
                }
                override fun onPlayerError(error: PlaybackException) {
                    playbackError = error.message ?: "Não foi possível reproduzir esta fonte."
                }
            })
            playWhenReady = true
            prepare()
        }
    }
    LaunchedEffect(playbackError) {
        if (playbackError.isNotBlank()) recoveryFocusRequester.requestFocus()
    }
    LaunchedEffect(player, isBuffering, playbackError) {
        if (isBuffering && playbackError.isBlank()) {
            delay(20_000)
            if (player.playbackState == Player.STATE_BUFFERING && playbackError.isBlank()) {
                playbackError = bufferingTimeoutMessage
            }
        }
    }
    BackHandler { onBack() }
    DisposableEffect(player) {
        onDispose {
            player.release()
            if (torrent != null) TorrentPlaybackController.stop()
        }
    }
    Dialog(
        onDismissRequest = onBack,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)
    ) {
      Box(Modifier.fillMaxSize().background(Color.Black)) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = { viewContext ->
                PlayerView(viewContext).apply {
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                    useController = true
                    controllerAutoShow = true
                    keepScreenOn = true
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    this.player = player
                    contentDescription = title
                }
            },
            update = { it.player = player }
        )
        if (playbackError.isNotBlank()) {
            Column(
                modifier = Modifier.align(Alignment.BottomCenter)
                    .background(Color(0xE6101010))
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(playbackError, color = Color.White)
                PlayerRecoveryAction("TENTAR NOVAMENTE", focusRequester = recoveryFocusRequester, onClick = {
                    playbackError = ""
                    isBuffering = true
                    player.seekTo(0)
                    player.playWhenReady = true
                    player.prepare()
                })
                PlayerRecoveryAction("ESCOLHER OUTRA FONTE", onClick = onBack, accent = true)
            }
        }
      }
    }
}


@Composable
private fun PlayerRecoveryAction(label: String, onClick: () -> Unit, accent: Boolean = false, focusRequester: FocusRequester? = null) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(8.dp)
    Box(
        Modifier
            .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .background(Color(0xFF252525), shape)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .focusable()
            .padding(horizontal = 16.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(label, color = if (accent) Color(0xFFFF7185) else Color.White)
    }
}
