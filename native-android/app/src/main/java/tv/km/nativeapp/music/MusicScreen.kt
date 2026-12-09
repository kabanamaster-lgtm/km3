package tv.km.nativeapp.music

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
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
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

    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            SectionButton("Início", activeSection == MusicSection.HOME) { activeSection = MusicSection.HOME }
            SectionButton("Pesquisar", activeSection == MusicSection.SEARCH) { activeSection = MusicSection.SEARCH }
            SectionButton("Favoritos", activeSection == MusicSection.LIBRARY) { activeSection = MusicSection.LIBRARY }
            Spacer(Modifier.weight(1f))
            Text("DEEZER", color = Color(0xFFAAAAAA), fontSize = 11.sp, fontWeight = FontWeight.Bold)
        }

        when (activeSection) {
            MusicSection.HOME -> {
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
                        .background(Color(0xFF251014)).padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp)
                ) {
                    Text("A tua música. Sem complicações.", color = Color.White, fontSize = 25.sp, fontWeight = FontWeight.Bold)
                    Text("Top Portugal, pesquisa e favoritos numa experiência pensada para o comando.", color = Color.LightGray, fontSize = 14.sp)
                }
                Text("Top Portugal", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                MusicTrackList(state.chart, state.favorites, model, onTrackSelected, Modifier.weight(1f))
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
                Text("Resultados", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                MusicTrackList(state.searchResults, state.favorites, model, onTrackSelected, Modifier.weight(1f))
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
                    .clickable { onTrackSelected(track) }.focusable()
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
                Box(
                    Modifier.clip(RoundedCornerShape(20.dp))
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
