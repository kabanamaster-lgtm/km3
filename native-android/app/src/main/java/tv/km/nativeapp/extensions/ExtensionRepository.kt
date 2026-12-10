package tv.km.nativeapp.extensions

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

enum class ExtensionType { KM_PLUGIN, STREMIO_ADDON }

data class ExtensionEntry(
    val id: String,
    val name: String,
    val description: String,
    val type: ExtensionType,
    val enabledByDefault: Boolean,
    val locked: Boolean = false,
    val endpoint: String? = null,
    val status: String = "Pronto a configurar"
)

class ExtensionRepository(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("km_extensions", Context.MODE_PRIVATE)

    // Bundled definitions are present in the app. A bundled entry is not necessarily active.
    private val definitions = listOf(
        ExtensionEntry(
            id = "km_tmdb", name = "TMDb", description = "Catálogo, detalhes, temporadas e metadados em português.",
            type = ExtensionType.KM_PLUGIN, enabledByDefault = true, locked = true,
            status = "Integrado — requer token TMDb"
        ),
        ExtensionEntry(
            id = "km_youtube_music", name = "YouTube Music", description = "Pesquisa, artistas, álbuns e playlists musicais.",
            type = ExtensionType.KM_PLUGIN, enabledByDefault = true, locked = true,
            status = "Integrado — resolução de streams em validação"
        ),
        ExtensionEntry(
            id = "km_lrclib", name = "LRCLIB", description = "Pesquisa de letras sincronizadas.",
            type = ExtensionType.KM_PLUGIN, enabledByDefault = true, locked = true,
            endpoint = "https://lrclib.net"
        ),
        ExtensionEntry(
            id = "km_live_tv", name = "KM TV e Rádio", description = "Lista de canais e rádios integradas na KM.",
            type = ExtensionType.KM_PLUGIN, enabledByDefault = true, locked = true,
            status = "Integrado — streams dependem da disponibilidade da origem"
        ),
        ExtensionEntry(
            id = "opensubtitles", name = "OpenSubtitles", description = "Legendas de filmes e episódios. Serviço integrado e obrigatório.",
            type = ExtensionType.KM_PLUGIN, enabledByDefault = true, locked = true,
            endpoint = "https://opensubtitles-v3.strem.io",
            status = "Integrado — pesquisa e faixa selecionada enviada ao Media3; validação em dispositivo pendente"
        ),
        ExtensionEntry(
            id = "hdhub", name = "HDHub", description = "Primeira opção de pesquisa para filmes e séries. Addon Stremio pré-instalado; reprodução P2P exige autorização.",
            type = ExtensionType.STREMIO_ADDON, enabledByDefault = true,
            endpoint = "https://hdhub.thevolecitor.qzz.io/eyJ0b3Jib3giOiJ1bnNldCIsInF1YWxpdGllcyI6IjIxNjBwLDEwODBwLDcyMHAiLCJzb3J0IjoiZGVzYyJ9/manifest.json",
            status = "Pré-instalado — endpoint recuperado da configuração anterior da KM; disponibilidade atual do servidor por validar."
        ),
        ExtensionEntry(
            id = "torrentio", name = "Torrentio", description = "Segunda opção de pesquisa para filmes e séries; alternativa ao HDHub. A reprodução P2P exige autorização.",
            type = ExtensionType.STREMIO_ADDON, enabledByDefault = true,
            endpoint = "https://torrentio.strem.fun",
            status = "Pré-instalado — consulta manifest/streams e prepara reprodução magnet via motor torrent KM; validação em dispositivo pendente. Sem serviço debrid integrado."
        ),
        ExtensionEntry(
            id = "watchhub", name = "WatchHub", description = "Addon oficial Stremio para descobrir onde filmes e séries estão disponíveis em serviços de streaming.",
            type = ExtensionType.STREMIO_ADDON, enabledByDefault = false,
            endpoint = "https://watchhub.strem.io",
            status = "Pré-instalado — listado no diretório oficial Stremio; disponibilidade e compatibilidade de reprodução a validar."
        )
    )

    private fun customEntries(): List<ExtensionEntry> {
        val stored = prefs.getString("custom_stremio_addons", "[]") ?: "[]"
        return runCatching {
            val array = JSONArray(stored)
            (0 until array.length()).mapNotNull { index ->
                val item = array.optJSONObject(index) ?: return@mapNotNull null
                val id = item.optString("id").takeIf { it.startsWith("custom_") } ?: return@mapNotNull null
                val endpoint = item.optString("endpoint").takeIf { it.startsWith("https://") } ?: return@mapNotNull null
                ExtensionEntry(
                    id = id,
                    name = item.optString("name").ifBlank { "Addon personalizado" },
                    description = "Addon Stremio instalado pelo utilizador.",
                    type = ExtensionType.STREMIO_ADDON,
                    enabledByDefault = prefs.getBoolean("enabled:$id", true),
                    endpoint = endpoint,
                    status = "Addon personalizado — manifest validado na instalação."
                )
            }
        }.getOrDefault(emptyList())
    }

    fun entries(): List<ExtensionEntry> = (definitions + customEntries()).map { entry ->
        entry.copy(enabledByDefault = prefs.getBoolean("enabled:${entry.id}", entry.enabledByDefault))
    }

    fun addCustomAddon(entry: ExtensionEntry) {
        require(entry.type == ExtensionType.STREMIO_ADDON && !entry.locked)
        require(entry.id.startsWith("custom_") && entry.endpoint?.startsWith("https://") == true)
        val updated = customEntries().filterNot { it.id == entry.id } + entry
        val array = JSONArray()
        updated.forEach { addon ->
            array.put(JSONObject().put("id", addon.id).put("name", addon.name).put("endpoint", addon.endpoint))
        }
        prefs.edit().putString("custom_stremio_addons", array.toString())
            .putBoolean("enabled:${entry.id}", true).apply()
    }

    fun removeCustomAddon(id: String) {
        if (!id.startsWith("custom_")) return
        val array = JSONArray()
        customEntries().filterNot { it.id == id }.forEach { addon ->
            array.put(JSONObject().put("id", addon.id).put("name", addon.name).put("endpoint", addon.endpoint))
        }
        prefs.edit().putString("custom_stremio_addons", array.toString()).remove("enabled:$id").apply()
    }

    fun setEnabled(id: String, enabled: Boolean) {
        val entry = entries().firstOrNull { it.id == id } ?: return
        if (entry.locked) return
        prefs.edit().putBoolean("enabled:$id", enabled).apply()
    }

    fun isEnabled(id: String): Boolean =
        entries().firstOrNull { it.id == id }?.enabledByDefault == true
}
