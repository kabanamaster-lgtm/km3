package tv.km.nativeapp.extensions

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tv.km.nativeapp.media.TorrentPlaybackController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private val extensionRed = Color(0xFFE50914)
private val extensionPanel = Color(0xFF171717)

@Composable
fun ExtensionScreen() {
    val context = LocalContext.current
    val repository = remember(context) { ExtensionRepository(context) }
    val addonRepository = remember(repository) { StremioAddonRepository(repository) }
    val coroutineScope = rememberCoroutineScope()
    var addonAddress by remember { mutableStateOf("") }
    var addonInstallStatus by remember { mutableStateOf<String?>(null) }
    var installingAddon by remember { mutableStateOf(false) }
    var revision by remember { mutableIntStateOf(0) }
    val torrentPreferences = remember(context) {
        context.getSharedPreferences("km_torrent_settings", android.content.Context.MODE_PRIVATE)
    }
    var p2pEnabled by remember {
        mutableStateOf(torrentPreferences.getBoolean("p2p_enabled", false))
    }
    val p2pFocusRequester = remember { FocusRequester() }
    LaunchedEffect(Unit) { p2pFocusRequester.requestFocus() }
    val entries = remember(revision, repository) { repository.entries() }
    val kmPlugins = entries.filter { it.type == ExtensionType.KM_PLUGIN }
    val stremioAddons = entries.filter { it.type == ExtensionType.STREMIO_ADDON }

    LazyColumn(
        Modifier.fillMaxSize(),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Column(
                Modifier.fillMaxWidth().background(extensionPanel, RoundedCornerShape(14.dp)).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text("Integrações pré-instaladas", color = Color.White, fontSize = 19.sp, fontWeight = FontWeight.Bold)
                Text(
                    "As integrações vêm incluídas na KM. Podes ativar ou desativar individualmente as extensões opcionais. A permissão P2P é independente dos addons: podes mantê-los instalados e impedir ligações torrent. Os serviços essenciais e as legendas OpenSubtitles permanecem protegidos.",
                    color = Color.LightGray, fontSize = 13.sp
                )
            }
        }
        item {
            Column(
                Modifier.fillMaxWidth().background(extensionPanel, RoundedCornerShape(13.dp)).padding(15.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text("Reprodução P2P / Torrents", color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                        Text(
                            if (p2pEnabled) "Ativo — as fontes torrent selecionadas podem ligar-se a outros pares e também enviar partes enquanto a ligação estiver ativa."
                            else "Desligado — nenhuma fonte torrent será iniciada até autorizares esta opção.",
                            color = Color.LightGray, fontSize = 12.sp
                        )
                    }
                    var p2pSwitchFocused by remember { mutableStateOf(false) }
                    Switch(
                        checked = p2pEnabled,
                        onCheckedChange = { enabled ->
                            torrentPreferences.edit().putBoolean("p2p_enabled", enabled).apply()
                            p2pEnabled = enabled
                            if (!enabled) TorrentPlaybackController.stopAndPauseSession()
                        },
                        modifier = Modifier.focusRequester(p2pFocusRequester)
                            .onFocusChanged { p2pSwitchFocused = it.isFocused }
                            .then(if (p2pSwitchFocused) Modifier.border(2.dp, Color.White, CircleShape) else Modifier)
                    )
                }
                Text(
                    "Ao desligar, a reprodução ativa é parada e a sessão de rede BitTorrent é colocada em pausa, incluindo a atividade DHT. Voltar a ligar só retoma a rede quando selecionares uma nova fonte.",
                    color = Color.Gray, fontSize = 10.sp
                )
            }
        }
        item { SectionTitle("SERVIÇOS KM") }
        items(kmPlugins, key = { it.id }) { entry ->
            ExtensionCard(entry, onToggle = { enabled ->
                repository.setEnabled(entry.id, enabled)
                revision++
            })
        }
        item { SectionTitle("ADDONS STREMIO") }
        item {
            Column(
                Modifier.fillMaxWidth().background(extensionPanel, RoundedCornerShape(13.dp)).padding(15.dp),
                verticalArrangement = Arrangement.spacedBy(9.dp)
            ) {
                Text("Instalar addon Stremio", color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    "Introduz o endereço HTTPS do addon ou do seu manifest.json. A KM verifica o manifest antes de o guardar.",
                    color = Color.LightGray, fontSize = 12.sp
                )
                OutlinedTextField(
                    value = addonAddress,
                    onValueChange = { addonAddress = it; addonInstallStatus = null },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    label = { Text("https://...") }
                )
                Button(
                    onClick = {
                        if (!installingAddon) {
                            installingAddon = true
                            addonInstallStatus = "A validar manifest…"
                            coroutineScope.launch {
                                try {
                                    val installed = addonRepository.installCustomAddon(addonAddress)
                                    addonAddress = ""
                                    addonInstallStatus = "Addon ${installed.name} instalado."
                                    revision++
                                } catch (cancelled: CancellationException) {
                                    throw cancelled
                                } catch (error: Exception) {
                                    addonInstallStatus = error.message ?: "Não foi possível instalar o addon."
                                } finally {
                                    installingAddon = false
                                }
                            }
                        }
                    },
                    enabled = addonAddress.isNotBlank() && !installingAddon
                ) {
                    Text(if (installingAddon) "A VALIDAR…" else "INSTALAR ADDON")
                }
                addonInstallStatus?.let { Text(it, color = Color.LightGray, fontSize = 11.sp) }
            }
        }
        items(stremioAddons, key = { it.id }) { entry ->
            ExtensionCard(
                entry,
                onToggle = { enabled ->
                    repository.setEnabled(entry.id, enabled)
                    revision++
                },
                onRemove = if (entry.id.startsWith("custom_")) {
                    {
                        repository.removeCustomAddon(entry.id)
                        revision++
                    }
                } else null
            )
        }
        item {
            Text(
                "Nota: as integrações e os adaptadores estão incluídos no código. Isso não garante que cada servidor externo esteja disponível ou que todas as fontes funcionem; depende da resposta do addon, das permissões P2P e da compatibilidade da stream. A pesquisa de legendas está integrada, mas continua pendente a validação em Android TV e tablet reais.",
                color = Color.Gray, fontSize = 11.sp, modifier = Modifier.padding(vertical = 8.dp)
            )
        }
    }
}

@Composable
private fun SectionTitle(value: String) {
    Text(value, color = Color(0xFF999999), fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.4.sp)
}

@Composable
private fun ExtensionCard(entry: ExtensionEntry, onToggle: (Boolean) -> Unit, onRemove: (() -> Unit)? = null) {
    val enabled = entry.enabledByDefault
    Card(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(13.dp),
        colors = CardDefaults.cardColors(containerColor = extensionPanel)
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 15.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(entry.name, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        if (entry.locked) "INTEGRADO" else if (enabled) "ATIVO" else "DESLIGADO",
                        color = if (entry.locked) extensionRed else if (enabled) Color(0xFF7CCB91) else Color.Gray,
                        fontSize = 9.sp, fontWeight = FontWeight.Bold
                    )
                }
                Text(entry.description, color = Color.LightGray, fontSize = 12.sp)
                Text(entry.status, color = Color.Gray, fontSize = 10.sp)
                entry.endpoint?.let { Text(it, color = Color(0xFF858585), fontSize = 9.sp) }
            }
            if (entry.locked) {
                Text("FIXO", color = Color.Gray, fontSize = 9.sp, fontWeight = FontWeight.Bold)
            } else {
                var switchFocused by remember(entry.id) { mutableStateOf(false) }
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Switch(
                        checked = enabled,
                        onCheckedChange = onToggle,
                        modifier = Modifier.onFocusChanged { switchFocused = it.isFocused }
                            .then(if (switchFocused) Modifier.border(2.dp, Color.White, CircleShape) else Modifier)
                    )
                    if (onRemove != null) {
                        Button(onClick = onRemove) { Text("REMOVER", fontSize = 9.sp) }
                    }
                }
            }
        }
    }
}
