package tv.km.nativeapp.music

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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import coil.compose.AsyncImage

private val MusicRed = Color(0xFFE50914)
private val MusicSurface = Color(0xFF171717)

@Composable
fun MusicScreen(section: MusicSection, onTrackSelected: (MusicTrack) -> Unit) {
    val context = LocalContext.current
    val model: MusicViewModel = viewModel(factory = remember(context) { MusicViewModel.Factory(context) })
    val state by model.state.collectAsStateWithLifecycle()
    var activeSection by remember(section) { mutableStateOf(section) }
    var searchCategory by remember { mutableStateOf("Músicas") }
    val detailTitle = state.detailTitle
    BackHandler(enabled = detailTitle != null) { model.clearDetail() }

    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (detailTitle != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                SectionButton("‹ Voltar", false) { model.clearDetail() }
                Column {
                    Text(detailTitle, color = Color.White, fontSize = 23.sp, fontWeight = FontWeight.Bold)
                    Text(state.detailSubtitle, color = Color.LightGray, fontSize = 12.sp)
                }
            }
            if (state.detailLoading) {
                Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(color = MusicRed)
                }
            } else if (state.detailLyrics.isNotEmpty()) {
                LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(state.detailLyrics) { line ->
                        Text(line.text, color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Medium)
                    }
                }
            } else if (state.detailAlbums.isNotEmpty()) {
                Text("Álbuns", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                AlbumResultList(state.detailAlbums, onAlbumClick = model::openAlbum, modifier = Modifier.weight(1f))
            } else {
                Text("Faixas", color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                MusicTrackList(state.detailTracks, state.favorites, model, onTrackSelected, Modifier.weight(1f))
            }
            state.error?.let { Text(it, color = Color(0xFFFF8A8A), fontSize = 12.sp) }
        } else {
        if (state.nowPlaying != null || state.playbackMessage != null) {
            Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
                    .background(Color(0xFF251014)).padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(9.dp)
            ) {
                AsyncImage(
                    model = state.playback.artworkUrl.ifBlank { state.nowPlaying?.coverUrl.orEmpty() },
                    contentDescription = "Capa da faixa atual",
                    modifier = Modifier.size(48.dp).clip(RoundedCornerShape(7.dp))
                )
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(state.playback.title.ifBlank { state.nowPlaying?.title ?: "KM Music" }, color = Color.White,
                        fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                    val playbackStatus = when {
                        state.playback.error != null -> state.playback.error
                        state.playback.isBuffering || state.playbackLoading -> "A carregar stream…"
                        state.playback.isPlaying -> "A reproduzir • ${state.playback.artist.ifBlank { state.nowPlaying?.artist.orEmpty() }}"
                        state.playback.queueSize > 0 -> "Em pausa • ${state.playback.artist.ifBlank { state.nowPlaying?.artist.orEmpty() }}"
                        else -> state.playbackMessage ?: state.nowPlaying?.artist.orEmpty()
                    }
                    Text(playbackStatus.orEmpty(),
                        color = if (state.playback.error != null) Color(0xFFFF8A8A)
                            else if (state.playback.isBuffering || state.playbackLoading) Color(0xFFFFC078)
                            else Color(0xFFFF9AA0),
                        fontSize = 11.sp, maxLines = 1)
                    if (state.playback.durationMs > 0L) {
                        var seekProgress by remember(state.playback.queueIndex, state.playback.durationMs) {
                            mutableStateOf((state.playback.positionMs.toFloat() / state.playback.durationMs.toFloat()).coerceIn(0f, 1f))
                        }
                        var isSeeking by remember { mutableStateOf(false) }
                        LaunchedEffect(state.playback.positionMs, state.playback.durationMs) {
                            if (!isSeeking && state.playback.durationMs > 0L) {
                                seekProgress = (state.playback.positionMs.toFloat() / state.playback.durationMs.toFloat()).coerceIn(0f, 1f)
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                            Text(formatMusicTime(state.playback.positionMs), color = Color.LightGray, fontSize = 10.sp)
                            Slider(
                                value = seekProgress,
                                onValueChange = { seekProgress = it; isSeeking = true },
                                onValueChangeFinished = {
                                    model.seekTo((seekProgress * state.playback.durationMs).toLong())
                                    isSeeking = false
                                },
                                valueRange = 0f..1f,
                                modifier = Modifier.weight(1f).height(22.dp)
                            )
                            Text(formatMusicTime(state.playback.durationMs), color = Color.LightGray, fontSize = 10.sp)
                        }
                    }
                }
                SectionButton("|◀", false) { model.skipPrevious() }
                SectionButton("Ⅱ / ▶", false) { model.togglePlayback() }
                SectionButton("▶|", false) { model.skipNext() }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            SectionButton("Início", activeSection == MusicSection.HOME) { activeSection = MusicSection.HOME }
            SectionButton("Pesquisar", activeSection == MusicSection.SEARCH) { activeSection = MusicSection.SEARCH }
            SectionButton("Favoritos", activeSection == MusicSection.LIBRARY) { activeSection = MusicSection.LIBRARY }
            Spacer(Modifier.weight(1f))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                Box(Modifier.size(7.dp).background(MusicRed, RoundedCornerShape(50)))
                Text("KM MUSIC", color = Color(0xFFBDBDBD), fontSize = 11.sp, fontWeight = FontWeight.Black, letterSpacing = 1.3.sp)
            }
        }

        when (activeSection) {
            MusicSection.HOME -> {
                LazyColumn(
                    Modifier.weight(1f).fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(18.dp)
                ) {
                    item {
                        Column(
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
                                .background(Color(0xFF251014)).padding(horizontal = 22.dp, vertical = 18.dp),
                            verticalArrangement = Arrangement.spacedBy(7.dp)
                        ) {
                            Text("KM MUSIC  /  YOUTUBE MUSIC", color = Color(0xFFFF9AA0),
                                fontSize = 10.sp, fontWeight = FontWeight.Black, letterSpacing = 1.8.sp)
                            Text("A tua música, em grande.", color = Color.White, fontSize = 27.sp, fontWeight = FontWeight.Bold)
                            Text("Álbuns, artistas, playlists e descobertas para o grande ecrã.",
                                color = Color.LightGray, fontSize = 13.sp)
                        }
                    }
                    if (state.editorialPlaylists.isNotEmpty()) {
                        item {
                            MusicHomeShelf("Playlists para ti") {
                                PlaylistHomeShelf(state.editorialPlaylists, model::openPlaylist)
                            }
                        }
                    }
                    if (state.newAlbums.isNotEmpty()) {
                        item {
                            MusicHomeShelf("Novos álbuns") {
                                AlbumHomeShelf(state.newAlbums, model::openAlbum)
                            }
                        }
                    }
                    if (state.popularAlbums.isNotEmpty()) {
                        item {
                            MusicHomeShelf("Álbuns populares") {
                                AlbumHomeShelf(state.popularAlbums, model::openAlbum)
                            }
                        }
                    }
                    if (state.discoveryArtists.isNotEmpty()) {
                        item {
                            MusicHomeShelf("Artistas em destaque") {
                                ArtistHomeShelf(state.discoveryArtists, model::openArtist)
                            }
                        }
                    }
                    if (state.chart.isNotEmpty()) {
                        item {
                            MusicHomeShelf("Êxitos em Portugal") {
                                TrackHomeShelf(state.chart, model, onTrackSelected)
                            }
                        }
                    }
                    if (state.favorites.isNotEmpty()) {
                        item {
                            MusicHomeShelf("A tua biblioteca") {
                                TrackHomeShelf(state.favorites, model, onTrackSelected)
                            }
                        }
                    }
                    if (state.loading || (state.chart.isEmpty() && state.editorialPlaylists.isEmpty() &&
                            state.newAlbums.isEmpty() && state.discoveryArtists.isEmpty())) {
                        item {
                            Box(Modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(color = MusicRed)
                            }
                        }
                    }
                }
            }
            MusicSection.SEARCH -> {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    OutlinedTextField(
                        value = state.query,
                        onValueChange = model::updateQuery,
                        modifier = Modifier.weight(1f),
                        singleLine = true,
                        label = { Text("Pesquisar músicas e artistas") }
                    )
                    Button(onClick = model::search) { Text("Pesquisar") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf("Músicas", "Artistas", "Álbuns", "Playlists").forEach { category ->
                        SectionButton(category, searchCategory == category) { searchCategory = category }
                    }
                }
                Text("Resultados", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                when (searchCategory) {
                    "Músicas" -> MusicTrackList(state.searchResults, state.favorites, model, onTrackSelected, Modifier.weight(1f))
                    "Artistas" -> ArtistResultList(state.artistResults, model::openArtist, Modifier.weight(1f))
                    "Álbuns" -> AlbumResultList(state.albumResults, model::openAlbum, Modifier.weight(1f))
                    else -> PlaylistResultList(state.playlistResults, model::openPlaylist, Modifier.weight(1f))
                }
            }
            MusicSection.LIBRARY -> {
                Text("A tua biblioteca", color = Color.White, fontSize = 24.sp, fontWeight = FontWeight.Bold)
                Text("Músicas guardadas neste dispositivo", color = Color.LightGray, fontSize = 13.sp)
                if (state.favorites.isEmpty()) {
                    Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                        Text("Ainda não guardaste músicas. Usa o coração numa faixa.", color = Color.LightGray)
                    }
                } else MusicTrackList(state.favorites, state.favorites, model, onTrackSelected, Modifier.weight(1f))
            }
        }

        if (state.loading) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), color = MusicRed, strokeWidth = 2.dp)
                Text("A carregar catálogo…", color = Color.LightGray, fontSize = 12.sp)
            }
        }
        state.error?.let { Text(it, color = Color(0xFFFF8A8A), fontSize = 12.sp) }
        }
    }
}

@Composable
private fun MusicHomeShelf(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
        Text(title, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        content()
    }
}

@Composable
private fun PlaylistHomeShelf(items: List<MusicPlaylist>, onClick: (MusicPlaylist) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items.take(14), key = { "home-playlist-${it.id}" }) { playlist ->
            HomeArtworkCard(playlist.title, playlist.curator, playlist.coverUrl, false) { onClick(playlist) }
        }
    }
}

@Composable
private fun AlbumHomeShelf(items: List<MusicAlbum>, onClick: (MusicAlbum) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items.take(14), key = { "home-album-${it.id}" }) { album ->
            HomeArtworkCard(album.title, album.artist, album.coverUrl, false) { onClick(album) }
        }
    }
}

@Composable
private fun ArtistHomeShelf(items: List<MusicArtist>, onClick: (MusicArtist) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items.take(14), key = { "home-artist-${it.id}" }) { artist ->
            HomeArtworkCard(artist.name, "${artist.albumCount} álbuns", artist.pictureUrl, true) { onClick(artist) }
        }
    }
}

@Composable
private fun TrackHomeShelf(items: List<MusicTrack>, model: MusicViewModel, onTrackSelected: (MusicTrack) -> Unit) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items.take(16), key = { "home-track-${it.favoriteKey}" }) { track ->
            HomeArtworkCard(track.title, track.artist, track.coverUrl, false) {
                model.playTrack(track, items)
                onTrackSelected(track)
            }
        }
    }
}

@Composable
private fun HomeArtworkCard(
    title: String,
    subtitle: String,
    imageUrl: String,
    circular: Boolean,
    onClick: () -> Unit
) {
    var focused by remember { mutableStateOf(false) }
    val shape = if (circular) RoundedCornerShape(50) else RoundedCornerShape(12.dp)
    Column(
        Modifier.width(148.dp).clip(RoundedCornerShape(14.dp))
            .background(if (focused) Color(0xFF292929) else MusicSurface)
            .then(if (focused) Modifier.border(2.dp, Color.White, RoundedCornerShape(14.dp)) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .focusable()
            .padding(8.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        AsyncImage(
            model = imageUrl,
            contentDescription = title,
            modifier = Modifier.size(132.dp).clip(shape),
            contentScale = ContentScale.Crop
        )
        Text(title, color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 2)
        Text(subtitle, color = Color.LightGray, fontSize = 11.sp, maxLines = 1)
    }
}

@Composable
private fun SectionButton(label: String, selected: Boolean, onClick: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(22.dp)
    Box(
        Modifier.clip(shape)
            .background(if (selected) Color(0xFF49151D) else MusicSurface)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick).focusable()
            .padding(horizontal = 17.dp, vertical = 11.dp)
    ) {
        Text(label, color = Color.White, fontSize = 13.sp, fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium)
    }
}

@Composable
private fun MusicTrackList(
    tracks: List<MusicTrack>,
    favorites: List<MusicTrack>,
    model: MusicViewModel,
    onTrackSelected: (MusicTrack) -> Unit,
    modifier: Modifier = Modifier
) {
    if (tracks.isEmpty()) {
        Box(Modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
            Text("Sem músicas para mostrar.", color = Color.LightGray)
        }
        return
    }
    LazyColumn(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        items(tracks, key = { it.favoriteKey }) { track ->
            val favorite = favorites.any { it.favoriteKey == track.favoriteKey }
            var focused by remember { mutableStateOf(false) }
            val shape = RoundedCornerShape(12.dp)
            Row(
                Modifier.fillMaxWidth().clip(shape)
                    .background(if (focused) Color(0xFF292929) else MusicSurface)
                    .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                    .onFocusChanged { focused = it.isFocused }
                    .clickable { model.playTrack(track, tracks); onTrackSelected(track) }.focusable()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                AsyncImage(
                    model = track.coverUrl,
                    contentDescription = "Capa de ${track.title}",
                    modifier = Modifier.size(52.dp).clip(RoundedCornerShape(7.dp))
                )
                Spacer(Modifier.width(13.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(track.title, color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                    Text(track.artist, color = Color.LightGray, fontSize = 12.sp, maxLines = 1)
                }
                var lyricsFocused by remember(track.favoriteKey) { mutableStateOf(false) }
                Box(
                    Modifier.clip(RoundedCornerShape(20.dp))
                        .background(if (lyricsFocused) Color(0xFF3A3A3A) else Color.Transparent)
                        .then(if (lyricsFocused) Modifier.border(2.dp, Color.White, RoundedCornerShape(20.dp)) else Modifier)
                        .onFocusChanged { lyricsFocused = it.isFocused }
                        .clickable { model.openLyrics(track) }
                        .focusable()
                        .padding(horizontal = 10.dp, vertical = 9.dp)
                ) {
                    Text("Letras", color = if (lyricsFocused) Color.White else Color.LightGray, fontSize = 11.sp)
                }
                var favoriteFocused by remember(track.favoriteKey) { mutableStateOf(false) }
                Box(
                    Modifier.clip(RoundedCornerShape(20.dp))
                        .background(if (favoriteFocused) Color(0xFF3A3A3A) else Color.Transparent)
                        .then(if (favoriteFocused) Modifier.border(2.dp, Color.White, RoundedCornerShape(20.dp)) else Modifier)
                        .onFocusChanged { favoriteFocused = it.isFocused }
                        .clickable { model.toggleFavorite(track) }
                        .focusable()
                        .padding(horizontal = 13.dp, vertical = 9.dp)
                ) {
                    Text(if (favorite) "♥" else "♡", color = if (favorite) MusicRed else Color.White, fontSize = 20.sp)
                }
            }
        }
    }
}


@Composable
private fun ArtistResultList(items: List<MusicArtist>, onArtistClick: (MusicArtist) -> Unit, modifier: Modifier = Modifier) {
    if (items.isEmpty()) {
        Box(modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
            Text("Sem artistas encontrados.", color = Color.LightGray)
        }
        return
    }
    LazyColumn(modifier = modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(items, key = { "artist-${it.id}" }) { artist ->
            var focused by remember { mutableStateOf(false) }
            val shape = RoundedCornerShape(12.dp)
            Row(
                Modifier.fillMaxWidth().clip(shape)
                    .background(if (focused) Color(0xFF292929) else MusicSurface)
                    .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                    .onFocusChanged { focused = it.isFocused }
                    .clickable { onArtistClick(artist) }.focusable()
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                AsyncImage(model = artist.pictureUrl, contentDescription = "Artista ${artist.name}",
                    modifier = Modifier.size(58.dp).clip(RoundedCornerShape(30.dp)))
                Spacer(Modifier.width(13.dp))
                Column {
                    Text(artist.name, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    Text("${artist.albumCount} álbuns", color = Color.LightGray, fontSize = 12.sp)
                }
            }
        }
    }
}

@Composable
private fun PlaylistResultList(items: List<MusicPlaylist>, onPlaylistClick: (MusicPlaylist) -> Unit, modifier: Modifier = Modifier) {
    if (items.isEmpty()) {
        Box(modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
            Text("Sem playlists encontradas.", color = Color.LightGray)
        }
        return
    }
    LazyColumn(modifier = modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(items, key = { "playlist-${it.id}" }) { playlist ->
            var focused by remember { mutableStateOf(false) }
            val shape = RoundedCornerShape(12.dp)
            Row(
                Modifier.fillMaxWidth().clip(shape)
                    .background(if (focused) Color(0xFF292929) else MusicSurface)
                    .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                    .onFocusChanged { focused = it.isFocused }
                    .clickable { onPlaylistClick(playlist) }.focusable()
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                AsyncImage(model = playlist.coverUrl, contentDescription = "Capa de ${playlist.title}",
                    modifier = Modifier.size(58.dp).clip(RoundedCornerShape(7.dp)))
                Spacer(Modifier.width(13.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(playlist.title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    Text(playlist.curator.ifBlank { "Curadoria não identificada" }, color = Color.LightGray, fontSize = 12.sp)
                }
                val provenanceLabel = when (playlist.provenance) {
                    PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL -> "YT MUSIC"
                    PlaylistProvenance.YOUTUBE_CHARTS -> "CHARTS"
                    PlaylistProvenance.ARTIST_OFFICIAL -> "ARTISTA"
                    PlaylistProvenance.UNVERIFIED -> "NÃO VERIFICADA"
                }
                Text(provenanceLabel, color = if (playlist.provenance == PlaylistProvenance.UNVERIFIED) Color(0xFFFFC078) else Color(0xFFFF9AA0),
                    fontSize = 9.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun AlbumResultList(items: List<MusicAlbum>, onAlbumClick: (MusicAlbum) -> Unit, modifier: Modifier = Modifier) {
    if (items.isEmpty()) {
        Box(modifier.fillMaxWidth().height(100.dp), contentAlignment = Alignment.Center) {
            Text("Sem álbuns encontrados.", color = Color.LightGray)
        }
        return
    }
    LazyColumn(modifier = modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(items, key = { "album-${it.id}" }) { album ->
            var focused by remember { mutableStateOf(false) }
            val shape = RoundedCornerShape(12.dp)
            Row(
                Modifier.fillMaxWidth().clip(shape)
                    .background(if (focused) Color(0xFF292929) else MusicSurface)
                    .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
                    .onFocusChanged { focused = it.isFocused }
                    .clickable { onAlbumClick(album) }.focusable()
                    .padding(10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                AsyncImage(model = album.coverUrl, contentDescription = "Álbum ${album.title}",
                    modifier = Modifier.size(58.dp).clip(RoundedCornerShape(7.dp)))
                Spacer(Modifier.width(13.dp))
                Column {
                    Text(album.title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    Text("${album.artist} • ${album.trackCount} faixas", color = Color.LightGray, fontSize = 12.sp)
                }
            }
        }
    }
}


private fun formatMusicTime(milliseconds: Long): String {
    val totalSeconds = (milliseconds.coerceAtLeast(0L) / 1000L).toInt()
    return "%d:%02d".format(totalSeconds / 60, totalSeconds % 60)
}
