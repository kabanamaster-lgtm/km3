package tv.km.nativeapp.ui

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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tv.km.nativeapp.music.MusicScreen
import tv.km.nativeapp.music.MusicSection
import tv.km.nativeapp.music.MusicTrack

private enum class Destination(val label: String) {
    HOME("Início"), MUSIC("Música"), SEARCH("Pesquisar"), LIBRARY("Biblioteca"),
    MOVIES("Filmes"), SERIES("Séries"), TV("TV e Rádio"), SETTINGS("Definições")
}

@Composable
fun KMNativeApp() {
    var destination by remember { mutableStateOf(Destination.HOME) }
    var nowSelected by remember { mutableStateOf("Nenhuma música selecionada") }
    val focusRequesters = remember { Destination.entries.associateWith { FocusRequester() } }

    LaunchedEffect(Unit) { focusRequesters.getValue(Destination.HOME).requestFocus() }
    BackHandler(enabled = destination != Destination.HOME) { destination = Destination.HOME }

    Surface(Modifier.fillMaxSize(), color = Color(0xFF080808)) {
        Row(
            Modifier.fillMaxSize().padding(horizontal = 34.dp, vertical = 24.dp),
            horizontalArrangement = Arrangement.spacedBy(30.dp)
        ) {
            Column(
                Modifier.width(220.dp).fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text("KM", color = Color.White, fontSize = 34.sp, fontWeight = FontWeight.Black)
                Text("ENTRETENIMENTO", color = Color.Gray, fontSize = 10.sp, letterSpacing = 2.sp)
                Spacer(Modifier.padding(top = 8.dp))
                Destination.entries.forEach { item ->
                    NavigationItem(
                        label = item.label,
                        selected = destination == item,
                        focusRequester = focusRequesters.getValue(item),
                        onClick = { destination = item }
                    )
                }
            }

            Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(destination.label, color = Color.White, fontSize = 29.sp, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.weight(1f))
                    Text("KM  •  ANDROID TV", color = Color.Gray, fontSize = 12.sp)
                }

                when (destination) {
                    Destination.HOME, Destination.MUSIC -> MusicScreen(MusicSection.HOME, { track -> nowSelected = track.title + " — " + track.artist })
                    Destination.SEARCH -> MusicScreen(MusicSection.SEARCH, { track -> nowSelected = track.title + " — " + track.artist })
                    Destination.LIBRARY -> MusicScreen(MusicSection.LIBRARY, { track -> nowSelected = track.title + " — " + track.artist })
                    Destination.MOVIES -> PlaceholderPage("Filmes", "Catálogo TMDb, detalhes, fontes e leitor nativo.")
                    Destination.SERIES -> PlaceholderPage("Séries", "Temporadas, episódios, progresso e reprodução.")
                    Destination.TV -> PlaceholderPage("TV e Rádio", "Canais e estações de rádio com navegação por comando.")
                    Destination.SETTINGS -> PlaceholderPage("Definições", "Preferências, addons e legendas.")
                }

                Spacer(Modifier.weight(1f))
                Row(
                    Modifier.fillMaxWidth().background(Color(0xFF171717), RoundedCornerShape(14.dp)).padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Seleção atual", color = Color.Gray, fontSize = 11.sp)
                        Text(nowSelected, color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    }
                    Text("KM", color = Color(0xFFE50914), fontSize = 14.sp, fontWeight = FontWeight.Black)
                }
            }
        }
    }
}

private fun selectTrack(track: MusicTrack) {
    // The catalog selection is surfaced here; full playback is connected in the next migration stage.
}

@Composable
private fun NavigationItem(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    focusRequester: FocusRequester
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    Row(
        Modifier.fillMaxWidth()
            .background(if (selected) Color(0xFF351014) else Color.Transparent, shape)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .focusRequester(focusRequester)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick).focusable()
            .padding(horizontal = 14.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(if (selected) "●" else "○", color = if (selected) Color(0xFFE50914) else Color.Gray, fontSize = 12.sp)
        Spacer(Modifier.width(12.dp))
        Text(label, color = if (selected || focused) Color.White else Color(0xFFBDBDBD),
            fontSize = 15.sp, fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium)
    }
}

@Composable
private fun PlaceholderPage(title: String, description: String) {
    Column(
        Modifier.fillMaxWidth().background(Color(0xFF151515), RoundedCornerShape(16.dp)).padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(title, color = Color.White, fontSize = 23.sp, fontWeight = FontWeight.Bold)
        Text(description, color = Color.LightGray, fontSize = 15.sp)
        Text("Migração nativa em curso — os serviços KM serão ligados nesta fase.", color = Color.Gray, fontSize = 12.sp)
    }
}
