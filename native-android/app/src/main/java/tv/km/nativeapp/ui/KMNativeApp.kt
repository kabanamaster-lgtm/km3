package tv.km.nativeapp.ui

import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.ui.focus.focusProperties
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
import tv.km.nativeapp.media.MediaKind
import tv.km.nativeapp.media.MediaScreen
import tv.km.nativeapp.tv.TvRadioScreen
import tv.km.nativeapp.extensions.ExtensionScreen

private enum class Destination(val label: String) {
    MUSIC("Música"),
    SEARCH("Pesquisar"),
    LIBRARY("Biblioteca"),
    MOVIES("Filmes"),
    SERIES("Séries"),
    TV("TV e Rádio"),
    SETTINGS("Definições")
}

@Composable
fun KMNativeApp() {
    var destination by remember { mutableStateOf(Destination.MUSIC) }
    var nowSelected by remember { mutableStateOf("Nenhuma música selecionada") }
    val configuration = LocalConfiguration.current
    val isTelevision = (configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) == Configuration.UI_MODE_TYPE_TELEVISION
    val isLargeLandscape = configuration.screenWidthDp >= 900
    val pagePadding = if (isLargeLandscape) 30.dp else 18.dp
    val focusRequesters = remember { Destination.entries.associateWith { FocusRequester() } }
    val primaryDestinations = listOf(
        Destination.MUSIC,
        Destination.LIBRARY,
        Destination.MOVIES,
        Destination.SERIES,
        Destination.TV
    )

    LaunchedEffect(Unit) { focusRequesters.getValue(Destination.MUSIC).requestFocus() }
    BackHandler(enabled = destination != Destination.MUSIC) { destination = Destination.MUSIC }

    Surface(Modifier.fillMaxSize(), color = Color(0xFF080808)) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = pagePadding, vertical = if (isLargeLandscape) 20.dp else 14.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 66.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                KMLogo()
                Row(
                    Modifier.weight(1f).horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    primaryDestinations.forEachIndexed { index, item ->
                        TopNavigationItem(
                            label = item.label,
                            selected = destination == item,
                            focusRequester = focusRequesters.getValue(item),
                            previousFocusRequester = primaryDestinations.getOrNull(index - 1)?.let(focusRequesters::getValue),
                            nextFocusRequester = primaryDestinations.getOrNull(index + 1)?.let(focusRequesters::getValue)
                                ?: focusRequesters.getValue(Destination.SEARCH),
                            onClick = { destination = item }
                        )
                    }
                }
                TopNavigationItem(
                    label = "Pesquisar",
                    selected = destination == Destination.SEARCH,
                    focusRequester = focusRequesters.getValue(Destination.SEARCH),
                    previousFocusRequester = focusRequesters.getValue(Destination.TV),
                    nextFocusRequester = focusRequesters.getValue(Destination.SETTINGS),
                    onClick = { destination = Destination.SEARCH },
                    compact = true
                )
                TopNavigationItem(
                    label = "Definições",
                    selected = destination == Destination.SETTINGS,
                    focusRequester = focusRequesters.getValue(Destination.SETTINGS),
                    previousFocusRequester = focusRequesters.getValue(Destination.SEARCH),
                    onClick = { destination = Destination.SETTINGS },
                    compact = true
                )
            }

            Box(
                Modifier.fillMaxWidth().height(1.dp)
                    .background(Color(0xFF292929))
            )

            Row(
                Modifier.weight(1f).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(if (isLargeLandscape) 26.dp else 16.dp)
            ) {
                Column(
                    Modifier.weight(1f).fillMaxHeight(),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(destination.label, color = Color.White, fontSize = 29.sp, fontWeight = FontWeight.Bold)
                            Box(
                                Modifier.width(38.dp).height(3.dp)
                                    .background(Color(0xFFE50914), RoundedCornerShape(4.dp))
                            )
                        }
                        Spacer(Modifier.weight(1f))
                        Text(
                            if (isTelevision) "KM  /  ANDROID TV" else "KM  /  TABLET",
                            color = Color(0xFF9A9A9A),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }

                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        when (destination) {
                            Destination.MUSIC ->
                                MusicScreen(MusicSection.HOME) { track -> nowSelected = "${track.title} — ${track.artist}" }
                            Destination.SEARCH ->
                                MusicScreen(MusicSection.SEARCH) { track -> nowSelected = "${track.title} — ${track.artist}" }
                            Destination.LIBRARY ->
                                MusicScreen(MusicSection.LIBRARY) { track -> nowSelected = "${track.title} — ${track.artist}" }
                            Destination.MOVIES -> MediaScreen(MediaKind.MOVIE)
                            Destination.SERIES -> MediaScreen(MediaKind.SERIES)
                            Destination.TV -> TvRadioScreen()
                            Destination.SETTINGS -> ExtensionScreen()
                        }
                    }
                }
            }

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

@Composable
private fun KMLogo() {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(9.dp)
    ) {
        Box(
            Modifier.size(48.dp)
                .background(Color(0xFF101010), RoundedCornerShape(16.dp))
                .border(1.dp, Color(0xFF3A3A3A), RoundedCornerShape(16.dp)),
            contentAlignment = Alignment.Center
        ) {
            Text("KM", color = Color.White, fontSize = 21.sp, fontWeight = FontWeight.Black)
            Box(
                Modifier.align(Alignment.BottomEnd).padding(5.dp).size(6.dp)
                    .background(Color(0xFFE50914), RoundedCornerShape(50))
            )
        }
        if (LocalConfiguration.current.screenWidthDp >= 900) {
            Text("KM", color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Black, letterSpacing = 1.sp)
        }
    }
}

@Composable
private fun TopNavigationItem(
    label: String,
    selected: Boolean,
    focusRequester: FocusRequester,
    previousFocusRequester: FocusRequester? = null,
    nextFocusRequester: FocusRequester? = null,
    onClick: () -> Unit,
    compact: Boolean = false
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    Row(
        Modifier
            .widthIn(min = if (compact) 82.dp else 76.dp)
            .heightIn(min = 50.dp)
            .background(if (selected) Color(0xFF351014) else Color.Transparent, shape)
            .then(if (focused) Modifier.border(2.dp, Color.White, shape) else Modifier)
            .focusRequester(focusRequester)
            .focusProperties {
                previousFocusRequester?.let { left = it }
                nextFocusRequester?.let { right = it }
            }
            .onFocusChanged { focused = it.isFocused }
            .semantics {
                contentDescription = label
                role = Role.Button
            }
            .clickable(onClick = onClick)
            .focusable()
            .padding(horizontal = if (compact) 11.dp else 13.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center
    ) {
        Text(
            label,
            color = if (selected || focused) Color.White else Color(0xFFBDBDBD),
            fontSize = if (compact) 12.sp else 13.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            maxLines = 1
        )
    }
}
