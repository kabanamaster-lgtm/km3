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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tv.km.nativeapp.music.MusicScreen
import tv.km.nativeapp.music.MusicSection
import tv.km.nativeapp.music.MusicTrack

private enum class Destination(val label: String, val group: String) {
    HOME("Início", "DESCOBRIR"),
    MUSIC("Música", "DESCOBRIR"),
    SEARCH("Pesquisar", "DESCOBRIR"),
    LIBRARY("Biblioteca", "A TUA COLEÇÃO"),
    MOVIES("Filmes", "ENTRETENIMENTO"),
    SERIES("Séries", "ENTRETENIMENTO"),
    TV("TV e Rádio", "ENTRETENIMENTO"),
    SETTINGS("Definições", "SISTEMA")
}

@Composable
fun KMNativeApp() {
    var destination by remember { mutableStateOf(Destination.HOME) }
    var nowSelected by remember { mutableStateOf("Nenhuma música selecionada") }
    val configuration = LocalConfiguration.current
    val isLargeLandscape = configuration.screenWidthDp >= 900
    val sideWidth = if (isLargeLandscape) 224.dp else 176.dp
    val pagePadding = if (isLargeLandscape) 30.dp else 18.dp
    val focusRequesters = remember { Destination.entries.associateWith { FocusRequester() } }

    LaunchedEffect(Unit) { focusRequesters.getValue(Destination.HOME).requestFocus() }
    BackHandler(enabled = destination != Destination.HOME) { destination = Destination.HOME }

    Surface(Modifier.fillMaxSize(), color = Color(0xFF080808)) {
        Row(
            Modifier.fillMaxSize().padding(horizontal = pagePadding, vertical = pagePadding),
            horizontalArrangement = Arrangement.spacedBy(if (isLargeLandscape) 26.dp else 16.dp)
        ) {
            Column(
                Modifier.width(sideWidth).fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Box(
                    Modifier.size(58.dp)
                        .background(Color(0xFF101010), RoundedCornerShape(19.dp))
                        .border(1.dp, Color(0xFF3A3A3A), RoundedCornerShape(19.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    Text("KM", color = Color.White, fontSize = 25.sp, fontWeight = FontWeight.Black)
                    Box(
                        Modifier.align(Alignment.BottomEnd).padding(7.dp).size(7.dp)
                            .background(Color(0xFFE50914), RoundedCornerShape(50))
                    )
                }
                Text("KM ENTERTAINMENT", color = Color.Gray, fontSize = 9.sp, letterSpacing = 1.5.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.padding(top = 5.dp))

                Destination.entries.groupBy { it.group }.forEach { (group, destinations) ->
                    Text(
                        group,
                        modifier = Modifier.padding(start = 9.dp, top = 13.dp, bottom = 4.dp),
                        color = Color(0xFF858585),
                        fontSize = 9.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 1.4.sp
                    )
                    destinations.forEach { item ->
                        NavigationItem(
                            label = item.label,
                            selected = destination == item,
                            focusRequester = focusRequesters.getValue(item),
                            touchFriendly = !isLargeLandscape,
                            onClick = { destination = item }
                        )
                    }
                }
            }

            Column(
                Modifier.weight(1f).fillMaxHeight(),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(destination.label, color = Color.White, fontSize = 29.sp, fontWeight = FontWeight.Bold)
                        Box(Modifier.width(38.dp).heightIn(min = 3.dp).background(Color(0xFFE50914), RoundedCornerShape(4.dp)))
                    }
                    Spacer(Modifier.weight(1f))
                    Text(
                        if (isLargeLandscape) "KM  /  TV" else "KM  /  TABLET",
                        color = Color(0xFF9A9A9A),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }

                when (destination) {
                    Destination.HOME, Destination.MUSIC ->
                        MusicScreen(MusicSection.HOME) { track -> nowSelected = "${track.title} — ${track.artist}" }
                    Destination.SEARCH ->
                        MusicScreen(MusicSection.SEARCH) { track -> nowSelected = "${track.title} — ${track.artist}" }
                    Destination.LIBRARY ->
                        MusicScreen(MusicSection.LIBRARY) { track -> nowSelected = "${track.title} — ${track.artist}" }
                    Destination.MOVIES -> PlaceholderPage("Filmes", "Catálogo, detalhes, fontes, legendas e leitor.")
                    Destination.SERIES -> PlaceholderPage("Séries", "Temporadas, episódios, progresso e reprodução.")
                    Destination.TV -> PlaceholderPage("TV e Rádio", "Canais e estações de rádio com navegação por comando ou toque.")
                    Destination.SETTINGS -> PlaceholderPage("Definições", "Preferências, addons, legendas e comportamento da aplicação.")
                }

                Spacer(Modifier.weight(1f))
                Row(
                    Modifier.fillMaxWidth()
                        .background(Color(0xFF171717), RoundedCornerShape(14.dp))
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(Modifier.weight(1f)) {
                        Text("Seleção atual", color = Color.Gray, fontSize = 11.sp)
                        Text(
                            nowSelected,
                            color = Color.White,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1
                        )
                    }
                    Box(
                        Modifier.size(34.dp).background(Color(0xFF101010), RoundedCornerShape(11.dp))
                            .border(1.dp, Color(0xFF484848), RoundedCornerShape(11.dp)),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("KM", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Black)
                    }
                }
            }
        }
    }
}

@Composable
private fun NavigationItem(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    focusRequester: FocusRequester,
    touchFriendly: Boolean
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    Row(
        Modifier.fillMaxWidth()
            .heightIn(min = if (touchFriendly) 54.dp else 48.dp)
            .background(if (selected) Color(0xFF351014) else Color.Transparent, shape)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .focusRequester(focusRequester)
            .onFocusChanged { focused = it.isFocused }
            .semantics {
                contentDescription = label
                role = Role.Button
            }
            .clickable(onClick = onClick)
            .focusable()
            .padding(horizontal = 13.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            if (selected) "●" else "○",
            color = if (selected) Color(0xFFE50914) else Color.Gray,
            fontSize = 12.sp
        )
        Spacer(Modifier.width(10.dp))
        Text(
            label,
            color = if (selected || focused) Color.White else Color(0xFFBDBDBD),
            fontSize = 14.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium
        )
    }
}

@Composable
private fun PlaceholderPage(title: String, description: String) {
    Column(
        Modifier.fillMaxWidth()
            .background(Color(0xFF151515), RoundedCornerShape(16.dp))
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(title, color = Color.White, fontSize = 23.sp, fontWeight = FontWeight.Bold)
        Text(description, color = Color.LightGray, fontSize = 15.sp)
        Text(
            "Migração nativa em curso — os serviços KM serão ligados nesta fase.",
            color = Color.Gray,
            fontSize = 12.sp
        )
    }
}
