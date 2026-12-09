package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = playlist.title,
                detailSubtitle = when (playlist.provenance) {
                    PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL -> "Playlist editorial • YouTube Music"
                    PlaylistProvenance.YOUTUBE_CHARTS -> "Chart oficial • YouTube Charts"
                    PlaylistProvenance.ARTIST_OFFICIAL -> "Playlist de artista/canal oficial"
                    PlaylistProvenance.UNVERIFIED -> "Playlist • Curadoria não verificada"
                },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
                detailLoading = true, error = null
            )
            try {
                val tracks = repository.playlistTracks(playlist.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a playlist.")
            }
        }
    }

    fun openAlbum(album: MusicAlbum) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = playlist.title,
                detailSubtitle = when (playlist.provenance) {
                    PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL -> "Playlist editorial • YouTube Music"
                    PlaylistProvenance.YOUTUBE_CHARTS -> "Chart oficial • YouTube Charts"
                    PlaylistProvenance.ARTIST_OFFICIAL -> "Playlist de artista/canal oficial"
                    PlaylistProvenance.UNVERIFIED -> "Playlist • Curadoria não verificada"
                },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
                detailLoading = true, error = null
            )
            try {
                val tracks = repository.playlistTracks(playlist.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a playlist.")
            }
        }
    }

    fun openAlbum(album: MusicAlbum) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = album.title, detailSubtitle = album.artist.ifBlank { "Álbum • ${album.trackCount} faixas" },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLoading = true, error = null
            )
            try {
                val tracks = repository.albumTracks(album.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar as faixas do álbum.")
            }
        }
    }

    fun openLyrics(track: MusicTrack) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = playlist.title,
                detailSubtitle = when (playlist.provenance) {
                    PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL -> "Playlist editorial • YouTube Music"
                    PlaylistProvenance.YOUTUBE_CHARTS -> "Chart oficial • YouTube Charts"
                    PlaylistProvenance.ARTIST_OFFICIAL -> "Playlist de artista/canal oficial"
                    PlaylistProvenance.UNVERIFIED -> "Playlist • Curadoria não verificada"
                },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
                detailLoading = true, error = null
            )
            try {
                val tracks = repository.playlistTracks(playlist.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a playlist.")
            }
        }
    }

    fun openAlbum(album: MusicAlbum) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
package tv.km.nativeapp.music

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import tv.km.nativeapp.playback.MusicPlaybackState
import tv.km.nativeapp.playback.MusicPlaybackController
import tv.km.nativeapp.playback.ResolvedMusicQueueItem

data class MusicUiState(
    val chart: List<MusicTrack> = emptyList(),
    val searchResults: List<MusicTrack> = emptyList(),
    val artistResults: List<MusicArtist> = emptyList(),
    val albumResults: List<MusicAlbum> = emptyList(),
    val playlistResults: List<MusicPlaylist> = emptyList(),
    val editorialPlaylists: List<MusicPlaylist> = emptyList(),
    val favorites: List<MusicTrack> = emptyList(),
    val detailTitle: String? = null,
    val detailSubtitle: String = "",
    val detailAlbums: List<MusicAlbum> = emptyList(),
    val detailTracks: List<MusicTrack> = emptyList(),
    val detailLyrics: List<SyncedLyricLine> = emptyList(),
    val detailLoading: Boolean = false,
    val query: String = "",
    val loading: Boolean = false,
    val error: String? = null,
    val playbackLoading: Boolean = false,
    val nowPlaying: MusicTrack? = null,
    val playbackMessage: String? = null,
    val playback: MusicPlaybackState = MusicPlaybackState()
)

class MusicViewModel(
    private val repository: MusicCatalogRepository,
    private val lyricsRepository: LrclibRepository,
    private val streamResolver: YouTubeStreamResolver,
    private val playbackController: MusicPlaybackController
) : ViewModel() {
    private val mutableState = MutableStateFlow(MusicUiState(loading = true))
    val state: StateFlow<MusicUiState> = mutableState.asStateFlow()
    private var searchJob: Job? = null
    private var queuePreparationJob: Job? = null
    private var playbackJob: Job? = null
    private var detailJob: Job? = null

    init {
        refresh()
        viewModelScope.launch {
            playbackController.state.collect { playback ->
                mutableState.value = mutableState.value.copy(playback = playback)
            }
        }
        viewModelScope.launch {
            while (true) {
                if (playbackController.state.value.queueSize > 0) {
                    playbackController.refreshPosition()
                }
                delay(1000L)
            }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val chartRequest = async { repository.portugalDiscovery() }
                val favoritesRequest = async { repository.favorites() }
                val chart = chartRequest.await()
                val favorites = favoritesRequest.await()
                // First paint must not wait for several editorial catalogue
                // searches. Render discovery and the local library immediately,
                // then fill the editorial shelf in the background.
                mutableState.value = mutableState.value.copy(
                    chart = chart, favorites = favorites, loading = false, error = null
                )
                launch {
                    // Show the last known editorial rows immediately while the
                    // repository refreshes them when the six-hour cache expires.
                    val cachedEditorial = runCatching {
                        repository.cachedEditorialPlaylists()
                    }.getOrDefault(emptyList())
                    if (cachedEditorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = cachedEditorial)
                    }
                    val editorial = runCatching {
                        repository.editorialPlaylists()
                    }.getOrDefault(cachedEditorial)
                    if (editorial.isNotEmpty()) {
                        mutableState.value = mutableState.value.copy(editorialPlaylists = editorial)
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false, error = error.message ?: "Não foi possível carregar a música.")
            }
        }
    }

    fun updateQuery(value: String) {
        mutableState.value = mutableState.value.copy(query = value)
    }

    fun search() {
        val query = mutableState.value.query.trim()
        if (query.isEmpty()) return
        searchJob?.cancel()
        searchJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(loading = true, error = null)
            try {
                val tracks = async { repository.searchTracks(query) }
                val artists = async { repository.searchArtists(query) }
                val albums = async { repository.searchAlbums(query) }
                val playlists = async { repository.searchPlaylists(query) }
                mutableState.value = mutableState.value.copy(
                    searchResults = tracks.await(),
                    artistResults = artists.await(),
                    albumResults = albums.await(),
                    playlistResults = playlists.await(),
                    loading = false,
                    error = null
                )
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(loading = false,
                    error = error.message ?: "Falha na pesquisa musical.")
            }
        }
    }

    fun openArtist(artist: MusicArtist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = artist.name, detailSubtitle = "Discografia • ${artist.albumCount} álbuns",
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(), detailLoading = true, error = null
            )
            try {
                val albums = repository.artistAlbums(artist.id)
                mutableState.value = mutableState.value.copy(detailAlbums = albums, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a discografia.")
            }
        }
    }

    fun openPlaylist(playlist: MusicPlaylist) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = playlist.title,
                detailSubtitle = when (playlist.provenance) {
                    PlaylistProvenance.YOUTUBE_MUSIC_EDITORIAL -> "Playlist editorial • YouTube Music"
                    PlaylistProvenance.YOUTUBE_CHARTS -> "Chart oficial • YouTube Charts"
                    PlaylistProvenance.ARTIST_OFFICIAL -> "Playlist de artista/canal oficial"
                    PlaylistProvenance.UNVERIFIED -> "Playlist • Curadoria não verificada"
                },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
                detailLoading = true, error = null
            )
            try {
                val tracks = repository.playlistTracks(playlist.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar a playlist.")
            }
        }
    }

    fun openAlbum(album: MusicAlbum) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = album.title, detailSubtitle = album.artist.ifBlank { "Álbum • ${album.trackCount} faixas" },
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLoading = true, error = null
            )
            try {
                val tracks = repository.albumTracks(album.id)
                mutableState.value = mutableState.value.copy(detailTracks = tracks, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar as faixas do álbum.")
            }
        }
    }

    fun openLyrics(track: MusicTrack) {
        detailJob?.cancel()
        detailJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                detailTitle = track.title, detailSubtitle = track.artist,
                detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
                detailLoading = true, error = null
            )
            try {
                val lines = lyricsRepository.findSyncedLyrics(track)
                mutableState.value = mutableState.value.copy(detailLyrics = lines, detailLoading = false)
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(detailLoading = false,
                    error = error.message ?: "Não foi possível carregar as letras.")
            }
        }
    }

    fun playTrack(track: MusicTrack, sourceQueue: List<MusicTrack> = listOf(track)) {
        playbackJob?.cancel()
        queuePreparationJob?.cancel()
        playbackJob = viewModelScope.launch {
            mutableState.value = mutableState.value.copy(
                playbackLoading = true, playbackMessage = "A preparar reprodução…", error = null
            )
            try {
                // Start the selected song as soon as its stream is ready. Upcoming
                // tracks are resolved afterwards and appended without delaying audio.
                val firstItem = ResolvedMusicQueueItem(
                    streamResolver.resolve(track), track.title, track.artist, track.coverUrl
                )
                check(playbackController.connect()) { "Não foi possível iniciar o serviço de reprodução." }
                check(playbackController.playQueue(listOf(firstItem))) {
                    "O leitor não aceitou esta faixa."
                }
                mutableState.value = mutableState.value.copy(
                    playbackLoading = false, nowPlaying = track,
                    playbackMessage = "A reproduzir • ${track.title}"
                )

                val selectedIndex = sourceQueue.indexOfFirst { it.favoriteKey == track.favoriteKey }
                val followingTracks = if (selectedIndex >= 0) {
                    sourceQueue.drop(selectedIndex + 1).take(5)
                } else {
                    emptyList()
                }
                queuePreparationJob = viewModelScope.launch {
                    // Resolve a small batch concurrently: faster than serial
                    // extraction, while avoiding a burst of requests that can
                    // trigger upstream throttling. Append each completed batch
                    // so playback never waits for the entire look-ahead window.
                    followingTracks.chunked(3).forEach { batch ->
                        val followingItems = coroutineScope {
                            batch.map { candidate ->
                                async {
                                    runCatching {
                                        ResolvedMusicQueueItem(
                                            streamResolver.resolve(candidate), candidate.title,
                                            candidate.artist, candidate.coverUrl
                                        )
                                    }.getOrNull()
                                }
                            }.awaitAll().filterNotNull()
                        }
                        if (followingItems.isNotEmpty()) {
                            playbackController.addQueueItems(followingItems)
                        }
                    }
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                mutableState.value = mutableState.value.copy(
                    playbackLoading = false,
                    playbackMessage = error.message ?: "Não foi possível reproduzir esta faixa."
                )
            }
        }
    }

    fun togglePlayback() = playbackController.togglePlayPause()

    fun skipNext() = playbackController.skipNext()

    fun skipPrevious() = playbackController.skipPrevious()

    fun seekTo(positionMs: Long) = playbackController.seekTo(positionMs)

    override fun onCleared() {
        playbackController.release()
        super.onCleared()
    }

    fun clearDetail() {
        detailJob?.cancel()
        detailJob = null
        mutableState.value = mutableState.value.copy(
            detailTitle = null, detailSubtitle = "", detailAlbums = emptyList(), detailTracks = emptyList(), detailLyrics = emptyList(),
            detailLoading = false, error = null
        )
    }

    fun toggleFavorite(track: MusicTrack) {
        viewModelScope.launch {
            val favorites = repository.toggleFavorite(track)
            mutableState.value = mutableState.value.copy(favorites = favorites)
        }
    }

    class Factory(context: Context) : ViewModelProvider.Factory {
        private val appContext = context.applicationContext
        @Suppress("UNCHECKED_CAST")
        override fun <T : ViewModel> create(modelClass: Class<T>): T {
            if (modelClass.isAssignableFrom(MusicViewModel::class.java)) return MusicViewModel(YouTubeMusicRepository(appContext), LrclibRepository(), YouTubeStreamResolver(), MusicPlaybackController(appContext)) as T
            throw IllegalArgumentException("ViewModel desconhecido: " + modelClass.name)
        }
    }
}
