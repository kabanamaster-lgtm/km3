package tv.km.nativeapp.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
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
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private enum class Destination(val label: String) {
    HOME("Início"),
    MUSIC("Música"),
    SEARCH("Pesquisar"),
    LIBRARY("A tua biblioteca"),
    MOVIES("Filmes"),
    SERIES("Séries"),
    TV("TV e Rádio"),
    SETTINGS("Definições")
}

@Composable
fun KMNativeApp() {
    var destination by remember { mutableStateOf(Destination.HOME) }
    var nowPlaying by remember { mutableStateOf("Escolhe música para começar") }
    var playing by remember { mutableStateOf(false) }
    val firstNavigationFocus = remember { FocusRequester() }

    LaunchedEffect(Unit) {
        firstNavigationFocus.requestFocus()
    }

    BackHandler(enabled = destination != Destination.HOME) {
        destination = Destination.HOME
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = Color(0xFF080808)
    ) {
        Row(
            modifier = Modifier
                .fillMaxSize()
                .onPreviewKeyEvent { event ->
                    if (event.key == Key.Back) {
                        destination = Destination.HOME
                        true
                    } else false
                }
                .padding(horizontal = 34.dp, vertical = 24.dp),
            horizontalArrangement = Arrangement.spacedBy(30.dp)
        ) {
            Column(
                modifier = Modifier.width(220.dp).fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text("KM", color = Color.White, fontSize = 34.sp, fontWeight = FontWeight.Black)
                Text("ENTRETENIMENTO", color = Color.Gray, fontSize = 10.sp, letterSpacing = 2.sp)
                Spacer(Modifier.padding(top = 8.dp))
                Destination.entries.forEach { item ->
                    NavigationItem(
                        label = item.label,
                        selected = destination == item,
                        onClick = { destination = item },
                        focusRequester = if (item == Destination.HOME) firstNavigationFocus else null
                    )
                }
            }

            Column(
                modifier = Modifier.weight(1f).fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(18.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        destination.label,
                        color = Color.White,
                        fontSize = 30.sp,
                        fontWeight = FontWeight.Bold
                    )
                    Spacer(Modifier.weight(1f))
                    Text("KM  •  TV", color = Color.Gray, fontSize = 13.sp)
                }

                when (destination) {
                    Destination.HOME, Destination.MUSIC -> MusicLanding(
                        onPlay = { title -> nowPlaying = title; playing = true }
                    )
                    Destination.SEARCH -> PlaceholderPage(
                        "Pesquisa unificada",
                        "Pesquisa música, artistas, álbuns, filmes e séries."
                    )
                    Destination.LIBRARY -> PlaceholderPage(
                        "Biblioteca e favoritos",
                        "As tuas músicas, álbuns, artistas e playlists guardadas."
                    )
                    Destination.MOVIES -> PlaceholderPage("Filmes", "Catálogo e detalhes de filmes.")
                    Destination.SERIES -> PlaceholderPage("Séries", "Séries, temporadas e episódios.")
                    Destination.TV -> PlaceholderPage("TV e Rádio", "Canais e estações de rádio.")
                    Destination.SETTINGS -> PlaceholderPage("Definições", "Preferências e addons.")
                }

                Spacer(Modifier.weight(1f))
                Row(
                    modifier = Modifier.fillMaxWidth().background(Color(0xFF171717), RoundedCornerShape(14.dp)).padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(if (playing) "A reproduzir" else "Leitor KM", color = Color.Gray, fontSize = 11.sp)
                        Text(nowPlaying, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    }
                    Text(if (playing) "▶  OK" else "●  Pronto", color = Color(0xFFE50914), fontSize = 13.sp)
                }
            }
        }
    }
}

@Composable
private fun NavigationItem(label: String, selected: Boolean, onClick: () -> Unit, focusRequester: FocusRequester? = null) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(
                if (selected) Color(0xFF351014) else Color.Transparent,
                shape
            )
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .clickable(onClick = onClick)
            .focusable()
            .padding(horizontal = 14.dp, vertical = 13.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = if (selected) "●" else "○",
            color = if (selected) Color(0xFFE50914) else Color.Gray,
            fontSize = 12.sp
        )
        Spacer(Modifier.width(12.dp))
        Text(
            label,
            color = if (selected || focused) Color.White else Color(0xFFBDBDBD),
            fontSize = 15.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium
        )
    }
}

@Composable
private fun MusicLanding(onPlay: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Box(
            modifier = Modifier.fillMaxWidth().background(
                androidx.compose.ui.graphics.Brush.linearGradient(
                    listOf(Color(0xFF4A1017), Color(0xFF171717), Color(0xFF101010))
                ),
                RoundedCornerShape(18.dp)
            ).padding(26.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("A tua música, em primeiro plano", color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.Bold)
                Text("Descobre, pesquisa e continua a ouvir com navegação simples pelo comando.", color = Color(0xFFD0D0D0), fontSize = 15.sp)
                Button(onClick = { onPlay("Seleção KM") }) {
                    Text("▶   Começar a ouvir")
                }
            }
        }
        Text("Acesso rápido", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
        val items = listOf("Continuar a ouvir", "Favoritos", "Playlists", "Artistas", "Álbuns")
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(items) { title ->
                Button(
                    onClick = { onPlay(title) },
                    modifier = Modifier.fillMaxWidth(),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF1D1D1D), contentColor = Color.White)
                ) {
                    Text(title, modifier = Modifier.fillMaxWidth().padding(4.dp))
                }
            }
        }
    }
}

@Composable
private fun PlaceholderPage(title: String, description: String) {
    Column(
        modifier = Modifier.fillMaxWidth().background(Color(0xFF151515), RoundedCornerShape(16.dp)).padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(title, color = Color.White, fontSize = 23.sp, fontWeight = FontWeight.Bold)
        Text(description, color = Color.LightGray, fontSize = 15.sp)
        Text("Migração nativa em curso — os serviços existentes serão ligados nesta fase.", color = Color.Gray, fontSize = 12.sp)
    }
}
