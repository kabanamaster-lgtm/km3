package tv.km.nativeapp.media

import android.app.Activity
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.content.Intent
import android.net.Uri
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
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.github.se_bastiaan.torrentstream.Torrent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.extensions.ExtensionRepository
import tv.km.nativeapp.extensions.StremioAddonRepository
import tv.km.nativeapp.extensions.AddonStreamResult
import tv.km.nativeapp.extensions.StremioStreamCandidate
import tv.km.nativeapp.extensions.OpenSubtitlesRepository
import tv.km.nativeapp.extensions.OpenSubtitleMatch

private val mediaRed = Color(0xFFE50935)
private val mediaBlack = Color(0xFF080808)
private val mediaPanel = Color(0xFF151515)

private fun addonDisplayPriority(id: String): Int = when (id) {
    "hdhub" -> 0
    "torrentio" -> 1
    else -> 2
}

@Composable
fun MediaScreen(kind: MediaKind) {
    val context = LocalContext.current
    val repository = remember(context) { TmdbRepository(context) }
    val addonRepository = remember(context) { StremioAddonRepository(ExtensionRepository(context)) }
    val subtitlesRepository = remember { OpenSubtitlesRepository() }
    val scope = rememberCoroutineScope()
    val isSeries = kind == MediaKind.SERIES
    val categories = if (isSeries) listOf("Em destaque", "Mais populares", "Mais bem classificados", "A ver agora", "Netflix", "Max", "Prime Video", "Disney+", "Apple TV+", "SkyShowtime", "Filmin")
        else listOf("Em destaque", "A estrear", "A ver agora", "Mais populares", "Mais bem classificados", "Netflix", "Max", "Prime Video", "Disney+", "Apple TV+", "SkyShowtime", "Filmin")
    var selectedCategory by remember { mutableStateOf(categories.first()) }
    var rows by remember { mutableStateOf<List<MediaItem>>(emptyList()) }
    var catalogShelves by remember { mutableStateOf<Map<String, List<MediaItem>>>(emptyMap()) }
    var selected by remember { mutableStateOf<MediaItem?>(null) }
    var detail by remember { mutableStateOf<org.json.JSONObject?>(null) }
    var seasons by remember { mutableStateOf<List<MediaSeason>>(emptyList()) }
    var selectedSeason by remember { mutableStateOf<Int?>(null) }
    var episodes by remember { mutableStateOf<List<MediaEpisode>>(emptyList()) }
    var selectedEpisode by remember { mutableStateOf<MediaEpisode?>(null) }
    var sourceResults by remember { mutableStateOf<List<AddonStreamResult>>(emptyList()) }
    var sourceRequestId by remember { mutableStateOf("") }
    var playingCandidate by remember { mutableStateOf<StremioStreamCandidate?>(null) }
    val isPlayerOpen = playingCandidate != null
    val sourceFocusRequester = remember { FocusRequester() }
    var playerWasOpen by remember { mutableStateOf(false) }
    LaunchedEffect(isPlayerOpen, selected?.id) {
        if (isPlayerOpen) {
            playerWasOpen = true
        } else if (playerWasOpen && selected != null) {
            // Wait for the detail screen to be composed again before restoring DPAD focus.
            delay(80)
            sourceFocusRequester.requestFocus()
            playerWasOpen = false
        }
    }
    val isTelevision = remember(context) {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            (context.resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK) ==
            Configuration.UI_MODE_TYPE_TELEVISION
    }
    val isTablet = remember(context) {
        context.resources.configuration.smallestScreenWidthDp >= 600
    }
    androidx.compose.runtime.DisposableEffect(isPlayerOpen, isTelevision, isTablet) {
        val activity = context as? Activity
        val previousOrientation = activity?.requestedOrientation
        // KM targets Android TV and landscape tablets. Phones are not forced
        // into landscape, and Android TV keeps the orientation chosen by the device.
        if (isPlayerOpen && !isTelevision && isTablet) {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        }
        onDispose {
            if (isPlayerOpen && !isTelevision && isTablet && previousOrientation != null) {
                activity?.requestedOrientation = previousOrientation
            }
        }
    }
    var torrentPlayback by remember { mutableStateOf<Pair<Torrent, Long>?>(null) }
    var torrentLoading by remember { mutableStateOf(false) }
    var torrentError by remember { mutableStateOf("") }
    var pendingTorrentCandidate by remember { mutableStateOf<StremioStreamCandidate?>(null) }
    var showTorrentConsent by remember { mutableStateOf(false) }
    var sourceLoading by remember { mutableStateOf(false) }
    var subtitleMatches by remember { mutableStateOf<List<OpenSubtitleMatch>>(emptyList()) }
    var selectedSubtitle by remember { mutableStateOf<OpenSubtitleMatch?>(null) }
    var preparedSubtitleUrl by remember { mutableStateOf<String?>(null) }
    var subtitleLoading by remember { mutableStateOf(false) }
    var subtitleRequestId by remember { mutableStateOf(0) }
    var subtitleWarning by remember { mutableStateOf("") }
    var query by remember { mutableStateOf("") }
    var queryFocused by remember { mutableStateOf(false) }
    var searching by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var token by remember { mutableStateOf(repository.credential()) }
    var tokenEditor by remember { mutableStateOf(!repository.configured()) }

    fun startTorrent(candidate: StremioStreamCandidate) {
        val p2pAllowed = context.getSharedPreferences("km_torrent_settings", android.content.Context.MODE_PRIVATE)
            .getBoolean("p2p_enabled", false)
        if (!p2pAllowed) {
            torrentError = "A reprodução P2P está desligada. Ativa-a nas Definições para iniciar esta fonte."
            torrentLoading = false
            playingCandidate = candidate
            return
        }
        playingCandidate = candidate
        torrentPlayback = null
        torrentError = ""
        torrentLoading = true
        try {
            TorrentPlaybackController.start(
                context = context,
                torrentUri = candidate.torrentUri.orEmpty(),
                preferredFileName = candidate.fileName,
                preferredFileIndex = candidate.fileIndex,
                onReady = { torrent, size ->
                    torrentPlayback = torrent to size
                    torrentLoading = false
                },
                onError = { message ->
                    torrentError = message
                    torrentLoading = false
                }
            )
        } catch (failure: Exception) {
            torrentError = failure.message ?: "Não foi possível iniciar esta fonte torrent."
            torrentLoading = false
        }
    }

    LaunchedEffect(torrentLoading, playingCandidate) {
        if (torrentLoading && playingCandidate != null) {
            delay(20_000)
            if (torrentLoading && playingCandidate != null) {
                TorrentPlaybackController.stop()
                torrentLoading = false
                torrentError = "A fonte torrent não ficou pronta em 20 segundos. Escolhe outra fonte ou tenta novamente."
            }
        }
    }

    fun loadCategory(category: String) {
        error = ""
        selectedCategory = category
        selected = null
        loading = true
        scope.launch {
            runCatchingNonCancellation { repository.catalogue(kind, category) }
                .onSuccess {
                    rows = it
                    catalogShelves = catalogShelves + (category to it)
                }
                .onFailure { error = it.message ?: "Não foi possível carregar o catálogo." }
            loading = false
        }
    }

    fun loadHomeCatalog() {
        if (!repository.configured() || catalogShelves.isNotEmpty()) return
        loading = true
        error = ""
        scope.launch {
            val semaphore = Semaphore(3)
            coroutineScope {
                categories.map { category ->
                    async {
                        semaphore.withPermit {
                            runCatchingNonCancellation { repository.catalogue(kind, category) }
                                .onSuccess { result ->
                                    if (result.isNotEmpty()) {
                                        catalogShelves = catalogShelves + (category to result)
                                    }
                                }
                                .onFailure { failure ->
                                    if (error.isBlank()) error = failure.message ?: "Não foi possível carregar uma categoria."
                                }
                        }
                    }
                }.awaitAll()
            }
            loading = false
        }
    }

    fun openItem(item: MediaItem) {
        error = ""
        sourceRequestId = ""
        sourceLoading = false
        subtitleRequestId += 1
        subtitleLoading = false
        playingCandidate = null
        selected = item
        selectedEpisode = null
        sourceResults = emptyList()
        subtitleMatches = emptyList()
        selectedSubtitle = null
        preparedSubtitleUrl = null
        subtitleWarning = ""
        detail = null
        selectedSeason = null
        episodes = emptyList()
        seasons = emptyList()
        loading = true
        scope.launch {
            runCatchingNonCancellation { repository.details(item) }
                .onSuccess { detail = it }
                .onFailure { error = it.message ?: "Falha ao carregar detalhes." }
            if (item.kind == MediaKind.SERIES) {
                runCatchingNonCancellation { repository.seasons(item.id) }.onSuccess { seasons = it }
            }
            loading = false
        }
    }

    fun prepareSubtitle(match: OpenSubtitleMatch) {
        val requestId = subtitleRequestId
        selectedSubtitle = match
        preparedSubtitleUrl = null
        subtitleLoading = true
        scope.launch {
            val result = runCatchingNonCancellation {
                subtitlesRepository.downloadForPlayback(match, context.cacheDir)
            }
            if (subtitleRequestId == requestId && selectedSubtitle?.id == match.id) {
                result.onSuccess { file ->
                    preparedSubtitleUrl = file.toURI().toString()
                    error = ""
                }.onFailure { failure ->
                    preparedSubtitleUrl = null
                    error = failure.message ?: "Não foi possível preparar esta legenda."
                }
                subtitleLoading = false
            }
        }
    }

    fun lookupSubtitles(candidate: StremioStreamCandidate?) {
        val selectedMedia = selected ?: return
        val imdbId = detail?.optJSONObject("external_ids")?.optString("imdb_id")
            ?.takeIf { !it.isNullOrBlank() && it != "null" } ?: run {
                error = "Não foi possível obter o ID IMDb para pesquisar legendas."
                return
            }
        if (isSeries && selectedEpisode == null) {
            error = "Seleciona primeiro o episódio para procurar legendas."
            return
        }
        val requestId = subtitleRequestId + 1
        subtitleRequestId = requestId
        val requestedEpisodeId = selectedEpisode?.id
        val subtitleId = if (isSeries) "$imdbId:$selectedSeason:${selectedEpisode?.number}" else imdbId
        val directUrl = candidate?.takeIf { it.directlyPlayable }?.url
        val filename = candidate?.fileName?.substringAfterLast('/')?.substringAfterLast('\\')
            ?.takeIf { it.isNotBlank() }
        subtitleMatches = emptyList()
        selectedSubtitle = null
        subtitleWarning = ""
        error = ""
        subtitleLoading = true
        scope.launch {
            val result = runCatchingNonCancellation {
                subtitlesRepository.search(if (isSeries) "series" else "movie", subtitleId, directUrl, filename)
            }
            val stillCurrent = subtitleRequestId == requestId &&
                selected?.id == selectedMedia.id && selectedEpisode?.id == requestedEpisodeId
            if (stillCurrent) {
                result.onSuccess {
                    subtitleMatches = it.subtitles
                    subtitleWarning = it.warning.orEmpty()
                    // Automatically select only Portuguese subtitles, in the requested order.
                    // English/other languages remain visible for manual choice and are never
                    // silently enabled when PT-PT/PT-BR are unavailable.
                    val preferred = it.subtitles.firstOrNull {
                        it.language == tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_PORTUGAL
                    } ?: it.subtitles.firstOrNull {
                        it.language == tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_BRAZIL
                    }
                    if (preferred != null) {
                        prepareSubtitle(preferred)
                    } else {
                        error = if (it.subtitles.isEmpty()) {
                            "O OpenSubtitles não devolveu legendas para este título/episódio."
                        } else {
                            "Não foram encontradas legendas PT-PT nem PT-BR. Escolhe manualmente uma das alternativas disponíveis."
                        }
                        subtitleLoading = false
                    }
                }.onFailure {
                    error = it.message ?: "Falha na pesquisa OpenSubtitles."
                    subtitleLoading = false
                }
            }
        }
    }

    fun back() {
        when {
            playingCandidate != null -> {
                TorrentPlaybackController.stop()
                playingCandidate = null
                torrentPlayback = null
                torrentLoading = false
                torrentError = ""
            }
            selectedSeason != null -> {
                selectedSeason = null
                selectedEpisode = null
                episodes = emptyList()
                sourceRequestId = ""
                sourceLoading = false
                subtitleRequestId += 1
                subtitleLoading = false
                subtitleMatches = emptyList()
                selectedSubtitle = null
                subtitleWarning = ""
                sourceResults = emptyList()
            }
            selected != null -> {
                sourceRequestId = ""
                sourceLoading = false
                subtitleRequestId += 1
                subtitleLoading = false
                selected = null
                detail = null
                selectedEpisode = null
                sourceResults = emptyList()
                subtitleMatches = emptyList()
                selectedSubtitle = null
            }
            searching -> { searching = false; query = ""; loadCategory(selectedCategory) }
        }
    }
    BackHandler(enabled = selected != null || searching) { back() }

    LaunchedEffect(kind, repository.configured()) {
        if (repository.configured() && selected == null && !searching) loadCategory(selectedCategory)
    }

    Column(Modifier.fillMaxSize().background(mediaBlack), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(if (isSeries) "SÉRIES" else "FILMES", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Black, letterSpacing = 2.sp)
            Box(Modifier.width(3.dp).height(18.dp).background(mediaRed, RoundedCornerShape(4.dp)))
            BasicTextField(
                value = query,
                onValueChange = { query = it },
                singleLine = true,
                textStyle = androidx.compose.ui.text.TextStyle(color = Color.White, fontSize = 14.sp),
                modifier = Modifier.weight(1f)
                    .onFocusChanged { queryFocused = it.isFocused }
                    .then(if (queryFocused) Modifier.border(2.dp, Color.White, RoundedCornerShape(10.dp)) else Modifier)
                    .background(mediaPanel, RoundedCornerShape(10.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                decorationBox = { inner -> if (query.isEmpty()) Text("Pesquisar ${if (isSeries) "séries" else "filmes"}", color = Color.Gray, fontSize = 14.sp); inner() }
            )
            MediaAction("PESQUISAR", enabled = query.isNotBlank()) {
                error = ""
                searching = true
                selected = null
                loading = true
                scope.launch {
                    runCatchingNonCancellation { repository.search(kind, query) }
                        .onSuccess { rows = it }
                        .onFailure { error = it.message ?: "Erro na pesquisa." }
                    loading = false
                }
            }
        }

        if (!repository.configured() || tokenEditor) {
            Column(Modifier.fillMaxWidth().background(mediaPanel, RoundedCornerShape(14.dp)).padding(18.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
                Text("Ligar catálogo TMDb", color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                Text("Introduz o Read Access Token (API) da tua conta TMDb. Fica guardado apenas neste dispositivo.", color = Color.LightGray, fontSize = 13.sp)
                BasicTextField(value = token, onValueChange = { token = it }, singleLine = true,
                    textStyle = androidx.compose.ui.text.TextStyle(color = Color.White, fontSize = 13.sp),
                    modifier = Modifier.fillMaxWidth().background(Color(0xFF090909), RoundedCornerShape(8.dp)).padding(12.dp),
                    decorationBox = { inner -> if (token.isEmpty()) Text("Token TMDb", color = Color.Gray); inner() })
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    MediaAction("GUARDAR E LIGAR", enabled = token.isNotBlank()) {
                        repository.saveCredential(token)
                        tokenEditor = false
                        loadCategory(selectedCategory)
                    }
                    if (repository.configured()) MediaAction("CANCELAR") { tokenEditor = false }
                }
            }
        } else if (playingCandidate != null) {
            val candidate = playingCandidate!!
            val activeTorrent = torrentPlayback
            if (candidate.directlyPlayable && !candidate.url.isNullOrBlank()) {
                NativeMediaPlayerScreen(
                    url = candidate.url,
                    title = selected?.title ?: candidate.title,
                    subtitleUrl = preparedSubtitleUrl,
                    subtitleFormat = selectedSubtitle?.format,
                    subtitleLanguage = when (selectedSubtitle?.language) {
                        tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_PORTUGAL -> "pt-PT"
                        tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_BRAZIL -> "pt-BR"
                        tv.km.nativeapp.extensions.SubtitleLanguage.ENGLISH -> "en"
                        else -> "und"
                    },
                    onBack = { playingCandidate = null }
                )
            } else if (activeTorrent != null) {
                NativeMediaPlayerScreen(
                    url = "",
                    title = selected?.title ?: candidate.title,
                    subtitleUrl = preparedSubtitleUrl,
                    subtitleFormat = selectedSubtitle?.format,
                    subtitleLanguage = when (selectedSubtitle?.language) {
                        tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_PORTUGAL -> "pt-PT"
                        tv.km.nativeapp.extensions.SubtitleLanguage.PORTUGUESE_BRAZIL -> "pt-BR"
                        tv.km.nativeapp.extensions.SubtitleLanguage.ENGLISH -> "en"
                        else -> "und"
                    },
                    torrent = activeTorrent.first,
                    torrentFileSize = activeTorrent.second,
                    onBack = { playingCandidate = null; torrentPlayback = null }
                )
            } else {
                Column(Modifier.fillMaxSize().background(mediaBlack), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    if (torrentLoading) CircularProgressIndicator(color = mediaRed)
                    Text(if (torrentLoading) "A preparar fonte torrent…" else torrentError.ifBlank { "A preparar reprodução…" }, color = Color.White, fontSize = 14.sp)
                    val failedTorrent = playingCandidate
                    if (!torrentLoading && torrentError.isNotBlank() && failedTorrent != null) {
                        MediaAction("TENTAR NOVAMENTE") {
                            startTorrent(failedTorrent)
                        }
                    }
                    MediaAction("ESCOLHER OUTRA FONTE") {
                        TorrentPlaybackController.stop()
                        torrentLoading = false
                        torrentPlayback = null
                        torrentError = ""
                        playingCandidate = null
                    }
                }
            }
        } else if (selected != null) {
            val selectedMedia = selected!!
            val backdrop = selectedMedia.backdropUrl.ifBlank { selectedMedia.posterUrl }
            LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                item {
                    Box(Modifier.fillMaxWidth().height(220.dp).background(mediaPanel, RoundedCornerShape(16.dp))) {
                        if (backdrop.isNotBlank()) AsyncImage(model = backdrop, contentDescription = selectedMedia.title, modifier = Modifier.fillMaxSize())
                        Column(Modifier.align(Alignment.BottomStart).fillMaxWidth().background(Color(0xCC080808)).padding(18.dp)) {
                            Text(selectedMedia.title, color = Color.White, fontSize = 25.sp, fontWeight = FontWeight.Bold)
                            Text("${selectedMedia.year}  •  ★ ${"%.1f".format(selectedMedia.rating)}", color = Color.LightGray, fontSize = 13.sp)
                        }
                    }
                    Text(detail?.optString("overview").orEmpty().ifBlank { selectedMedia.overview.ifBlank { "Sinopse indisponível." } }, color = Color(0xFFCCCCCC), fontSize = 14.sp)
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        MediaAction("VOLTAR") { back() }
                        MediaAction("VER TRAILER") {
                            scope.launch {
                                val key = runCatchingNonCancellation { repository.trailer(selectedMedia) }.getOrNull()
                                if (key != null) context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://www.youtube.com/watch?v=$key")))
                                else error = "Não foi encontrado um trailer oficial no YouTube."
                            }
                        }
                    }
                    val imdbId = detail?.optJSONObject("external_ids")?.optString("imdb_id")?.takeIf { !it.isNullOrBlank() && it != "null" }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        MediaAction(
                            "PROCURAR FONTES",
                            enabled = imdbId != null && (!isSeries || selectedEpisode != null),
                            focusRequester = sourceFocusRequester
                        ) {
                            sourceResults = emptyList()
                            sourceLoading = true
                            error = ""
                            val contentId = if (isSeries) "$imdbId:${selectedSeason}:${selectedEpisode?.number}" else imdbId!!
                            sourceRequestId = contentId
                            scope.launch {
                                val completedResults = addonRepository.findStreams(
                                    if (isSeries) "series" else "movie",
                                    contentId
                                ) { result ->
                                    if (sourceRequestId == contentId && selected?.id == selectedMedia.id) {
                                        sourceResults = (sourceResults.filterNot { it.addonId == result.addonId } + result)
                                            .sortedBy { addonDisplayPriority(it.addonId) }
                                    }
                                }
                                if (sourceRequestId == contentId && selected?.id == selectedMedia.id) {
                                    sourceResults = completedResults.sortedBy { addonDisplayPriority(it.addonId) }
                                    sourceLoading = false
                                    if (completedResults.all { it.candidates.isEmpty() }) {
                                        error = "Nenhuma fonte devolvida pelos addons ativos. Verifica a configuração e tenta novamente."
                                    }
                                }
                            }
                        }
                        if (isSeries && selectedEpisode == null) {
                            Text("Seleciona primeiro um episódio.", color = Color.Gray, fontSize = 11.sp)
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        MediaAction(
                            "PROCURAR LEGENDAS",
                            enabled = imdbId != null && (!isSeries || selectedEpisode != null)
                        ) {
                            lookupSubtitles(playingCandidate)

                        }
                    }
                    if (subtitleLoading) CircularProgressIndicator(color = mediaRed, modifier = Modifier.size(20.dp))
                    if (subtitleWarning.isNotBlank()) Text(subtitleWarning, color = Color.Gray, fontSize = 10.sp)
                    subtitleMatches.forEach { subtitle ->
                        var subtitleFocused by remember(subtitle.id) { mutableStateOf(false) }
                        Row(
                            Modifier.fillMaxWidth()
                                .onFocusChanged { subtitleFocused = it.isFocused }
                                .background(if (selectedSubtitle?.id == subtitle.id) Color(0xFF351014) else mediaPanel, RoundedCornerShape(8.dp))
                                .then(if (subtitleFocused) Modifier.border(2.dp, Color.White, RoundedCornerShape(8.dp)) else Modifier)
                                .clickable { prepareSubtitle(subtitle) }
                                .focusable()
                                .padding(10.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(Modifier.weight(1f)) {
                                Text(subtitle.language.label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                Text(subtitle.displayName + " • " + subtitle.format.uppercase(), color = Color.Gray, fontSize = 10.sp)
                            }
                            if (selectedSubtitle?.id == subtitle.id) Text("SELECIONADA", color = mediaRed, fontSize = 9.sp)
                        }
                    }
                    if (sourceLoading) CircularProgressIndicator(color = mediaRed, modifier = Modifier.size(22.dp))
                    sourceResults.forEach { result ->
                        Text(result.addonName, color = Color.White, fontWeight = FontWeight.Bold, fontSize = 13.sp)
                        result.error?.let { Text(it, color = Color(0xFFFF7B86), fontSize = 11.sp) }
                        result.candidates.forEach { candidate ->
                            Column(
                                Modifier.fillMaxWidth()
                                    .background(mediaPanel, RoundedCornerShape(9.dp))
                                    .padding(11.dp)
                            ) {
                                Text(candidate.title, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                                Text(
                                    when {
                                        !candidate.externalUrl.isNullOrBlank() -> "ABRIR SERVIÇO EXTERNO"
                                        candidate.directlyPlayable -> "REPRODUZIR FONTE DIRETA"
                                        !candidate.torrentUri.isNullOrBlank() -> "TORRENT • PREPARAR E REPRODUZIR"
                                        else -> "Fonte torrent sem magnet resolúvel"
                                    } + " • ${candidate.quality}" +
                                        if (candidate.seeders > 0) " • ${candidate.seeders} seeders" else "",
                                    color = if (candidate.directlyPlayable || !candidate.externalUrl.isNullOrBlank()) Color(0xFF8FD4A1) else Color.Gray,
                                    fontSize = 10.sp
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    MediaAction(
                                        if (!candidate.externalUrl.isNullOrBlank()) "ABRIR" else "REPRODUZIR",
                                        enabled = (candidate.directlyPlayable && candidate.url != null) ||
                                            !candidate.torrentUri.isNullOrBlank() || !candidate.externalUrl.isNullOrBlank()
                                    ) {
                                        when {
                                            !candidate.externalUrl.isNullOrBlank() -> context.startActivity(
                                                Intent(Intent.ACTION_VIEW, Uri.parse(candidate.externalUrl))
                                            )
                                            candidate.directlyPlayable && candidate.url != null -> playingCandidate = candidate
                                            else -> {
                                                val p2pEnabled = context.getSharedPreferences("km_torrent_settings", android.content.Context.MODE_PRIVATE)
                                                    .getBoolean("p2p_enabled", false)
                                                if (p2pEnabled) startTorrent(candidate) else {
                                                    pendingTorrentCandidate = candidate
                                                    showTorrentConsent = true
                                                }
                                            }
                                        }
                                    }
                                    MediaAction(
                                        "LEGENDAS DESTA FONTE",
                                        enabled = !subtitleLoading
                                    ) { lookupSubtitles(candidate) }
                                }
                            }
                        }
                    }
                    if (selectedMedia.kind == MediaKind.SERIES) {
                        Text("TEMPORADAS", color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Bold)
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            items(seasons) { season ->
                                MediaAction("T${season.number}  •  ${season.episodes} EP") {
                                    sourceRequestId = ""
                                    sourceLoading = false
                                    subtitleRequestId += 1
                                    subtitleLoading = false
                                    subtitleMatches = emptyList()
                                    selectedSubtitle = null
                                    subtitleWarning = ""
                                    selectedEpisode = null
                                    sourceResults = emptyList()
                                    selectedSeason = season.number
                                    loading = true
                                    scope.launch {
                                        runCatchingNonCancellation { repository.episodes(selectedMedia.id, season.number) }
                                            .onSuccess { episodes = it }
                                            .onFailure { error = it.message ?: "Falha ao carregar episódios." }
                                        loading = false
                                    }
                                }
                            }
                        }
                    }
                }
                if (selectedSeason != null) {
                    item { Text("TEMPORADA $selectedSeason", color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Bold) }
                    items(episodes) { episode ->
                        var episodeFocused by remember(episode.id) { mutableStateOf(false) }
                        Row(
                            Modifier.fillMaxWidth()
                                .onFocusChanged { episodeFocused = it.isFocused }
                                .background(if (selectedEpisode?.id == episode.id) Color(0xFF351014) else mediaPanel, RoundedCornerShape(10.dp))
                                .border(
                                    if (episodeFocused) 2.dp else if (selectedEpisode?.id == episode.id) 1.dp else 0.dp,
                                    if (episodeFocused) Color.White else mediaRed,
                                    RoundedCornerShape(10.dp)
                                )
                                .clickable {
                                    sourceRequestId = ""
                                    sourceLoading = false
                                    subtitleRequestId += 1
                                    subtitleLoading = false
                                    subtitleMatches = emptyList()
                                    selectedSubtitle = null
                                    subtitleWarning = ""
                                    selectedEpisode = episode
                                    sourceResults = emptyList()
                                }
                                .focusable()
                                .padding(12.dp),
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            episode.stillPath?.let { AsyncImage(model = "https://image.tmdb.org/t/p/w300$it", contentDescription = null, modifier = Modifier.size(112.dp, 64.dp)) }
                            Column(Modifier.weight(1f)) {
                                Text("${episode.number}. ${episode.name}", color = Color.White, fontWeight = FontWeight.SemiBold)
                                Text(episode.overview.ifBlank { "Sem descrição." }, color = Color.Gray, fontSize = 12.sp, maxLines = 2)
                            }
                        }
                    }
                }
            }
        } else {
            if (searching) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("RESULTADOS DA PESQUISA", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.weight(1f))
                    MediaAction("VOLTAR AO CATÁLOGO") { searching = false; query = ""; loadHomeCatalog() }
                }
                if (loading) CircularProgressIndicator(color = mediaRed, modifier = Modifier.size(28.dp))
                if (error.isNotBlank()) Text(error, color = Color(0xFFFF7B86), fontSize = 13.sp)
                if (rows.isEmpty() && !loading && error.isBlank()) Text("Não foram encontrados títulos.", color = Color.Gray)
                LazyRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    items(rows, key = { "${it.kind}:${it.id}" }) { media ->
                        MediaPoster(media) { openItem(media) }
                    }
                }
            } else {
                if (loading && catalogShelves.isEmpty()) {
                    Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(color = mediaRed)
                    }
                } else {
                    LazyColumn(
                        Modifier.weight(1f).fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(20.dp)
                    ) {
                        categories.forEach { category ->
                            val shelf = catalogShelves[category].orEmpty()
                            if (shelf.isNotEmpty()) {
                                item(key = "category-${kind.name}-$category") {
                                    Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
                                        Text(category, color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                                        LazyRow(horizontalArrangement = Arrangement.spacedBy(13.dp)) {
                                            items(shelf, key = { "${it.kind}:${it.id}" }) { media ->
                                                MediaPoster(media) { openItem(media) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if (error.isNotBlank()) Text(error, color = Color(0xFFFF7B86), fontSize = 12.sp)
            }
        }
        if (repository.configured() && selected == null) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                MediaAction("CONFIGURAR TMDb") { tokenEditor = true; token = repository.credential() }
            }
        }
    }
        if (showTorrentConsent) {
            AlertDialog(
                onDismissRequest = { showTorrentConsent = false; pendingTorrentCandidate = null },
                title = { Text("Ativar reprodução P2P?") },
                text = {
                    Text("Esta fonte usa BitTorrent. A KM irá ligar-se a outros pares para receber partes do ficheiro e poderá também enviar partes enquanto a ligação estiver ativa. O tráfego depende da tua rede. Só será ativado depois da tua autorização.")
                },
                confirmButton = {
                    TextButton(onClick = {
                        context.getSharedPreferences("km_torrent_settings", android.content.Context.MODE_PRIVATE)
                            .edit().putBoolean("p2p_enabled", true).apply()
                        showTorrentConsent = false
                        pendingTorrentCandidate?.let { startTorrent(it) }
                        pendingTorrentCandidate = null
                    }) { Text("ACEITAR E CONTINUAR") }
                },
                dismissButton = {
                    TextButton(onClick = {
                        showTorrentConsent = false
                        pendingTorrentCandidate = null
                    }) { Text("AGORA NÃO") }
                },
                containerColor = mediaPanel,
                titleContentColor = Color.White,
                textContentColor = Color.LightGray
            )
        }

}

@Composable
private fun MediaPoster(item: MediaItem, onClick: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    Column(
        Modifier.width(142.dp).onFocusChanged { focused = it.isFocused }
            .then(if (focused) Modifier.border(2.dp, Color.White, RoundedCornerShape(12.dp)) else Modifier)
            .clickable(onClick = onClick).focusable(),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        AsyncImage(model = item.posterUrl, contentDescription = item.title,
            modifier = Modifier.fillMaxWidth().height(205.dp).background(mediaPanel, RoundedCornerShape(10.dp)))
        Text(item.title, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 2)
        Text(item.year, color = Color.Gray, fontSize = 10.sp)
    }
}

@Composable
private fun MediaAction(label: String, enabled: Boolean = true, active: Boolean = false, focusRequester: FocusRequester? = null, onClick: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    Box(
        Modifier.then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .background(if (active) Color(0xFF421019) else mediaPanel, RoundedCornerShape(9.dp))
            .then(if (focused) Modifier.border(2.dp, Color.White, RoundedCornerShape(9.dp)) else Modifier)
            .clickable(enabled = enabled, onClick = onClick).focusable()
            .padding(horizontal = 13.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(label, color = if (enabled) Color.White else Color.Gray, fontSize = 11.sp, fontWeight = FontWeight.Bold)
    }
}


private suspend fun <T> runCatchingNonCancellation(block: suspend () -> T): Result<T> = try {
    Result.success(block())
} catch (cancelled: CancellationException) {
    throw cancelled
} catch (failure: Exception) {
    Result.failure(failure)
}
