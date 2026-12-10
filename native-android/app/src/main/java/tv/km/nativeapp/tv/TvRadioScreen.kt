package tv.km.nativeapp.tv

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import coil.compose.AsyncImage

private val TvRed = Color(0xFFE50914)
private val TvPanel = Color(0xFF171717)

@Composable
fun TvRadioScreen() {
    val context = LocalContext.current
    val repository = remember { TvRadioRepository() }
    val player = remember(context) { ExoPlayer.Builder(context.applicationContext).build() }
    var mode by remember { mutableStateOf(TvRadioMode.TV) }
    var channels by remember { mutableStateOf<List<LiveChannel>>(emptyList()) }
    var selected by remember { mutableStateOf(-1) }
    var loading by remember { mutableStateOf(true) }
    var message by remember { mutableStateOf<String?>(null) }
    var isPlaying by remember { mutableStateOf(false) }
    var fullscreen by remember { mutableStateOf(false) }
    var videoFocused by remember { mutableStateOf(false) }
    var wasFullscreen by remember { mutableStateOf(false) }
    val modeFocusRequester = remember { FocusRequester() }
    val videoFocusRequester = remember { FocusRequester() }
    val radioFocusRequester = remember { FocusRequester() }
    val fullscreenBackFocusRequester = remember { FocusRequester() }
    val firstChannelFocusRequester = remember { FocusRequester() }
    val retryFocusRequester = remember { FocusRequester() }

    LaunchedEffect(mode, fullscreen, channels.size) {
        // Keep focus requests serialized. Separate effects could race and leave
        // DPAD focus on the mode tab instead of the channel list (or video).
        when {
            fullscreen -> {
                wasFullscreen = true
                fullscreenBackFocusRequester.requestFocus()
            }
            wasFullscreen -> {
                videoFocusRequester.requestFocus()
                wasFullscreen = false
            }
            message != null && !loading && selected >= 0 -> retryFocusRequester.requestFocus()
            channels.isNotEmpty() -> firstChannelFocusRequester.requestFocus()
            mode == TvRadioMode.RADIO -> radioFocusRequester.requestFocus()
            else -> modeFocusRequester.requestFocus()
        }
    }

    LaunchedEffect(message, loading, selected) {
        if (message != null && !loading && selected >= 0) {
            retryFocusRequester.requestFocus()
        }
    }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(playing: Boolean) { isPlaying = playing }
            override fun onPlayerError(error: PlaybackException) {
                message = error.message ?: "Não foi possível reproduzir esta transmissão."
            }
        }
        player.addListener(listener)
        onDispose {
            player.removeListener(listener)
            player.release()
        }
    }

    fun playChannel(index: Int, availableChannels: List<LiveChannel> = channels) {
        val channel = availableChannels.getOrNull(index) ?: return
        selected = index
        message = null
        player.setMediaItem(MediaItem.fromUri(channel.streamUrl))
        player.prepare()
        player.play()
    }

    LaunchedEffect(mode) {
        loading = true
        message = null
        channels = emptyList()
        selected = -1
        player.stop()
        try {
            val loaded = repository.load(mode)
            channels = loaded
            if (loaded.isEmpty()) {
                message = if (mode == TvRadioMode.RADIO) "Não foram encontradas as seis rádios previstas." else "Não foram encontrados canais portugueses."
            } else {
                val preferred = if (mode == TvRadioMode.RADIO) {
                    loaded.indexOfFirst { it.name.contains("Mega Hits", true) }
                } else {
                    loaded.indexOfFirst { it.name.contains("CNN Portugal", true) }
                }
                if (preferred >= 0) {
                    // Use the freshly loaded list: Compose state updates are observed
                    // on the next recomposition, so the captured channels value may be stale here.
                    playChannel(preferred, loaded)
                } else {
                    // Never silently start an unrelated channel/radio as the default.
                    message = if (mode == TvRadioMode.RADIO) {
                        "Mega Hits não está disponível nesta lista. Escolhe uma das rádios apresentadas."
                    } else {
                        "CNN Portugal não está disponível nesta lista. Escolhe um canal apresentado."
                    }
                }
            }
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            message = error.message ?: "Não foi possível carregar a lista de canais."
        } finally {
            loading = false
        }
    }

    BackHandler(enabled = fullscreen) { fullscreen = false }

    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            Text("EM DIRETO", color = Color.White, fontSize = 21.sp, fontWeight = FontWeight.Black)
            ModeButton("TV", mode == TvRadioMode.TV, modeFocusRequester) { mode = TvRadioMode.TV }
            ModeButton("Rádio", mode == TvRadioMode.RADIO, radioFocusRequester) { mode = TvRadioMode.RADIO }
            Spacer(Modifier.weight(1f))
            Text(if (mode == TvRadioMode.RADIO) "KM RADIO" else "KM TV", color = Color(0xFFFF9AA0), fontSize = 11.sp, fontWeight = FontWeight.Bold)
        }

        if (fullscreen) {
            Box(Modifier.weight(1f).fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Color.Black)) {
                AndroidView(
                    factory = { PlayerView(it).apply { this.player = player; useController = false } },
                    update = { it.player = player },
                    modifier = Modifier.fillMaxSize()
                )
                ModeButton("Voltar", false, fullscreenBackFocusRequester) { fullscreen = false }
            }
        } else {
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Column(Modifier.weight(1.65f).fillMaxHeight(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    val videoShape = RoundedCornerShape(14.dp)
                    Box(
                        Modifier.weight(1f).fillMaxWidth().clip(videoShape).background(Color.Black)
                            .then(if (videoFocused) Modifier.border(2.dp, Color.White, videoShape) else Modifier)
                            .focusRequester(videoFocusRequester)
                            .onFocusChanged { videoFocused = it.isFocused }
                            .clickable { fullscreen = true }
                            .focusable()
                    ) {
                        AndroidView(
                            factory = { PlayerView(it).apply { this.player = player; useController = false } },
                            update = { it.player = player },
                            modifier = Modifier.fillMaxSize()
                        )
                        if (loading) CircularProgressIndicator(Modifier.align(Alignment.Center), color = TvRed)
                        if (message != null) {
                            Column(
                                Modifier.align(Alignment.Center).padding(22.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Text(message.orEmpty(), color = Color.White, fontSize = 13.sp)
                                if (!loading && selected >= 0) {
                                    ModeButton("TENTAR NOVAMENTE", false, retryFocusRequester) {
                                        playChannel(selected)
                                    }
                                }
                            }
                        }
                    }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                        Text(channels.getOrNull(selected)?.name ?: "KM", color = Color.White,
                            fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f), maxLines = 1)
                        ModeButton(if (isPlaying) "Pausar" else "Reproduzir", false) {
                            if (isPlaying) player.pause() else player.play()
                        }
                        ModeButton("Ecrã completo", false) { fullscreen = true }
                    }
                }
                Column(Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(14.dp))
                    .background(TvPanel).padding(10.dp)) {
                    Text(if (mode == TvRadioMode.RADIO) "RÁDIOS" else "CANAIS", color = Color.White,
                        fontSize = 15.sp, fontWeight = FontWeight.Black, modifier = Modifier.padding(8.dp))
                    if (loading && channels.isEmpty()) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(color = TvRed)
                        }
                    } else {
                        LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            itemsIndexed(channels, key = { _, item -> item.id }) { index, channel ->
                                ChannelRow(
                                    channel = channel,
                                    selected = selected == index,
                                    focusRequester = if (index == 0) firstChannelFocusRequester else null
                                ) { playChannel(index) }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ModeButton(label: String, selected: Boolean, focusRequester: FocusRequester? = null, onClick: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(10.dp)
    Box(
        Modifier.clip(shape)
            .background(if (selected) Color(0xFF3A1117) else TvPanel)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick).focusable()
            .padding(horizontal = 14.dp, vertical = 9.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun ChannelRow(channel: LiveChannel, selected: Boolean, focusRequester: FocusRequester? = null, onClick: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(10.dp)
    Row(
        Modifier.fillMaxWidth().clip(shape)
            .background(if (selected) Color(0xFF351014) else Color(0xFF202020))
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick).focusable()
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        AsyncImage(model = channel.logoUrl, contentDescription = null,
            modifier = Modifier.size(42.dp).clip(RoundedCornerShape(7.dp)))
        Column(Modifier.weight(1f)) {
            Text(channel.name, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Text(if (selected) "A reproduzir" else channel.group.ifBlank { "Em direto" },
                color = if (selected) Color(0xFFFF9AA0) else Color.LightGray, fontSize = 10.sp, maxLines = 1)
        }
    }
}
