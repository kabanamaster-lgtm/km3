import 'stremio_addons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'km_media_stream.dart' show KmMediaStream, KmMediaSubtitle, KmMediaRules;

class KmPlaybackCoordinator {
  static const MethodChannel _channel = MethodChannel('km.newpipe/extractor');
  static Future<void> Function()? _stopTvPlayback;

  static void registerTvPlaybackStopper(Future<void> Function() stop) {
    _stopTvPlayback = stop;
  }

  static void unregisterTvPlaybackStopper() {
    _stopTvPlayback = null;
  }

  static Future<void> stopPreviousPlayback() async {
    // TV uses its own Flutter video controller, separate from the native
    // ExoPlayer used by music and films. Stop both before a film/episode starts.
    final stopTv = _stopTvPlayback;
    if (stopTv != null) {
      try { await stopTv(); } catch (_) {}
    }
    try {
      await _channel.invokeMethod('stopNative').timeout(
        const Duration(seconds: 3),
      );
    } catch (_) {}
  }
}

const _accent = Color(0xFFE50935);
const _surface = Color(0xFF111111);

enum KmMediaKind { movie, series }

class KmMediaItem {
  const KmMediaItem({required this.id, required this.kind, required this.title, required this.overview, this.posterPath, this.backdropPath, this.date = '', this.rating = 0});
  final int id;
  final KmMediaKind kind;
  final String title, overview, date;
  final String? posterPath, backdropPath;
  final double rating;
  String get year => date.length >= 4 ? date.substring(0, 4) : '';
  String get poster => posterPath == null ? '' : 'https://image.tmdb.org/t/p/w780' + posterPath!;
  String get backdrop => backdropPath == null ? '' : 'https://image.tmdb.org/t/p/w1280' + backdropPath!;
  String get favoriteKey => '${kind.name}:$id';
  Map<String, dynamic> toStoredJson() => {
    'id': id, 'kind': kind.name, 'title': title, 'overview': overview,
    'posterPath': posterPath, 'backdropPath': backdropPath, 'date': date,
    'rating': rating,
  };
  factory KmMediaItem.fromStoredJson(Map j) => KmMediaItem(
    id: (j['id'] as num?)?.toInt() ?? 0,
    kind: j['kind'] == 'series' ? KmMediaKind.series : KmMediaKind.movie,
    title: (j['title'] ?? '').toString(),
    overview: (j['overview'] ?? '').toString(),
    posterPath: j['posterPath']?.toString(),
    backdropPath: j['backdropPath']?.toString(),
    date: (j['date'] ?? '').toString(),
    rating: (j['rating'] as num?)?.toDouble() ?? 0,
  );
  factory KmMediaItem.fromJson(Map j, KmMediaKind kind) => KmMediaItem(
    id: (j['id'] as num?)?.toInt() ?? 0, kind: kind,
    title: (j[kind == KmMediaKind.movie ? 'title' : 'name'] ?? '').toString(),
    overview: (j['overview'] ?? '').toString(),
    posterPath: j['poster_path']?.toString(), backdropPath: j['backdrop_path']?.toString(),
    date: (j[kind == KmMediaKind.movie ? 'release_date' : 'first_air_date'] ?? '').toString(),
    rating: (j['vote_average'] as num?)?.toDouble() ?? 0,
  );
}


class KmTmdbCacheEntry {
  const KmTmdbCacheEntry({required this.value, required this.isFresh});
  final dynamic value;
  final bool isFresh;
}

class _KmTmdbDiskCache {
  static const int _maxEntries = 80;
  static Map<String, dynamic>? _store;
  static Future<Map<String, dynamic>>? _loading;
  static Future<void> _queue = Future.value();

  static Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/km_cache');
      if (!await directory.exists()) await directory.create(recursive: true);
      return File('${directory.path}/tmdb_v1.json');
    } catch (_) { return null; }
  }

  static Future<Map<String, dynamic>> _readStore() {
    final current = _store;
    if (current != null) return Future.value(current);
    return _loading ??= _loadStore();
  }

  static Future<Map<String, dynamic>> _loadStore() async {
    await _queue;
    var loaded = <String, dynamic>{};
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) loaded = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      loaded = <String, dynamic>{};
    }
    _store = loaded;
    return loaded;
  }

  static Future<KmTmdbCacheEntry?> read(String key, {
    required Duration ttl,
    Duration maxAge = const Duration(days: 14),
  }) async {
    final raw = (await _readStore())[key];
    if (raw is! Map || raw['value'] == null) return null;
    final savedAt = DateTime.fromMillisecondsSinceEpoch(
        (raw['savedAt'] as num?)?.toInt() ?? 0);
    final age = DateTime.now().difference(savedAt);
    if (age.isNegative || age > maxAge) return null;
    return KmTmdbCacheEntry(value: raw['value'], isFresh: age <= ttl);
  }

  static Future<void> write(String key, dynamic value) async {
    final store = await _readStore();
    store[key] = {'savedAt': DateTime.now().millisecondsSinceEpoch, 'value': value};
    if (store.length > _maxEntries) {
      num savedAt(dynamic value) {
        final raw = value is Map ? value['savedAt'] : null;
        return raw is num ? raw : 0;
      }
      final ordered = store.entries.toList()
        ..sort((a, b) => savedAt(a.value).compareTo(savedAt(b.value)));
      for (final entry in ordered.take(store.length - _maxEntries)) {
        store.remove(entry.key);
      }
    }
    final snapshot = Map<String, dynamic>.from(store);
    _queue = _queue.then((_) async {
      try {
        final file = await _file();
        if (file == null) return;
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(jsonEncode(snapshot), flush: true);
        await temporary.rename(file.path);
      } catch (_) {
        // Disk-cache failures must never interrupt browsing or playback.
      }
    });
    await _queue;
  }
}

class KmTmdbService {
  KmTmdbService({http.Client? client}) : _client = client ?? http.Client();
  static const _apiKey = String.fromEnvironment('TMDB_API_KEY');
  static const _readToken = String.fromEnvironment('TMDB_READ_ACCESS_TOKEN');
  static const _base = 'https://api.themoviedb.org/3';
  final http.Client _client;
  bool get configured => _apiKey.isNotEmpty || _readToken.isNotEmpty;

  Future<Map<String, dynamic>> get(String path, [Map<String, String> extra = const {}]) async {
    if (!configured) throw Exception('Falta configurar a chave TMDb na compilação.');
    final params = <String, String>{'language': 'pt-PT', ...extra};
    if (_apiKey.isNotEmpty) params['api_key'] = _apiKey;
    final headers = <String, String>{'Accept': 'application/json'};
    if (_readToken.isNotEmpty) headers['Authorization'] = 'Bearer ' + _readToken;
    final response = await _client.get(Uri.parse(_base + path).replace(queryParameters: params), headers: headers).timeout(const Duration(seconds: 18));
    if (response.statusCode != 200) throw Exception('TMDb HTTP ' + response.statusCode.toString());
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) throw Exception('Resposta inválida do TMDb.');
    return Map<String, dynamic>.from(decoded);
  }


  Future<KmTmdbCacheEntry?> cachedCatalogue(KmMediaKind kind, String category) =>
      _KmTmdbDiskCache.read('catalogue:${kind.name}:$category',
          ttl: const Duration(hours: 8));


  Future<Map<String, dynamic>> _getCached(
      String path, [Map<String, String> extra = const {}]) async {
    final params = <String, String>{'language': 'pt-PT', ...extra};
    final sorted = params.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final key = 'request:$path?${sorted.map((e) => '${e.key}=${e.value}').join('&')}';
    final isSearch = path.startsWith('/search/') || extra.keys.any((key) =>
        key == 'with_text_query' || key == 'with_genres' ||
        key == 'primary_release_year' || key == 'first_air_date_year');
    final isSeason = path.contains('/season/');
    final ttl = isSearch ? const Duration(minutes: 30)
        : isSeason ? const Duration(hours: 12)
        : const Duration(days: 7);
    final maxAge = isSearch ? const Duration(days: 7)
        : isSeason ? const Duration(days: 14)
        : const Duration(days: 30);
    final cached = await _KmTmdbDiskCache.read(key, ttl: ttl, maxAge: maxAge);
    if (cached != null && cached.isFresh && cached.value is Map) {
      return Map<String, dynamic>.from(cached.value as Map);
    }
    try {
      final result = await get(path, extra);
      await _KmTmdbDiskCache.write(key, result);
      return result;
    } catch (_) {
      if (cached != null && cached.value is Map) {
        return Map<String, dynamic>.from(cached.value as Map);
      }
      rethrow;
    }
  }

  Future<List<KmMediaItem>> catalogue(KmMediaKind kind, String category) async {
    final type = kind == KmMediaKind.movie ? 'movie' : 'tv';
    const providers = <String, String>{
      'Netflix': '8',
      'Max': '1899',
      'Prime Video': '119',
      'Disney+': '337',
      'Apple TV+': '350',
      'SkyShowtime': '1773',
      'Filmin': '63',
    };
    final provider = providers[category];
    String path;
    Map<String, String> params = {'region': 'PT'};
    if (category == 'Trending Movies' || category == 'Mais Vistas Atualmente') {
      path = '/trending/' + type + '/week';
    } else if (category == 'A passar agora') {
      path = kind == KmMediaKind.movie ? '/movie/now_playing' : '/tv/on_the_air';
    } else if (category == 'A estrear') {
      path = kind == KmMediaKind.movie ? '/movie/upcoming' : '/tv/on_the_air';
    } else if (category == 'Mais vistos' || category == 'Populares') {
      path = '/' + type + '/popular';
    } else if (category == 'Mais Bem Classificados') {
      path = '/' + type + '/top_rated';
    } else if (category == 'Mais Vistas Streaming' || provider != null) {
      path = '/discover/' + type;
      params.addAll({
        'watch_region': 'PT',
        'with_watch_monetization_types': 'flatrate',
        'sort_by': 'popularity.desc',
        'vote_count.gte': '10',
      });
      if (provider != null) params['with_watch_providers'] = provider;
    } else {
      path = '/' + type + '/popular';
    }
    final cacheKey = 'catalogue:${kind.name}:$category';
    final cached = await _KmTmdbDiskCache.read(cacheKey,
        ttl: const Duration(hours: 8));
    if (cached != null && cached.isFresh && cached.value is List) {
      return (cached.value as List).whereType<Map>()
          .map((j) => KmMediaItem.fromStoredJson(j)).toList();
    }
    try {
      final data = await get(path, params);
      final items = (data['results'] as List? ?? const []).whereType<Map>()
          .map((j) => KmMediaItem.fromJson(j, kind))
          .where((m) => m.id > 0 && m.title.isNotEmpty).toList();
      await _KmTmdbDiskCache.write(cacheKey,
          items.map((item) => item.toStoredJson()).toList());
      return items;
    } catch (_) {
      if (cached != null && cached.value is List) {
        return (cached.value as List).whereType<Map>()
            .map((j) => KmMediaItem.fromStoredJson(j)).toList();
      }
      rethrow;
    }
  }

  static const Map<String, (String, String)> _genreIds = {
    'ação': ('28', '10759'), 'action': ('28', '10759'),
    'aventura': ('12', '10759'), 'adventure': ('12', '10759'),
    'animação': ('16', '16'), 'animation': ('16', '16'),
    'comédia': ('35', '35'), 'comedia': ('35', '35'), 'comedy': ('35', '35'),
    'crime': ('80', '80'), 'documentário': ('99', '99'), 'documentary': ('99', '99'),
    'drama': ('18', '18'), 'família': ('10751', '10751'), 'family': ('10751', '10751'),
    'fantasia': ('14', '10765'), 'fantasy': ('14', '10765'),
    'história': ('36', '36'), 'history': ('36', '36'),
    'terror': ('27', '10765'), 'horror': ('27', '10765'),
    'mistério': ('9648', '9648'), 'mystery': ('9648', '9648'),
    'romance': ('10749', '10749'),
    'ficção-científica': ('878', '10765'),
    'science-fiction': ('878', '10765'), 'sci-fi': ('878', '10765'),
    'thriller': ('53', '53'), 'suspense': ('53', '53'),
    'guerra': ('10752', '10752'), 'war': ('10752', '10752'),
    'western': ('37', '37'),
  };

  Future<List<KmMediaItem>> search(KmMediaKind kind, String query,
      {String? year, String? genre}) async {
    final type = kind == KmMediaKind.movie ? 'movie' : 'tv';
    final cleanQuery = query.trim();
    final hasFilters = (year?.isNotEmpty ?? false) || (genre?.isNotEmpty ?? false);
    if (cleanQuery.isEmpty && !hasFilters) return [];
    late final Map<String, dynamic> data;
    if (hasFilters) {
      final params = <String, String>{'region': 'PT', 'sort_by': 'popularity.desc'};
      if (cleanQuery.isNotEmpty) params['with_text_query'] = cleanQuery;
      if (year != null && RegExp(r'^[0-9]{4}$').hasMatch(year)) {
        params[kind == KmMediaKind.movie ? 'primary_release_year' : 'first_air_date_year'] = year;
      }
      final ids = _genreIds[genre?.toLowerCase().trim()];
      if (ids != null) params['with_genres'] = kind == KmMediaKind.movie ? ids.$1 : ids.$2;
      data = await _getCached('/discover/' + type, params);
    } else {
      data = await _getCached('/search/' + type,
          {'query': cleanQuery, 'region': 'PT', 'include_adult': 'false'});
    }
    return (data['results'] as List? ?? const []).whereType<Map>()
      .map((j) => KmMediaItem.fromJson(j, kind))
      .where((m) => m.id > 0 && m.title.isNotEmpty).toList();
  }

  Future<Map<String, dynamic>> details(KmMediaItem item) async {
    final type = item.kind == KmMediaKind.movie ? 'movie' : 'tv';
    var data = await _getCached('/' + type + '/' + item.id.toString(), {'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
    if ((data['overview'] ?? '').toString().trim().isEmpty) {
      try {
        final ptbr = await _getCached('/' + type + '/' + item.id.toString(), {'language': 'pt-BR', 'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
        if ((ptbr['overview'] ?? '').toString().trim().isNotEmpty) data = {...data, ...ptbr};
      } catch (_) {}
    }
    return data;
  }

  Future<List<Map<String, dynamic>>> videoResults(
      KmMediaItem item, {String language = 'en-US'}) async {
    final type = item.kind == KmMediaKind.movie ? 'movie' : 'tv';
    final data = await _getCached(
      '/$type/${item.id}/videos',
      {'language': language},
    );
    return (data['results'] as List? ?? const [])
        .whereType<Map>()
        .map((video) => Map<String, dynamic>.from(video))
        .toList();
  }

  Future<List<Map<String, dynamic>>> episodes(int id, int season) async {
    final data = await _getCached('/tv/' + id.toString() + '/season/' + season.toString());
    return (data['episodes'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  void dispose() => _client.close();
}

class KmMediaHubScreen extends StatefulWidget {
  const KmMediaHubScreen({super.key, required this.kind, required this.isFavorite, required this.onToggleFavorite, this.wideLayout = false, this.onNavigate, this.onSettings});
  final KmMediaKind kind;
  final bool wideLayout;
  final bool Function(KmMediaItem) isFavorite;
  final ValueChanged<KmMediaItem> onToggleFavorite;
  final ValueChanged<int>? onNavigate;
  final VoidCallback? onSettings;
  @override
  State<KmMediaHubScreen> createState() => _KmMediaHubScreenState();
}

class _KmMediaHubScreenState extends State<KmMediaHubScreen> {
  late final KmTmdbService _api;
  final _search = TextEditingController();
  Timer? _searchTimer;
  int _searchRequestId = 0;
  final _sections = <String, List<KmMediaItem>>{};
  List<KmMediaItem> _results = [];
  bool _loading = true, _searching = false;
  String? _error;
  List<String> get _categories => widget.kind == KmMediaKind.movie
      ? const ['Trending Movies', 'Populares', 'Mais Vistas Streaming', 'Netflix', 'Prime Video', 'Max', 'Disney+', 'Mais Bem Classificados', 'A passar agora', 'A estrear', 'Apple TV+', 'SkyShowtime', 'Filmin']
      : const ['Mais Vistas Atualmente', 'Populares', 'Mais Vistas Streaming', 'Netflix', 'Prime Video', 'Max', 'Disney+', 'Mais Bem Classificados', 'A passar agora', 'A estrear', 'Apple TV+', 'SkyShowtime', 'Filmin'];
  String get _label => widget.kind == KmMediaKind.movie ? 'Filmes' : 'Séries';

  @override
  void initState() { super.initState(); _api = KmTmdbService(); _load(); }
  @override
  void dispose() { _searchTimer?.cancel(); _search.dispose(); _api.dispose(); super.dispose(); }

  Future<void> _load() async {
    if (!_api.configured) { setState(() { _loading = false; _error = 'O catálogo TMDb precisa da chave de API configurada na compilação. Não é necessária qualquer configuração dentro da KM.'; }); return; }
    setState(() { _loading = true; _error = null; });
    final cached = await Future.wait(_categories.map((category) =>
        _api.cachedCatalogue(widget.kind, category)));
    if (!mounted) return;
    final needsRefresh = <String>[];
    for (var i = 0; i < _categories.length; i++) {
      final entry = cached[i];
      if (entry != null && entry.value is List) {
        _sections[_categories[i]] = (entry.value as List).whereType<Map>()
            .map((item) => KmMediaItem.fromStoredJson(item)).toList();
      }
      if (entry == null || !entry.isFresh) needsRefresh.add(_categories[i]);
    }
    setState(() {
      _loading = _sections.values.every((items) => items.isEmpty);
      if (!_loading) _error = null;
    });
    String? firstError;
    final pending = List<String>.from(needsRefresh);
    Future<void> worker() async {
      while (pending.isNotEmpty) {
        final category = pending.removeAt(0);
        try {
          final items = await _api.catalogue(widget.kind, category);
          if (!mounted) return;
          setState(() { _sections[category] = items; _error = null; });
        } catch (error) { firstError ??= error.toString(); }
      }
    }
    await Future.wait(List.generate(3, (_) => worker()));
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (_sections.values.every((items) => items.isEmpty)) {
        _error = 'Não foi possível carregar o catálogo TMDb. ' +
            (firstError ?? 'Verifica a ligação e a chave configurada no GitHub Actions.');
      }
    });
  }

  void _scheduleSearch(String value, {bool immediate = false}) {
    _searchTimer?.cancel();
    final q = value.trim();
    final requestId = ++_searchRequestId;
    if (q.isEmpty) {
      setState(() { _results = []; _searching = false; });
      return;
    }
    _searchTimer = Timer(immediate ? Duration.zero : const Duration(milliseconds: 300), () async {
      if (!mounted || requestId != _searchRequestId) return;
      setState(() => _searching = true);
      try {
        final result = await _api.search(widget.kind, q);
        if (mounted && requestId == _searchRequestId && _search.text.trim() == q) {
          setState(() { _results = result; _searching = false; });
        }
      } catch (_) {
        if (mounted && requestId == _searchRequestId) {
          setState(() { _results = []; _searching = false; });
        }
      }
    });
  }

  Future<void> _doSearch(String value) async => _scheduleSearch(value, immediate: true);

  Future<void> _details(KmMediaItem item) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => KmMediaDetailsScreen(item: item, api: _api, wideLayout: widget.wideLayout,
        isFavorite: widget.isFavorite, onToggleFavorite: widget.onToggleFavorite,
        onNavigate: widget.onNavigate, onSettings: widget.onSettings)));
    // Clear stale search state when returning from a movie or series.
    if (!mounted) return;
    setState(() {
      _search.clear();
      _results = [];
      _searching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.wideLayout;
    final searching = _search.text.trim().isNotEmpty;
    final horizontalPadding = tv ? 34.0 : 18.0;
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: Padding(
          padding: EdgeInsets.fromLTRB(tv ? 42 : 20, tv ? 26 : 20, tv ? 42 : 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_label, style: TextStyle(color: Colors.white, fontFamily: 'Arial', fontSize: tv ? 36 : 29, fontWeight: FontWeight.w900, letterSpacing: -0.7, shadows: const [Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 0.5))])),
            const SizedBox(height: 5),
            Text('Descobre o que ver a seguir', style: TextStyle(color: Colors.white.withOpacity(0.58), fontSize: tv ? 15 : 13)),
          ]),
        )),
        if (_loading)
          const SliverFillRemaining(child: Center(child: CircularProgressIndicator(color: _accent)))
        else if (_error != null)
          SliverFillRemaining(child: Center(child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.movie_filter_outlined, color: Colors.white38, size: 42),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, height: 1.5)),
              TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh), label: const Text('Tentar novamente')),
            ]),
          )))
        else if (searching) ...[
          SliverToBoxAdapter(child: Padding(
            padding: EdgeInsets.fromLTRB(horizontalPadding, 18, horizontalPadding, 10),
            child: const Text('Resultados', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800)),
          )),
          if (_searching)
            const SliverToBoxAdapter(child: LinearProgressIndicator(color: _accent, backgroundColor: _surface)),
          if (!_searching && _results.isEmpty)
            SliverToBoxAdapter(child: Padding(
              padding: EdgeInsets.fromLTRB(horizontalPadding, 42, horizontalPadding, 60),
              child: Column(children: [
                const Icon(Icons.search_off_rounded, color: Colors.white38, size: 42),
                const SizedBox(height: 12),
                Text('Não encontrámos ' + _label.toLowerCase() + ' com esse nome', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                const Text('Experimenta outro título ou nome original.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white38, fontSize: 13)),
              ]),
            )),
          if (tv)
            SliverToBoxAdapter(child: SizedBox(
              height: 258,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                itemCount: _results.length,
                separatorBuilder: (_, __) => const SizedBox(width: 14),
                itemBuilder: (_, i) => KmMediaPoster(
                  item: _results[i],
                  tv: true,
                  landscape: false,
                  onTap: () => _details(_results[i]),
                  isFavorite: widget.isFavorite(_results[i]),
                  onToggleFavorite: () => widget.onToggleFavorite(_results[i]),
                ),
              ),
            ))
          else
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: tv ? 230 : 190,
                  childAspectRatio: .62,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 14,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, i) => KmMediaPoster(
                    item: _results[i],
                    tv: false,
                    expand: true,
                    onTap: () => _details(_results[i]),
                    isFavorite: widget.isFavorite(_results[i]),
                    onToggleFavorite: () => widget.onToggleFavorite(_results[i]),
                  ),
                  childCount: _results.length,
                ),
              ),
            ),
        ] else ...[
          // The separate featured section is intentionally removed from
          // Films and Series; all remaining catalogue categories stay intact.
          for (final category in _categories)
            if ((_sections[category] ?? const []).isNotEmpty) ...[
              SliverToBoxAdapter(child: Padding(
                padding: EdgeInsets.fromLTRB(horizontalPadding, 22, horizontalPadding, 10),
                child: Text(category, style: TextStyle(
                  color: Colors.white,
                  fontSize: tv ? 21 : 18,
                  fontWeight: FontWeight.w900,
                )),
              )),
              if (tv)
                SliverToBoxAdapter(child: SizedBox(
                  height: 258,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                    itemCount: _sections[category]!.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 14),
                    itemBuilder: (_, i) => KmMediaPoster(
                      item: _sections[category]![i],
                      tv: true,
                      landscape: false,
                      onTap: () => _details(_sections[category]![i]),
                      isFavorite: widget.isFavorite(_sections[category]![i]),
                      onToggleFavorite: () => widget.onToggleFavorite(_sections[category]![i]),
                    ),
                  ),
                ))
              else
                SliverToBoxAdapter(child: SizedBox(
                  height: 210,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                    itemCount: _sections[category]!.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (_, i) => KmMediaPoster(
                      item: _sections[category]![i],
                      tv: false,
                      onTap: () => _details(_sections[category]![i]),
                      isFavorite: widget.isFavorite(_sections[category]![i]),
                      onToggleFavorite: () => widget.onToggleFavorite(_sections[category]![i]),
                    ),
                  ),
                )),
            ],
        ],
        const SliverToBoxAdapter(child: Padding(
          padding: EdgeInsets.fromLTRB(18, 24, 18, 24),
          child: Text('Este produto utiliza a API do TMDb, mas não é endossado ou certificado pelo TMDb.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white30, fontSize: 9)),
        )),
      ]),
    );
  }

}

class KmMediaHomePreview extends StatefulWidget {
  const KmMediaHomePreview({
    super.key,
    required this.kind,
    required this.api,
    required this.wideLayout,
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onOpen,
  });

  final KmMediaKind kind;
  final KmTmdbService api;
  final bool wideLayout;
  final bool Function(KmMediaItem) isFavorite;
  final ValueChanged<KmMediaItem> onToggleFavorite;
  final ValueChanged<KmMediaItem> onOpen;

  @override
  State<KmMediaHomePreview> createState() => _KmMediaHomePreviewState();
}

class _KmMediaHomePreviewState extends State<KmMediaHomePreview> {
  List<KmMediaItem> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      // Keep the home preview on the regular Popular category only.
      // The separate "Em destaque" collection is no longer requested.
      final items = await widget.api.catalogue(widget.kind, 'Populares');
      if (mounted) {
        setState(() { _items = items.take(12).toList(); _loading = false; });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _items.isEmpty) return const SizedBox.shrink();
    final tv = widget.wideLayout;
    final label = widget.kind == KmMediaKind.movie ? 'Filmes' : 'Séries';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(label, style: TextStyle(
            color: Colors.white,
            fontSize: tv ? 22 : 19,
            fontWeight: FontWeight.w900,
          )),
        ),
        if (_loading && _items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Center(child: CircularProgressIndicator(color: _accent)),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            cacheExtent: tv ? 900 : 520,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: _items.length,
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: tv ? 230 : 190,
              childAspectRatio: .62,
              crossAxisSpacing: tv ? 18 : 12,
              mainAxisSpacing: tv ? 22 : 14,
            ),
            itemBuilder: (_, i) => KmMediaPoster(
              item: _items[i],
              tv: tv,
              expand: true,
              isFavorite: widget.isFavorite(_items[i]),
              onToggleFavorite: () => widget.onToggleFavorite(_items[i]),
              onTap: () => widget.onOpen(_items[i]),
            ),
          ),
      ],
    );
  }

}

class KmMediaDetailsScreen extends StatefulWidget {
  const KmMediaDetailsScreen({super.key, required this.item, required this.api, required this.isFavorite, required this.onToggleFavorite, this.wideLayout = false, this.onNavigate, this.onSettings});
  final KmMediaItem item;
  final KmTmdbService api;
  final bool wideLayout;
  final bool Function(KmMediaItem) isFavorite;
  final ValueChanged<KmMediaItem> onToggleFavorite;
  final ValueChanged<int>? onNavigate;
  final VoidCallback? onSettings;
  @override
  State<KmMediaDetailsScreen> createState() => _KmMediaDetailsScreenState();
}

class _KmMediaDetailsScreenState extends State<KmMediaDetailsScreen> {
  static const MethodChannel _youtubeChannel = MethodChannel('km.newpipe/extractor');
  Map<String, dynamic>? _data;
  List<Map<String, dynamic>> _videos = [], _seasons = [], _episodes = [];
  bool _loading = true;
  bool _playbackBusy = false;
  int? _season;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final d = await widget.api.details(widget.item);
      final videos = ((d['videos'] as Map?)?['results'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => (e['site'] ?? '').toString().toLowerCase() == 'youtube' &&
              (e['key'] ?? '').toString().trim().isNotEmpty &&
              const ['trailer', 'teaser'].contains((e['type'] ?? '').toString().toLowerCase()))
          .toList();
      int trailerPriority(Map<String, dynamic> video) {
        final type = (video['type'] ?? '').toString().toLowerCase();
        final official = video['official'] == true ||
            (video['name'] ?? '').toString().toLowerCase().contains('official');
        final language = (video['iso_639_1'] ?? '').toString().toLowerCase();
        final size = (video['size'] as num?)?.toInt() ?? 0;
        return (type == 'trailer' ? 0 : 10) +
            (language == 'en' ? 0 : 2) + (official ? 0 : 1) -
            (size >= 1080 ? 1 : 0);
      }
      videos.sort((a, b) => trailerPriority(a).compareTo(trailerPriority(b)));
      final seasons = (d['seasons'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).where((e) => (e['season_number'] as num? ?? 0) > 0).toList();
      if (mounted) setState(() {
        _data = d;
        _videos = videos;
        _seasons = seasons;
        _loading = false;
        _season = seasons.isNotEmpty
            ? (seasons.first['season_number'] as num?)?.toInt()
            : null;
      });
      unawaited(_loadEnglishTrailerFallback());
      if (widget.item.kind == KmMediaKind.series && _season != null) {
        await _selectSeason(_season!);
      }
    } catch (_) { if (mounted) setState(() => _loading = false); }
  }

  Future<void> _loadEnglishTrailerFallback() async {
    final hasTrailer = _videos.any((video) =>
        (video['site'] ?? '').toString().toLowerCase() == 'youtube' &&
        (video['key'] ?? '').toString().trim().isNotEmpty &&
        (video['type'] ?? '').toString().toLowerCase() == 'trailer');
    if (hasTrailer) return;
    try {
      final fallback = await widget.api.videoResults(widget.item, language: 'en-US');
      if (!mounted || fallback.isEmpty) return;
      final merged = <String, Map<String, dynamic>>{
        for (final video in _videos)
          if ((video['key'] ?? '').toString().isNotEmpty)
            (video['key'] ?? '').toString(): video,
      };
      for (final video in fallback) {
        final key = (video['key'] ?? '').toString().trim();
        final site = (video['site'] ?? '').toString().toLowerCase();
        final type = (video['type'] ?? '').toString().toLowerCase();
        if (key.isEmpty || site != 'youtube' ||
            (type != 'trailer' && type != 'teaser')) continue;
        merged.putIfAbsent(key, () => video);
      }
      final videos = merged.values.toList()
        ..sort((a, b) {
          int rank(Map<String, dynamic> video) {
            final type = (video['type'] ?? '').toString().toLowerCase();
            final official = video['official'] == true ||
                (video['name'] ?? '').toString().toLowerCase().contains('official');
            final language = (video['iso_639_1'] ?? '').toString().toLowerCase();
            return (type == 'trailer' ? 0 : 10) +
                (language == 'en' ? 0 : 2) + (official ? 0 : 1);
          }
          return rank(a).compareTo(rank(b));
        });
      if (mounted) setState(() => _videos = videos);
    } catch (_) {
      // A missing English trailer must not block the detail page.
    }
  }

  Future<void> _selectSeason(int number) async {
    setState(() { _season = number; _episodes = []; });
    try { final e = await widget.api.episodes(widget.item.id, number); if (mounted && _season == number) setState(() => _episodes = e); } catch (_) {}
  }

  Future<void> _playContent({
    int? seasonNumber,
    int? episodeNumber,
    String? episodeTitle,
  }) async {
    if (_playbackBusy) return;
    if (widget.item.kind == KmMediaKind.series &&
        (seasonNumber == null || episodeNumber == null)) return;
    setState(() => _playbackBusy = true);
    try {
      final imdbId = (_data?['external_ids'] as Map?)?['imdb_id']?.toString();
      // IMDb is preferred by Stremio addons. If TMDb has no IMDb mapping,
      // try its native tmdb: identifier instead of skipping all addons.
      final stremioId = imdbId != null && RegExp(r'^tt[0-9]+$').hasMatch(imdbId)
          ? imdbId
          : 'tmdb:${widget.item.id}';
      final addonUrls = await KmStremioAddonSettings.load();
      final mediaType = widget.item.kind == KmMediaKind.movie ? 'movie' : 'series';
      final addonClient = KmStremioAddonClient();
      final opensubtitlesClient = KmStremioAddonClient();

      // Start all three source lookups (HDHUB, Torrentio and MediaFusion)
      // concurrently inside findStreams. Subtitle lookups run alongside them,
      // never in front of the first playable frame.
      final streamsFuture = addonUrls.isEmpty
          ? Future<List<KmMediaStream>>.value(<KmMediaStream>[])
          : addonClient.findStreams(
              manifestUrls: addonUrls,
              mediaType: mediaType,
              imdbId: stremioId,
              seasonNumber: seasonNumber,
              episodeNumber: episodeNumber,
              preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
            );
      // Subtitle lookup is deliberately limited to OpenSubtitles.
      // Search only Portuguese subtitles in parallel with stream discovery so
      // they can be attached after the first playable source is ready.
      // OpenSubtitles v3 Stremio resolves by content ID. Prefer IMDb, then
      // retry with TMDb's native ID only if the first lookup finds nothing.
      final subtitleLookupId = imdbId != null &&
              RegExp(r'^tt[0-9]+

      List<KmMediaStream> stremioStreams;
      try {
        stremioStreams = await streamsFuture;
        // Retry with TMDb's ID only when the IMDb lookup returns no sources.
        final tmdbLookupId = 'tmdb:${widget.item.id}';
        if (stremioStreams.isEmpty && stremioId != tmdbLookupId) {
          stremioStreams = await addonClient.findStreams(
            manifestUrls: addonUrls,
            mediaType: mediaType,
            imdbId: tmdbLookupId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          );
        }
      } catch (_) {
        addonClient.dispose();
        unawaited(additionalSubtitlesFuture.whenComplete(() {
          opensubtitlesClient.dispose();
        }));
        rethrow;
      }
      addonClient.dispose();
      unawaited(additionalSubtitlesFuture.whenComplete(() {
        opensubtitlesClient.dispose();
      }));
      if (!mounted) return;
      final combined = <String, KmMediaStream>{};
      for (final stream in stremioStreams) {
        if (!stream.isDirectHttp && !stream.isTorrent) continue;
        // Torrentio can return several files from the same infoHash. Keep
        // each file index distinct, while merging exact duplicate sources.
        final sourceKey = stream.isTorrent
            ? 'torrent:${stream.infoHash ?? stream.torrentUri ?? ''}:${stream.fileIndex ?? -1}'
            : 'http:${stream.url ?? ''}';
        combined.putIfAbsent(sourceKey, () => KmMediaStream(
          name: stream.name,
          title: stream.title,
          url: stream.url,
          torrentUri: stream.torrentUri,
          infoHash: stream.infoHash,
          fileIndex: stream.fileIndex,
          seedCount: stream.seedCount,
          originalAudio: stream.originalAudio,
          quality: stream.quality,
          qualityHeight: stream.qualityHeight,
          addon: stream.addon,
          subtitles: const <KmMediaSubtitle>[],
          requestHeaders: stream.requestHeaders,
        ));
      }
      // findStreams já devolve as fontes ordenadas pelas regras de reprodução e, em caso de empate, pelo tempo de resposta e depois pela prioridade HDHUB → Torrentio → MediaFusion → addons instalados. Não voltar a ordenar aqui: isso poderia perder a prioridade original.
      final playableStreams = combined.values.toList();
      if (playableStreams.isEmpty) {
        throw Exception('Os addons Stremio não devolveram uma fonte reproduzível para este título. Confirma a ligação e tenta novamente.');
      }
      final playbackTitle = episodeTitle == null
          ? widget.item.title
          : '${widget.item.title} · T${seasonNumber}E${episodeNumber} · $episodeTitle';
      // Do not allow music or a live TV stream to continue underneath a film/episode.
      await KmPlaybackCoordinator.stopPreviousPlayback();
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmMediaPlayerScreen(
          title: playbackTitle,
          streams: playableStreams,
          additionalSubtitles: additionalSubtitlesFuture,
          preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          wideLayout: widget.wideLayout,
          restorePortrait: MediaQuery.orientationOf(context) == Orientation.portrait,
        ),
      ));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
          duration: const Duration(seconds: 5),
          backgroundColor: const Color(0xFF252525),
        ));
      }
    } finally {
      if (mounted) setState(() => _playbackBusy = false);
    }
  }

  Future<void> _playPrimary() async {
    if (widget.item.kind == KmMediaKind.movie) {
      await _playContent();
      return;
    }
    final season = _season;
    if (season == null) return;
    if (_episodes.isEmpty) await _selectSeason(season);
    if (!mounted || _episodes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Ainda não foi possível carregar o primeiro episódio.'),
      ));
      return;
    }
    final first = _episodes.first;
    await _playContent(
      seasonNumber: season,
      episodeNumber: (first['episode_number'] as num?)?.toInt(),
      episodeTitle: (first['name'] ?? 'Episódio').toString(),
    );
  }

  bool _trailerBusy = false;

  Future<void> _trailer() async {
    if (_trailerBusy) return;
    setState(() => _trailerBusy = true);
    try {
      final officialTrailers = _videos.where((video) =>
          (video['site'] ?? '').toString().toLowerCase() == 'youtube' &&
          const ['trailer', 'teaser'].contains(
              (video['type'] ?? '').toString().toLowerCase()) &&
          (video['key'] ?? '').toString().trim().isNotEmpty).toList()
        ..sort((a, b) {
          final aOfficial = (a['name'] ?? '').toString().toLowerCase().contains('official');
          final bOfficial = (b['name'] ?? '').toString().toLowerCase().contains('official');
          return (aOfficial ? 0 : 1).compareTo(bOfficial ? 0 : 1);
        });
      final candidateKeys = officialTrailers
          .map((video) => (video['key'] ?? '').toString().trim())
          .where((key) => key.isNotEmpty).toList();
      String? videoKey = candidateKeys.isNotEmpty ? candidateKeys.first : null;
      if (videoKey == null || videoKey.isEmpty) {
        final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie
            ? 'original_title' : 'original_name'] ?? '').toString().trim();
        final searchTitle = originalTitle.isNotEmpty
            ? originalTitle : widget.item.title;
        final query = '$searchTitle ${widget.item.year} official trailer';
        // NewPipe runs the YouTube search on its worker thread and avoids
        // waiting for the slower Dart search implementation on the common path.
        try {
          final raw = await _youtubeChannel.invokeListMethod<dynamic>(
            'searchYouTube', {'query': query, 'limit': 10},
          ).timeout(const Duration(seconds: 6));
          final results = (raw ?? const <dynamic>[])
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
          final wantedTitles = <String>{
            searchTitle.toLowerCase(),
            widget.item.title.toLowerCase(),
          }.where((value) => value.isNotEmpty).toList();
          int score(Map<String, dynamic> item) {
            final title = (item['title'] ?? '').toString().toLowerCase();
            final uploader = (item['uploader'] ?? '').toString().toLowerCase();
            if (title.isEmpty || !wantedTitles.any(title.contains)) return -100;
            final duration = (item['duration'] as num?)?.toInt() ?? 0;
            if (duration > 600) return -100;
            var value = 10;
            if (title.contains(searchTitle.toLowerCase())) value += 8;
            if (title.contains('official')) value += 5;
            if (title.contains('trailer')) value += 8;
            if (title.contains('teaser')) value += 3;
            if (uploader.contains('official')) value += 2;
            return value;
          }
          results.sort((a, b) => score(b).compareTo(score(a)));
          candidateKeys.addAll(results
              .where((item) => score(item) >= 10)
              .map((item) => (item['id'] ?? '').toString())
              .where((id) => id.length == 11));
          if (candidateKeys.isNotEmpty) videoKey = candidateKeys.first;
        } catch (_) {
          // If NewPipe is temporarily unavailable, continue with the fallback below.
        }
        if (candidateKeys.isEmpty) {
          final yt = YoutubeExplode();
          try {
            final results = await yt.search.search(query)
                .timeout(const Duration(seconds: 5));
            final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie
                ? 'original_title' : 'original_name'] ?? '').toString().trim().toLowerCase();
            final localizedTitle = widget.item.title.toLowerCase();
            final matching = results.where((video) {
              final title = video.title.toLowerCase();
              final titleMatches = (originalTitle.isNotEmpty && title.contains(originalTitle)) ||
                  title.contains(localizedTitle);
              return titleMatches &&
                  (title.contains('trailer') || title.contains('teaser'));
            }).toList();
            candidateKeys.addAll(matching.map((video) => video.id.value));
            if (candidateKeys.isNotEmpty) videoKey = candidateKeys.first;
          } finally {
            yt.close();
          }
        }
      }
      if (!mounted) return;
      if (videoKey == null || videoKey.isEmpty) {
        throw Exception('Não foi encontrado um trailer no YouTube.');
      }
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmTrailerScreen(
          videoKey: videoKey!,
          fallbackVideoKeys: candidateKeys.skip(1).toList(),
          fallbackImageUrl: widget.item.backdrop.isNotEmpty
              ? widget.item.backdrop : widget.item.poster,
          wideLayout: widget.wideLayout,
          restorePortrait: MediaQuery.orientationOf(context) == Orientation.portrait,
        ),
      ));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _trailerBusy = false);
    }
  }

  Widget _mobileDetailNavigationBar(int currentTab) {
    const items = <(IconData, String, int)>[
      (Icons.home_rounded, 'Música', 0),
      (Icons.search_rounded, 'Pesquisa', 1),
      (Icons.live_tv_rounded, 'TV', 3),
      (Icons.movie_rounded, 'Filmes', 5),
      (Icons.tv_rounded, 'Séries', 6),
      (Icons.favorite_rounded, 'Favoritos', 7),
    ];
    return SafeArea(
      top: false,
      child: Container(
        height: 54,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0x99000000), Color(0xFF000000)],
            stops: [0.0, 0.48, 1.0],
          ),
        ),
        child: Row(children: [
          for (final item in items)
            Expanded(
              child: InkWell(
                onTap: widget.onNavigate == null ? null : () => widget.onNavigate!(item.$3),
                child: SizedBox(
                  height: 54,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(item.$1, size: 19, color: currentTab == item.$3 ? _accent : Colors.white54),
                      const SizedBox(height: 2),
                      Text(item.$2, maxLines: 1, style: TextStyle(
                        color: currentTab == item.$3 ? Colors.white : Colors.white54,
                        fontSize: 9,
                        fontWeight: currentTab == item.$3 ? FontWeight.w800 : FontWeight.w500,
                      )),
                    ],
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.wideLayout;
    final title = (_data?[widget.item.kind == KmMediaKind.movie ? 'title' : 'name'] ?? widget.item.title).toString();
    final overview = (_data?['overview'] ?? widget.item.overview).toString();
    final backdrop = (_data?['backdrop_path'] ?? widget.item.backdropPath)?.toString();
    final genres = (_data?['genres'] as List? ?? const []).whereType<Map>().map((e) => e['name'].toString()).join(' · ');
    final date = (_data?[widget.item.kind == KmMediaKind.movie ? 'release_date' : 'first_air_date'] ?? widget.item.date).toString();
    final cast = ((_data?['credits'] as Map?)?['cast'] as List? ?? const []).whereType<Map>().take(14).toList();
    final crew = ((_data?['credits'] as Map?)?['crew'] as List? ?? const [])
        .whereType<Map>()
        .where((person) => const ['Director', 'Writer', 'Screenplay', 'Creator'].contains(person['job']))
        .take(8).toList();
    final studioItems = widget.item.kind == KmMediaKind.movie
        ? (_data?['production_companies'] as List? ?? const [])
        : [...(_data?['networks'] as List? ?? const []), ...(_data?['created_by'] as List? ?? const [])];
    final studioNames = studioItems.whereType<Map>().map((e) => (e['name'] ?? '').toString()).where((e) => e.isNotEmpty).toSet().toList();
    final status = (_data?['status'] ?? '').toString();
    final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie ? 'original_title' : 'original_name'] ?? '').toString();
    final episodeRuntimes = (_data?['episode_run_time'] as List? ?? const []).whereType<num>().toList();
    final runtime = widget.item.kind == KmMediaKind.movie
        ? (_data?['runtime'] as num?)?.toInt()
        : (episodeRuntimes.isEmpty ? null : episodeRuntimes.first.toInt());
    final countries = (_data?['production_countries'] as List? ?? const []).whereType<Map>()
        .map((e) => (e['name'] ?? '').toString()).where((e) => e.isNotEmpty).toList();
    final recommendedRaw = ((_data?['recommendations'] as Map?)?['results'] as List?) ?? const [];
    final similarRaw = ((_data?['similar'] as Map?)?['results'] as List?) ?? const [];
    final relatedRaw = recommendedRaw.isNotEmpty ? recommendedRaw : similarRaw;
    final relatedItems = relatedRaw.whereType<Map>()
        .map((e) => KmMediaItem.fromJson(Map<String, dynamic>.from(e), widget.item.kind))
        .where((e) => e.id > 0 && e.title.isNotEmpty && e.id != widget.item.id)
        .take(14).toList();
    return Scaffold(
      backgroundColor: Colors.black,
      bottomNavigationBar: tv ? null : _mobileDetailNavigationBar(
        widget.item.kind == KmMediaKind.movie ? 5 : 6,
      ),
      body: Stack(children: [
      CustomScrollView(slivers: [
      // Em Android TV, a página de detalhe fica sem a barra de navegação.
      if (_loading)
        const SliverFillRemaining(child: Center(child: CircularProgressIndicator(color: _accent)))
      else ...[
      SliverToBoxAdapter(child: SizedBox(
        height: tv
            ? (MediaQuery.sizeOf(context).height * 0.62)
                .clamp(500.0, 640.0).toDouble()
            : 390,
        child: Stack(fit: StackFit.expand, children: [
        if (backdrop != null && backdrop.isNotEmpty) CachedNetworkImage(imageUrl: 'https://image.tmdb.org/t/p/original' + backdrop, fit: BoxFit.cover),
        const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x55000000), Colors.black]))),
        if (tv) const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight, colors: [Color(0xCC000000), Color(0x44000000), Colors.transparent], stops: [0.0, 0.48, 1.0]))),
        Positioned(left: tv ? 42 : 18, right: 18, bottom: 24, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white, fontFamily: 'Arial',
              fontSize: tv ? 44 : 25, fontWeight: FontWeight.w900,
              letterSpacing: tv ? -0.8 : 0,
              shadows: const [Shadow(color: Colors.black87, blurRadius: 1.2, offset: Offset(0, 0.6))])),
          const SizedBox(height: 8),
          Text([if (date.length >= 4) date.substring(0, 4), if (((_data?['vote_average'] as num?)?.toDouble() ?? 0) > 0) '★ ' + ((_data?['vote_average'] as num).toDouble()).toStringAsFixed(1), if (genres.isNotEmpty) genres].join('  ·  '), style: TextStyle(color: Colors.white70, fontSize: tv ? 15 : 12)),
          const SizedBox(height: 12),
          Wrap(spacing: 9, runSpacing: 8, children: [
            _Action(
              label: _playbackBusy ? 'A preparar…' : 'Play',
              icon: Icons.play_arrow_rounded,
              onTap: _playPrimary,
              disabled: _playbackBusy,
              autofocus: true,
            ),
            _Action(label: widget.isFavorite(widget.item) ? 'Adicionado' : 'Favoritos', icon: widget.isFavorite(widget.item) ? Icons.check_rounded : Icons.add_rounded,
              onTap: () { widget.onToggleFavorite(widget.item); setState(() {}); }),
            _Action(label: _trailerBusy ? 'A procurar...' : 'Trailer',
              icon: Icons.play_circle_outline, onTap: _trailer, disabled: _trailerBusy),
          ]),
        ])),
      ]))),
      SliverToBoxAdapter(child: Padding(
        padding: EdgeInsets.fromLTRB(tv ? 42 : 20, 22, tv ? 42 : 20, 12),
        child: Center(child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tv ? 1500 : 960),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Sinopse', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        Text(overview.isEmpty ? 'Sinopse indisponível em português.' : overview, style: const TextStyle(color: Colors.white70, height: 1.55, fontSize: 13)),
        if (_seasons.isNotEmpty) ...[
          const SizedBox(height: 26),
          const Text('Temporadas', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(
            height: tv ? 58 : 52,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _seasons.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final season = _seasons[i];
                final number = (season['season_number'] as num).toInt();
                return _Pill(
                  label: season['name'].toString(),
                  active: _season == number,
                  tv: tv,
                  onTap: () => _selectSeason(number),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          const Text('Episódios', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(
            height: tv ? 270 : 236,
            child: ListView.separated(
              cacheExtent: tv ? 760 : 560,
              scrollDirection: Axis.horizontal,
              itemCount: _episodes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) {
                final episode = _episodes[i];
                return _Episode(
                  e: episode,
                  tv: tv,
                  onPlay: _playbackBusy ? null : () => _playContent(
                    seasonNumber: _season,
                    episodeNumber: (episode['episode_number'] as num?)?.toInt(),
                    episodeTitle: (episode['name'] ?? 'Episódio').toString(),
                  ),
                );
              },
            ),
          ),
        ],
        if (relatedItems.isNotEmpty) ...[
          const SizedBox(height: 28),
          const Text('Relacionados', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(height: tv ? 255 : 220, child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: relatedItems.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) => KmMediaPoster(
              item: relatedItems[i], tv: tv, landscape: false,
              isFavorite: widget.isFavorite(relatedItems[i]),
              onToggleFavorite: () => widget.onToggleFavorite(relatedItems[i]),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KmMediaDetailsScreen(
                item: relatedItems[i], api: widget.api, wideLayout: widget.wideLayout,
                isFavorite: widget.isFavorite, onToggleFavorite: widget.onToggleFavorite,
                onNavigate: widget.onNavigate,
                onSettings: widget.onSettings,
              ))),
            ),
          )),
        ],
        if (crew.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text('Equipa', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: crew.map((person) {
            final name = (person['name'] ?? '').toString();
            final job = (person['job'] ?? '').toString();
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: _surface, borderRadius: BorderRadius.circular(9),
                border: Border.all(color: Colors.white10)),
              child: Text('$job · $name', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            );
          }).toList()),
        ],
        if (status.isNotEmpty || runtime != null || originalTitle.isNotEmpty || countries.isNotEmpty) ...[
          const SizedBox(height: 18),
          const Text('Informação adicional', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
          const SizedBox(height: 9),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (status.isNotEmpty) _Pill(label: status, active: false, onTap: () {}),
            if (runtime != null && runtime > 0) _Pill(label: widget.item.kind == KmMediaKind.movie ? '$runtime min' : '$runtime min/episódio', active: false, onTap: () {}),
            if (countries.isNotEmpty) _Pill(label: countries.take(3).join(' · '), active: false, onTap: () {}),
          ]),
          if (originalTitle.isNotEmpty && originalTitle.toLowerCase() != title.toLowerCase())
            Padding(padding: const EdgeInsets.only(top: 8), child: Text('Título original: $originalTitle', style: const TextStyle(color: Colors.white54, fontSize: 11))),
        ],
        if (cast.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Text('Atores', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(height: 148, child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: cast.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final person = cast[i];
              final name = (person['name'] ?? '').toString();
              final role = (person['character'] ?? '').toString();
              final photo = (person['profile_path'] ?? '').toString();
              return SizedBox(width: 92, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(width: 92, height: 102,
                  child: photo.isEmpty
                    ? const ColoredBox(color: _surface, child: Icon(Icons.person_outline_rounded, color: Colors.white30, size: 34))
                    : CachedNetworkImage(imageUrl: 'https://image.tmdb.org/t/p/w185' + photo, fit: BoxFit.cover))),
                const SizedBox(height: 6),
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                Text(role, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white54, fontSize: 9)),
              ]));
            },
          )),
        ],
        if (studioNames.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text(widget.item.kind == KmMediaKind.movie ? 'Estúdio / Produção' : 'Criadores / Canais', style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: studioNames.map((name) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(color: _surface, borderRadius: BorderRadius.circular(9), border: Border.all(color: Colors.white10)),
            child: Text(name, style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700)),
          )).toList()),
        ],
      ]))))),
      const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    ])]));
  }
}

class _KmDetailNavigationDelegate extends SliverPersistentHeaderDelegate {
  const _KmDetailNavigationDelegate({
    required this.tv,
    required this.currentTab,
    this.onNavigate,
    this.onSettings,
  });
  final bool tv;
  final int currentTab;
  final ValueChanged<int>? onNavigate;
  final VoidCallback? onSettings;
  @override double get minExtent => tv ? 74 : 52;
  @override double get maxExtent => minExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    const items = <(String, int)>[
      ('Música', 0), ('TV', 3), ('Filmes', 5), ('Séries', 6), ('Favoritos', 7),
    ];
    if (tv) {
      return Container(
        color: Colors.black,
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: 46, height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFF090909),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: _accent.withOpacity(.78), width: 1.35),
                ),
                child: const Text('KM', style: TextStyle(
                  color: Colors.white, fontSize: 18,
                  fontWeight: FontWeight.w900, letterSpacing: -1,
                )),
              ),
            ),
            Align(
              alignment: Alignment.center,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Focus(
                      canRequestFocus: true,
                      child: Builder(builder: (context) {
                        final focused = Focus.of(context).hasFocus;
                        return InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onTap: onNavigate == null ? null : () => onNavigate!(item.$2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            decoration: BoxDecoration(
                              color: currentTab == item.$2 ? Colors.white.withOpacity(.12) : Colors.transparent,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: focused ? _accent.withOpacity(.9) :
                                  currentTab == item.$2 ? _accent.withOpacity(.85) : Colors.white.withOpacity(.08),
                                width: focused ? 1.8 : 1,
                              ),
                            ),
                            child: Text(item.$1, style: TextStyle(
                              color: currentTab == item.$2 ? Colors.white : Colors.white70,
                              fontSize: 12,
                              fontWeight: currentTab == item.$2 ? FontWeight.w800 : FontWeight.w600,
                            )),
                          ),
                        );
                      }),
                    ),
                  ),
              ]),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'Pesquisa',
                  onPressed: onNavigate == null ? null : () => onNavigate!(1),
                  icon: Icon(Icons.search_rounded,
                    color: currentTab == 1 ? Colors.white : Colors.white70, size: 25),
                ),
                IconButton(
                  tooltip: 'Definições',
                  onPressed: onSettings,
                  icon: const Icon(Icons.tune_rounded, color: Colors.white70, size: 22),
                ),
              ]),
            ),
          ],
        ),
      );
    }
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: onNavigate == null ? null : () => onNavigate!(item.$2),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  decoration: BoxDecoration(
                    color: currentTab == item.$2 ? _accent.withOpacity(.18) : Colors.white.withOpacity(.045),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: currentTab == item.$2 ? _accent : Colors.white12),
                  ),
                  child: Text(item.$1, style: const TextStyle(
                    color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700,
                  )),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _KmDetailNavigationDelegate oldDelegate) =>
      oldDelegate.tv != tv || oldDelegate.currentTab != currentTab ||
      oldDelegate.onNavigate != onNavigate || oldDelegate.onSettings != onSettings;
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.active, required this.onTap, this.tv = false});
  final String label; final bool active; final VoidCallback onTap; final bool tv;
  @override Widget build(BuildContext context) => Builder(builder: (itemContext) =>
    Focus(
      canRequestFocus: true,
      onFocusChange: (focused) {
        if (focused && tv) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
              itemContext, alignment: 0.42,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
            ));
          });
        }
      },
      child: Builder(builder: (context) {
        final focused = Focus.of(context).hasFocus;
        return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(24), child: AnimatedContainer(duration: const Duration(milliseconds: 130), padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          decoration: BoxDecoration(color: active ? _accent.withOpacity(.17) : Colors.white.withOpacity(.045), borderRadius: BorderRadius.circular(24), border: Border.all(color: focused ? _accent : active ? _accent.withOpacity(.6) : Colors.white12, width: focused ? 2 : 1)),
          child: Text(label, style: TextStyle(color: active ? Colors.white : Colors.white70, fontSize: 13, fontWeight: FontWeight.w800))));
      }),
    ),
  );
}

void _ensureMediaPosterVisible(BuildContext context) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final target = context.findRenderObject();
    final scrollable = Scrollable.maybeOf(context);
    if (target is! RenderBox || !target.attached || scrollable == null) return;
    final viewportObject = scrollable.context.findRenderObject();
    if (viewportObject is! RenderBox || !viewportObject.attached) return;
    final targetRect = target.localToGlobal(Offset.zero) & target.size;
    final viewportRect = viewportObject.localToGlobal(Offset.zero) & viewportObject.size;
    if (targetRect.left < viewportRect.left - 2 ||
        targetRect.right > viewportRect.right + 2 ||
        targetRect.top < viewportRect.top - 2 ||
        targetRect.bottom > viewportRect.bottom + 2) {
      unawaited(Scrollable.ensureVisible(
        context,
        alignment: 0.42,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
      ));
    }
  });
}

class KmMediaPoster extends StatelessWidget {
  const KmMediaPoster({required this.item, required this.tv, required this.onTap, required this.isFavorite, required this.onToggleFavorite, this.landscape = false, this.expand = false});
  final KmMediaItem item; final bool tv; final VoidCallback onTap; final bool isFavorite; final VoidCallback onToggleFavorite; final bool landscape; final bool expand;
  @override Widget build(BuildContext context) => SizedBox(width: expand ? double.infinity : (landscape ? (tv ? 280 : 205) : (tv ? 165 : 128)), height: landscape ? (tv ? 150 : 112) : null, child: Builder(builder: (itemContext) => Focus(canRequestFocus: true, onFocusChange: (focused) {
    if (focused && tv) _ensureMediaPosterVisible(itemContext);
  }, onKeyEvent: (node, event) {
    // The poster also contains a separately focusable favourite button.
    // Only activate the poster when it owns primary focus.
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (event is KeyDownEvent && (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA || event.logicalKey == LogicalKeyboardKey.space)) {
      onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    final imageUrl = landscape && item.backdrop.isNotEmpty
        ? (tv && item.backdropPath != null
            ? 'https://image.tmdb.org/t/p/original${item.backdropPath}'
            : item.backdrop)
        : (item.posterPath != null
            ? 'https://image.tmdb.org/t/p/w1280${item.posterPath}'
            : item.poster);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final targetWidth = landscape ? (tv ? 280.0 : 205.0) : (tv ? 165.0 : 128.0);
    return GestureDetector(onTap: onTap, child: AnimatedContainer(
      duration: const Duration(milliseconds: 180), curve: Curves.easeOutCubic,
      transform: Matrix4.identity()..scale(focused ? 1.065 : 1.0), transformAlignment: Alignment.center,
      decoration: BoxDecoration(
        color: focused ? _accent.withOpacity(.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: focused ? _accent : Colors.white10,
          width: focused ? 2.5 : 1),
        boxShadow: focused ? [
          BoxShadow(color: _accent.withOpacity(.58), blurRadius: 24, spreadRadius: 1.5),
        ] : const []),
      child: ClipRRect(borderRadius: BorderRadius.circular(11), child: Stack(fit: StackFit.expand, children: [
        if (imageUrl.isNotEmpty) CachedNetworkImage(
          imageUrl: imageUrl, fit: BoxFit.cover,
          // Use the same high-resolution TMDb source and decode scale on
          // mobile and TV; cache dimensions remain tied to the visible card.
          memCacheWidth: (targetWidth * pixelRatio * 2).round(),
          memCacheHeight: ((landscape ? (tv ? 150.0 : 112.0) : targetWidth * 1.48) * pixelRatio * 2).round(),
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: const Duration(milliseconds: 80),
          errorWidget: (_, __, ___) => _fallback(),
        ) else _fallback(),
        Align(alignment: Alignment.bottomCenter, child: Container(height: landscape ? 58 : 70, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87])))),
        Positioned(left: 7, right: 7, bottom: 8, child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontFamily: 'Arial', fontSize: 11, fontWeight: FontWeight.w800, shadows: [Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 0.5))]))),
        if (item.rating > 0) Positioned(left: 7, top: 7, child: Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(7)), child: Text('★ ' + item.rating.toStringAsFixed(1), style: const TextStyle(color: Colors.white, fontSize: 9)))),
        Positioned(right: 3, top: 2, child: Material(
          color: Colors.black.withOpacity(.62), shape: const CircleBorder(),
          child: IconButton(
            tooltip: isFavorite ? 'Remover dos favoritos' : 'Guardar',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            onPressed: onToggleFavorite,
            icon: Icon(isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: isFavorite ? _accent : Colors.white, size: 17),
          ),
        )),
      ]))));
  }))));
  Widget _fallback() => Container(color: _surface, child: const Icon(Icons.movie_outlined, color: Colors.white24, size: 38));
}

class _Hero extends StatefulWidget {
  const _Hero({required this.items, required this.tv, required this.onTap});
  final List<KmMediaItem> items;
  final bool tv;
  final ValueChanged<KmMediaItem> onTap;

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> {
  int _index = 0;
  Timer? _advance;

  @override
  void initState() {
    super.initState();
    _startAutoAdvance();
  }

  @override
  void didUpdateWidget(covariant _Hero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index >= widget.items.length) _index = 0;
    if (oldWidget.items.length != widget.items.length) _startAutoAdvance();
  }

  void _startAutoAdvance() {
    _advance?.cancel();
    if (widget.items.length < 2) return;
    _advance = Timer.periodic(Duration(seconds: widget.tv ? 7 : 9), (_) {
      if (mounted) setState(() => _index = (_index + 1) % widget.items.length);
    });
  }

  void _move(int delta) {
    if (widget.items.length < 2) return;
    setState(() => _index = (_index + delta + widget.items.length) % widget.items.length);
    _startAutoAdvance();
  }

  @override
  void dispose() {
    _advance?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final item = widget.items[_index];
    final tv = widget.tv;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tv ? 34 : 18, vertical: 10),
      child: SizedBox(
        height: tv
            ? (MediaQuery.sizeOf(context).height * 0.62)
                .clamp(500.0, 640.0).toDouble()
            : (MediaQuery.sizeOf(context).height * 0.46)
                .clamp(280.0, 390.0).toDouble(),
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) {
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                _move(-1);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                _move(1);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.select ||
                  event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                widget.onTap(item);
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => widget.onTap(item),
              child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 450),
                  child: item.backdrop.isNotEmpty
                      ? CachedNetworkImage(
                          key: ValueKey(item.backdrop),
                          imageUrl: item.backdrop,
                          fit: BoxFit.cover,
                        )
                      : Container(key: ValueKey(item.id), color: _surface),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: tv ? Alignment.centerRight : Alignment.topCenter,
                      end: tv ? Alignment.centerLeft : Alignment.bottomCenter,
                      colors: tv
                          ? [Colors.transparent, Colors.black87]
                          : [Colors.black12, Colors.transparent, Colors.black87],
                      stops: tv ? [0.05, 1] : [0, 0.28, 1],
                    ),
                  ),
                ),
                Align(
                  alignment: tv ? Alignment.centerLeft : Alignment.bottomLeft,
                  child: Padding(
                    padding: EdgeInsets.all(tv ? 28 : 18),
                    child: SizedBox(
                      width: tv ? 620 : (MediaQuery.sizeOf(context).width * 0.84).clamp(220.0, 380.0).toDouble(),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('EM DESTAQUE', style: TextStyle(
                            color: _accent, fontSize: 10,
                            fontWeight: FontWeight.w900, letterSpacing: 1.4,
                          )),
                          const SizedBox(height: 8),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: Text(item.title, key: ValueKey(item.id),
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.white, fontFamily: 'Arial',
                                fontSize: tv ? 46 : 24, fontWeight: FontWeight.w900,
                                shadows: const [Shadow(color: Colors.black87, blurRadius: 1.2, offset: Offset(0, 0.6))])),
                          ),
                          const SizedBox(height: 7),
                          Text([
                            item.year,
                            if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
                          ].where((s) => s.isNotEmpty).join(' · '),
                            style: TextStyle(color: Colors.white70, fontSize: tv ? 13 : 11)),
                          const SizedBox(height: 10),
                          Text(item.overview, maxLines: tv ? 3 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.35)),
                          const SizedBox(height: 14),
                          _Action(label: 'Ver detalhes', icon: Icons.play_arrow_rounded,
                            onTap: () => widget.onTap(item), autofocus: true),
                          const SizedBox(height: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.label, required this.icon, required this.onTap, this.disabled = false, this.autofocus = false});
  final String label; final IconData icon; final VoidCallback onTap; final bool disabled, autofocus;
  @override Widget build(BuildContext context) => Focus(autofocus: autofocus, canRequestFocus: !disabled, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    return InkWell(onTap: disabled ? null : onTap, borderRadius: BorderRadius.circular(24), child: AnimatedContainer(duration: const Duration(milliseconds: 120), padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      decoration: BoxDecoration(color: focused ? _accent : Colors.white.withOpacity(.08), borderRadius: BorderRadius.circular(24), border: Border.all(color: focused ? Colors.white : Colors.white24, width: focused ? 2 : 1)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 21, color: disabled ? Colors.white24 : Colors.white), const SizedBox(width: 7), Text(label, style: TextStyle(color: disabled ? Colors.white30 : Colors.white, fontWeight: FontWeight.w800, fontSize: 13))])));
  }));
}

class _Episode extends StatelessWidget {
  const _Episode({required this.e, required this.tv, this.onPlay});
  final Map<String, dynamic> e;
  final bool tv;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final still = (e['still_path'] ?? '').toString();
    final enabled = onPlay != null;
    return SizedBox(
      // Fit the still and text inside the fixed-height episode rail.
      // The former 380px TV card caused a vertical RenderFlex overflow.
      width: tv ? 340 : 280,
      child: Builder(builder: (itemContext) => Focus(
        canRequestFocus: enabled,
        onFocusChange: (focused) {
          if (focused && tv && enabled) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
                itemContext, alignment: 0.5,
                duration: const Duration(milliseconds: 190),
                curve: Curves.easeOutCubic,
              ));
            });
          }
        },
        onKeyEvent: (_, event) {
          if (enabled && event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.select ||
               event.logicalKey == LogicalKeyboardKey.enter ||
               event.logicalKey == LogicalKeyboardKey.numpadEnter ||
               event.logicalKey == LogicalKeyboardKey.gameButtonA ||
               event.logicalKey == LogicalKeyboardKey.space)) {
            onPlay!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Builder(builder: (context) {
          final focused = Focus.of(context).hasFocus;
          return InkWell(
            onTap: onPlay,
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 130),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: focused ? _accent.withOpacity(.16) : _surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: focused ? Colors.white : Colors.white12,
                  width: focused ? 2.6 : 1,
                ),
                boxShadow: focused ? [
                  BoxShadow(color: _accent.withOpacity(.32), blurRadius: 16, spreadRadius: 1),
                ] : const [],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: still.isEmpty
                          ? const ColoredBox(
                              color: Colors.black26,
                              child: Icon(Icons.live_tv, color: Colors.white30, size: 34),
                            )
                          : CachedNetworkImage(
                              imageUrl: 'https://image.tmdb.org/t/p/w500' + still,
                              fit: BoxFit.cover,
                              memCacheWidth: ((tv ? 640 : 480) * MediaQuery.devicePixelRatioOf(context)).round(),
                              memCacheHeight: ((tv ? 360 : 270) * MediaQuery.devicePixelRatioOf(context)).round(),
                              fadeInDuration: const Duration(milliseconds: 120),
                              fadeOutDuration: const Duration(milliseconds: 80),
                              errorWidget: (_, __, ___) => const ColoredBox(
                                color: _surface,
                                child: Icon(Icons.live_tv, color: Colors.white30, size: 34),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    'E' + (e['episode_number'] ?? '').toString() + ' · ' +
                        (e['name'] ?? 'Episódio').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: tv ? 13 : 12,
                       height: 1.15,
                     ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    (e['overview'] ?? '').toString().isEmpty
                        ? 'Selecionar para reproduzir'
                        : (e['overview'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10, height: 1.2),
                  ),
                ],
              ),
            ),
          );
        }),
      )),
    );
  }
}



class _KmMediaPlayerPreferences {
  static Future<void> _queue = Future.value();
  static Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/km_cache');
      if (!await directory.exists()) await directory.create(recursive: true);
      return File('${directory.path}/media_player_preferences.json');
    } catch (_) { return null; }
  }

  static Future<Map<String, dynamic>> load() async {
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> save(Map<String, dynamic> value) async {
    _queue = _queue.then((_) async {
      try {
        final file = await _file();
        if (file == null) return;
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(jsonEncode(value), flush: true);
        await temporary.rename(file.path);
      } catch (_) {
        // Preference persistence must never interrupt playback.
      }
    });
    await _queue;
  }
}

class KmMediaPlayerScreen extends StatefulWidget {
  const KmMediaPlayerScreen({
    super.key,
    required this.title,
    required this.streams,
    this.additionalSubtitles,
    this.preferredAudioLanguage = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String title;
  final List<KmMediaStream> streams;
  final Future<List<KmMediaSubtitle>>? additionalSubtitles;
  final String preferredAudioLanguage;
  final bool wideLayout;
  final bool restorePortrait;

  @override
  State<KmMediaPlayerScreen> createState() => _KmMediaPlayerScreenState();
}

class _KmMediaPlayerScreenState extends State<KmMediaPlayerScreen> {
  static const MethodChannel _channel = MethodChannel('km.newpipe/extractor');
  Timer? _pollTimer;
  Timer? _hideTimer;
  Timer? _bufferingTimer;
  late List<KmMediaStream> _streams;
  int _sourceIndex = 0;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _playing = false;
  bool _playWhenReady = false;
  bool _buffering = true;
  bool _starting = true;
  bool _controlsVisible = true;
  bool _switching = false;
  bool _sourcePromptOpen = false;
  bool _sourcePromptShown = false;
  bool _lateSubtitleRestartPending = false;
  String? _error;
  KmMediaSubtitle? _selectedSubtitle;
  double _subtitleSize = 0.052;
  double _playbackSpeed = 1.0;
  double _playerVolume = 1.0;
  String _videoResizeMode = 'fit';
  String _preferredSubtitleLanguage = '';
  String _preferredAudioTrack = '';
  final FocusNode _playPauseFocusNode = FocusNode(debugLabel: 'KM movie player play pause');

  @override
  void initState() {
    super.initState();
    _streams = List<KmMediaStream>.of(widget.streams);
    _selectedSubtitle = _preferredSubtitleFor(_streams.first);
    _loadAdditionalSubtitles();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Only a portrait Android session is rotated for films/episodes. The
      // original orientation is restored when the player route closes.
      if (defaultTargetPlatform == TargetPlatform.android &&
          !widget.wideLayout && widget.restorePortrait) {
        _forcedLandscape = true;
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await _restorePlayerPreferences();
      if (mounted) await _startAt(0);
    });
    _pollTimer = Timer.periodic(const Duration(milliseconds: 650), (_) => _refreshState());
    _scheduleHide();
  }

  void _loadAdditionalSubtitles() {
    final future = widget.additionalSubtitles;
    if (future == null) return;
    unawaited(future.then((additional) {
      if (!mounted || additional.isEmpty) return;
      KmMediaSubtitle? preferred;
      setState(() {
        _streams = _streams.map((stream) {
          final unique = <String, KmMediaSubtitle>{
            for (final subtitle in stream.subtitles) subtitle.url: subtitle,
          };
          for (final subtitle in additional) {
            unique.putIfAbsent(subtitle.url, () => subtitle);
          }
          return KmMediaStream(
            name: stream.name,
            title: stream.title,
            url: stream.url,
            quality: stream.quality,
            qualityHeight: stream.qualityHeight,
            addon: stream.addon,
            subtitles: unique.values.toList(),
            requestHeaders: stream.requestHeaders,
            torrentUri: stream.torrentUri,
            infoHash: stream.infoHash,
            fileIndex: stream.fileIndex,
            seedCount: stream.seedCount,
            originalAudio: stream.originalAudio,
          );
        }).toList();
        if (_selectedSubtitle == null && _preferredSubtitleLanguage != 'off') {
          preferred = _preferredSubtitleFor(_streams[_sourceIndex]);
          _selectedSubtitle = preferred;
        }
      });
      if (preferred != null) {
        if (_switching) {
          _lateSubtitleRestartPending = true;
        } else if (!_starting && _error == null) {
          unawaited(_startAt(
            _sourceIndex,
            startPositionMs: _positionMs,
            playWhenReady: _playWhenReady,
          ));
        }
      }
    }).catchError((_) {}));
  }

  bool _forcedLandscape = false;

  Future<void> _restorePlayerPreferences() async {
    final saved = await _KmMediaPlayerPreferences.load();
    if (!mounted) return;
    _subtitleSize = ((saved['subtitleSize'] as num?)?.toDouble() ?? 0.052).clamp(0.035, 0.085).toDouble();
    _playbackSpeed = ((saved['playbackSpeed'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 2.0).toDouble();
    _playerVolume = ((saved['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0).toDouble();
    _videoResizeMode = (saved['videoResizeMode'] ?? 'fit').toString();
    _preferredSubtitleLanguage = (saved['subtitleLanguage'] ?? '').toString();
    _preferredAudioTrack = (saved['audioTrack'] ?? '').toString();
    final stream = _streams.first;
    _selectedSubtitle = _preferredSubtitleFor(stream);
    setState(() {});
  }

  Future<void> _savePlayerPreferences() async {
    await _KmMediaPlayerPreferences.save({
      'subtitleSize': _subtitleSize,
      'playbackSpeed': _playbackSpeed,
      'volume': _playerVolume,
      'videoResizeMode': _videoResizeMode,
      'subtitleLanguage': _preferredSubtitleLanguage,
      'audioTrack': _preferredAudioTrack,
    });
  }

  Future<void> _applySavedAudioTrack() async {
    if (_preferredAudioTrack.trim().isEmpty) return;
    try {
      final tracks = await _channel.invokeListMethod<dynamic>('audioTracksNative') ?? [];
      final wanted = _preferredAudioTrack.toLowerCase().split('|');
      for (final raw in tracks) {
        if (raw is! Map) continue;
        final language = (raw['language'] ?? '').toString().toLowerCase();
        final label = (raw['label'] ?? '').toString().toLowerCase();
        if (wanted.any((part) => part.isNotEmpty && (language == part || label.contains(part)))) {
          await _channel.invokeMethod('selectAudioTrackNative', {
            'groupIndex': raw['groupIndex'], 'trackIndex': raw['trackIndex'],
          });
          return;
        }
      }
    } catch (_) {}
  }

  KmMediaSubtitle? _preferredSubtitleFor(KmMediaStream stream) {
    if (_preferredSubtitleLanguage == 'off') return null;
    final subtitles = stream.subtitles;
    if (_preferredSubtitleLanguage.isNotEmpty) {
      final wanted = _preferredSubtitleLanguage.toLowerCase();
      for (final subtitle in subtitles) {
        if ((subtitle.lang ?? '').toLowerCase() == wanted ||
            subtitle.language.toLowerCase() == wanted) return subtitle;
      }
    }
    // Portuguese is the default subtitle language for KM.
    // If OpenSubtitles has no Portuguese match, leave subtitles off and
    // preserve every available OpenSubtitles result in the selection menu.
    for (final subtitle in subtitles) {
      final language = (subtitle.lang ?? '').toLowerCase().replaceAll('_', '-');
      final label = subtitle.language.toLowerCase();
      if (language == 'pt' || language == 'por' ||
          language == 'pt-br' || language == 'pt-pt' ||
          label.contains('portuguese') || label.contains('português')) {
        return subtitle;
      }
    }
    return null;
  }

  String _subtitleMime(KmMediaSubtitle subtitle) {
    final format = (subtitle.format ?? subtitle.url.split('?').first.split('.').last).toLowerCase();
    if (format == 'vtt' || format == 'webvtt') return 'text/vtt';
    if (format == 'ttml' || format == 'xml') return 'application/ttml+xml';
    return 'application/x-subrip';
  }

  void _watchBuffering(bool buffering) {
    if (!buffering) {
      _bufferingTimer?.cancel();
      _bufferingTimer = null;
      _sourcePromptShown = false;
      return;
    }
    if (_bufferingTimer != null || _sourcePromptShown) return;
    _bufferingTimer = Timer(const Duration(seconds: 20), () {
      _bufferingTimer = null;
      if (!mounted || !_buffering || _sourcePromptShown || _switching) return;
      _sourcePromptShown = true;
      if (_sourceIndex + 1 < _streams.length) {
        // A source that remains stalled after becoming ready is treated as
        // unhealthy; automatically continue to the next ranked source.
        unawaited(_startAt(
          _sourceIndex + 1,
          startPositionMs: _positionMs,
          playWhenReady: true,
        ));
      } else {
        _showSources();
      }
    });
  }

  Future<void> _startAt(int index, {int startPositionMs = 0, bool playWhenReady = true}) async {
    if (index < 0 || index >= _streams.length || _switching) return;
    if (!mounted) return;
    final requestedSourceChanged = index != _sourceIndex;
    _switching = true;
    _sourcePromptShown = false;
    _bufferingTimer?.cancel();
    _bufferingTimer = null;
    setState(() {
      _sourceIndex = index;
      _starting = true;
      _buffering = true;
      _playWhenReady = playWhenReady;
      _error = null;
    });
    String lastError = 'A fonte não respondeu a tempo.';
    for (var candidate = index; candidate < _streams.length; candidate++) {
      final stream = _streams[candidate];
      if (!stream.isDirectHttp && !stream.isTorrent) continue;
      try {
        if (!mounted) { _switching = false; return; }
        setState(() {
          _sourceIndex = candidate;
          if (requestedSourceChanged || candidate != index) {
            _selectedSubtitle = _preferredSubtitleFor(stream);
          }
        });
        // A fallback candidate is about to be started with the newly loaded
        // subtitle list, so it no longer needs a second restart afterwards.
        if (candidate > index) _lateSubtitleRestartPending = false;
        final args = <String, dynamic>{
          'preferredAudioLanguage': widget.preferredAudioLanguage,
          'startPositionMs': startPositionMs,
          'playWhenReady': playWhenReady,
        };
        if (stream.isTorrent) {
          args.addAll({
            'torrentUri': stream.torrentUri,
            'fileIndex': stream.fileIndex ?? -1,
          });
        } else {
          final playbackUrl = stream.url!;
          args.addAll({
            'videoUrl': playbackUrl,
            'videoMimeType': playbackUrl.toLowerCase().contains('.m3u8')
                ? 'application/x-mpegURL'
                : '',
            'headers': stream.requestHeaders,
            'useYoutubeHeaders': false,
          });
        }
        final subtitle = _selectedSubtitle;
        if (subtitle != null) {
          args.addAll({
            'subtitleUrl': subtitle.url,
            'subtitleMimeType': _subtitleMime(subtitle),
            'subtitleLanguage': subtitle.lang ?? 'por',
            'subtitleLabel': subtitle.language,
          });
        }
        if (stream.isTorrent) {
          await _channel.invokeMethod('playTorrentNative', args)
              .timeout(const Duration(seconds: 12));
        } else {
          await _channel.invokeMethod('playNative', args)
              .timeout(const Duration(seconds: 12));
        }
        // READY only means that ExoPlayer accepted the media. Keep the
        // loading state until an actual video frame has been rendered.
        final readyDeadline = DateTime.now().add(
          stream.isTorrent ? const Duration(seconds: 30) : const Duration(seconds: 10),
        );
        Map<String, dynamic>? readyState;
        while (DateTime.now().isBefore(readyDeadline)) {
          if (!mounted) { _switching = false; return; }
          final state = await _channel
              .invokeMapMethod<String, dynamic>('nativeState')
              .timeout(const Duration(seconds: 2));
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          if (state?['ready'] == true) {
            readyState = state;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        if (readyState == null) {
          throw TimeoutException('O servidor não ficou pronto a tempo.');
        }

        final frameDeadline = DateTime.now().add(
          stream.isTorrent ? const Duration(seconds: 10) : const Duration(seconds: 8),
        );
        Map<String, dynamic>? frameState;
        while (DateTime.now().isBefore(frameDeadline)) {
          if (!mounted) { _switching = false; return; }
          final state = await _channel
              .invokeMapMethod<String, dynamic>('nativeState')
              .timeout(const Duration(seconds: 2));
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          final width = (state?['videoWidth'] as num?)?.toInt() ?? 0;
          final height = (state?['videoHeight'] as num?)?.toInt() ?? 0;
          if (state?['renderedFirstFrame'] == true && width > 0 && height > 0) {
            frameState = state;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        if (frameState == null) {
          throw TimeoutException('A fonte não apresentou a primeira imagem.');
        }
        if (!mounted) { _switching = false; return; }
        setState(() {
          _starting = false;
          _buffering = frameState?['buffering'] == true;
          _playing = frameState?['playing'] == true;
          _playWhenReady = frameState?['playWhenReady'] == true;
          _positionMs = (frameState?['positionMs'] as num?)?.toInt() ?? startPositionMs;
          _durationMs = (frameState?['durationMs'] as num?)?.toInt() ?? 0;
          _error = null;
        });
        await _channel.invokeMethod('setSubtitleSize', {'size': _subtitleSize}).catchError((_) {});
        await _channel.invokeMethod('setPlaybackSpeedNative', {'speed': _playbackSpeed}).catchError((_) {});
        await _channel.invokeMethod('setVolumeNative', {'volume': _playerVolume}).catchError((_) {});
        await _channel.invokeMethod('setVideoResizeModeNative', {'mode': _videoResizeMode}).catchError((_) {});
        await _applySavedAudioTrack();
        _switching = false;
        _watchBuffering(_buffering);
        _scheduleHide();
        if (_lateSubtitleRestartPending && _selectedSubtitle != null) {
          _lateSubtitleRestartPending = false;
          final resumePosition = _positionMs;
          final resumePlayback = _playWhenReady;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(_startAt(
                _sourceIndex,
                startPositionMs: resumePosition,
                playWhenReady: resumePlayback,
              ));
            }
          });
        }
        return;
      } catch (error) {
        if (!mounted) { _switching = false; return; }
        lastError = error.toString().replaceFirst('Exception: ', '');
      }
    }
    if (mounted) {
      setState(() {
        _starting = false;
        _buffering = false;
        _playing = false;
        _playWhenReady = false;
        _error = 'Não foi possível iniciar nenhuma fonte compatível. $lastError';
      });
    }
    _switching = false;
    _lateSubtitleRestartPending = false;
    _watchBuffering(false);
    if (mounted) await _showSources();
  }

  Future<void> _refreshState() async {
    if (!mounted || _switching) return;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted || state == null) return;
      final error = (state['error'] ?? '').toString();
      if (error.isNotEmpty && !_starting) {
        _bufferingTimer?.cancel();
        _bufferingTimer = null;
        setState(() => _error = 'A ligação foi interrompida: $error');
        // If a source fails after playback has started, try the next
        // compatible source automatically. Preserve the current position
        // and the player's play/pause intent.
        if (_sourceIndex + 1 < _streams.length) {
          await _startAt(
            _sourceIndex + 1,
            startPositionMs: _positionMs,
            playWhenReady: state['playWhenReady'] == true,
          );
        } else if (!_sourcePromptShown) {
          _sourcePromptShown = true;
          await _showSources();
        }
        return;
      }
      setState(() {
        _playing = state['playing'] == true;
        _playWhenReady = state['playWhenReady'] == true;
        _buffering = state['buffering'] == true;
        _positionMs = (state['positionMs'] as num?)?.toInt() ?? _positionMs;
        _durationMs = (state['durationMs'] as num?)?.toInt() ?? _durationMs;
      });
      _watchBuffering(_buffering);
    } catch (_) {}
  }

  Future<void> _togglePlayback() async {
    try {
      if (_playWhenReady) {
        await _channel.invokeMethod('pauseNative');
      } else {
        await _channel.invokeMethod('resumeNative');
      }
      _revealControls();
      await _refreshState();
      if (_playWhenReady) _scheduleHide();
    } catch (_) {}
  }

  Future<void> _seekTo(int position) async {
    if (!mounted) return;
    // The native player queues seeks until ExoPlayer publishes a real timeline.
    // Keep remote fast-forward/rewind responsive even during initial buffering,
    // without inventing a duration that could clamp the target back to zero.
    final safe = (_durationMs > 0
        ? position.clamp(0, _durationMs)
        : position.clamp(0, 0x7fffffff)).toInt();
    try {
      await _channel.invokeMethod('seekNative', {'positionMs': safe});
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted) return;
      final actual = (state?['positionMs'] as num?)?.toInt();
      final duration = (state?['durationMs'] as num?)?.toInt() ?? _durationMs;
      setState(() {
        _positionMs = actual != null && (actual - safe).abs() < 2500
            ? actual
            : safe;
        if (duration > 0) _durationMs = duration;
      });
    } catch (_) {}
  }

  Future<void> _selectSource(int selected) async {
    if (!mounted || selected < 0 || selected >= _streams.length) return;

    // Read ExoPlayer immediately before switching. The Flutter "playing"
    // flag can be false while a stream is buffering even though playback
    // is still requested; using it here could make the newly selected source
    // appear not to have switched because it starts paused.
    var resumePosition = _positionMs;
    var resumePlayback = _playWhenReady;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      final nativePosition = (state?['positionMs'] as num?)?.toInt();
      if (nativePosition != null && nativePosition >= 0) {
        resumePosition = nativePosition;
      }
      if (state != null && state['playWhenReady'] is bool) {
        resumePlayback = state['playWhenReady'] == true;
      }
    } catch (_) {
      // Keep the last Flutter snapshot if the native state is temporarily unavailable.
    }
    if (!mounted) return;
    setState(() {
      _positionMs = resumePosition;
      _playWhenReady = resumePlayback;
    });
    // Selecting the current row is also a useful explicit retry.
    await _startAt(selected, startPositionMs: resumePosition, playWhenReady: resumePlayback);
  }

  Future<void> _showSources() async {
    if (!mounted || _sourcePromptOpen) return;
    _sourcePromptOpen = true;
    int? selected;
    try {
      selected = await showModalBottomSheet<int>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => FractionallySizedBox(
          heightFactor: 0.78,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 20),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Text('Escolher servidor', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                ),
                for (var i = 0; i < _streams.length; i++)
                  Card(
                    color: i == _sourceIndex ? _accent.withOpacity(0.16) : const Color(0xFF202020),
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      autofocus: i == _sourceIndex,
                      selected: i == _sourceIndex,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      leading: Icon(
                        i == _sourceIndex ? Icons.radio_button_checked : Icons.play_circle_outline_rounded,
                        color: i == _sourceIndex ? _accent : Colors.white70,
                      ),
                      title: Text(
                        _streams[i].name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '${_streams[i].quality} · ${_streams[i].addon}'
                        '${_streams[i].seedCount == null ? '' : ' · ${_streams[i].seedCount} seeds'}'
                        '${_streams[i].originalAudio ? ' · Áudio original' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                      trailing: i == _sourceIndex
                          ? const Icon(Icons.check_circle_rounded, color: _accent)
                          : const Icon(Icons.chevron_right_rounded, color: Colors.white38),
                      onTap: () => Navigator.pop(sheetContext, i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    } finally {
      _sourcePromptOpen = false;
    }
    if (!mounted || selected == null) return;
    await _selectSource(selected);
  }

  Future<void> _showSubtitles() async {
    var sheetSubtitleSize = _subtitleSize;
    final availableSubtitles = _streams[_sourceIndex].subtitles;
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(builder: (context, setSheetState) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, 10),
            child: Text('Legendas', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          ListTile(
            autofocus: true,
            leading: Icon(_selectedSubtitle == null ? Icons.radio_button_checked : Icons.radio_button_off, color: Colors.white),
            title: const Text('Sem legendas', style: TextStyle(color: Colors.white)),
            onTap: () => Navigator.pop(context, ''),
          ),
          for (final subtitle in availableSubtitles)
            ListTile(
              leading: Icon(subtitle.url == _selectedSubtitle?.url ? Icons.radio_button_checked : Icons.radio_button_off, color: subtitle.url == _selectedSubtitle?.url ? _accent : Colors.white54),
              title: Text(subtitle.language, style: const TextStyle(color: Colors.white)),
              onTap: () => Navigator.pop(context, subtitle.url),
            ),
          const Divider(color: Colors.white12, height: 24),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Expanded(child: Text('Tamanho da letra', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700))), Text('${(sheetSubtitleSize * 100).round()}%', style: const TextStyle(color: Colors.white70))]),
            Slider(value: sheetSubtitleSize, min: 0.035, max: 0.085, divisions: 10, activeColor: _accent,
              onChanged: (value) {
                setSheetState(() => sheetSubtitleSize = value);
                setState(() => _subtitleSize = value);
                _channel.invokeMethod('setSubtitleSize', {'size': value}).catchError((_) {});
                unawaited(_savePlayerPreferences());
              }),
            const Text('Pré-visualização Arial', style: TextStyle(fontFamily: 'Arial', color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
          ])),
        ],
      ))),
    );
    if (selected == null) return;
    final next = selected.isEmpty
        ? null
        : availableSubtitles.firstWhere((subtitle) => subtitle.url == selected);
    if (next?.url == _selectedSubtitle?.url) return;
    final old = _selectedSubtitle;
    setState(() {
      _selectedSubtitle = next;
      _preferredSubtitleLanguage = next == null ? 'off' : (next.lang ?? next.language);
    });
    unawaited(_savePlayerPreferences());
    await _startAt(_sourceIndex, startPositionMs: _positionMs, playWhenReady: _playing);
    if (_error != null && mounted) setState(() => _selectedSubtitle = old);
  }

  Future<void> _showAudioTracks() async {
    try {
      final tracks = await _channel.invokeListMethod<dynamic>('audioTracksNative') ?? [];
      if (!mounted) return;
      if (tracks.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Esta fonte não disponibiliza faixas de áudio selecionáveis.')),
        );
        return;
      }
      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        builder: (context) => SafeArea(child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
            for (final item in tracks)
              ListTile(
                autofocus: item == tracks.first,
                leading: Icon(item['selected'] == true ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: item['selected'] == true ? _accent : Colors.white54),
                title: Text('${item['language']} · ${item['label']}', style: const TextStyle(color: Colors.white)),
                subtitle: Text(((item['channels'] as num?) ?? 0) > 0 ? '${item['channels']} canais' : 'Faixa de áudio',
                    style: const TextStyle(color: Colors.white54)),
                onTap: () => Navigator.pop(context, Map<String, dynamic>.from(item as Map)),
              ),
          ],
        )),
      );
      if (selected == null) return;
      await _channel.invokeMethod('selectAudioTrackNative', {
        'groupIndex': selected['groupIndex'], 'trackIndex': selected['trackIndex'],
      });
      _preferredAudioTrack = '${selected['language'] ?? ''}|${selected['label'] ?? ''}'.toLowerCase();
      unawaited(_savePlayerPreferences());
      _revealControls();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível mudar o áudio: $error')),
      );
    }
  }

  Future<void> _showPlaybackSpeed() async {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    final selected = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: FocusTraversalGroup(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Velocidade de reprodução', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
        for (final speed in speeds)
          ListTile(
            autofocus: speed == speeds.first,
            title: Text(speed == 1.0 ? 'Normal (1x)' : '${speed}x',
                style: TextStyle(color: Colors.white, fontWeight: speed == _playbackSpeed ? FontWeight.w900 : FontWeight.normal)),
            trailing: speed == _playbackSpeed ? const Icon(Icons.check, color: _accent) : null,
            onTap: () => Navigator.pop(context, speed),
          ),
      ]))),
    );
    if (selected == null) return;
    await _channel.invokeMethod('setPlaybackSpeedNative', {'speed': selected});
    if (mounted) {
      setState(() => _playbackSpeed = selected);
      unawaited(_savePlayerPreferences());
    }
  }

  Future<void> _showVolume() async {
    var value = _playerVolume;
    final selected = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (sheetContext) => StatefulBuilder(builder: (context, setSheetState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Icon(Icons.volume_up_rounded, color: Colors.white70),
              const SizedBox(width: 12),
              const Expanded(child: Text('Volume do leitor', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
              Text('${(value * 100).round()}%', style: const TextStyle(color: Colors.white70)),
            ]),
            Slider(
              autofocus: true,
              value: value, min: 0, max: 1, divisions: 20, activeColor: _accent,
              onChanged: (next) {
                setSheetState(() => value = next);
                _channel.invokeMethod('setVolumeNative', {'volume': next}).catchError((_) {});
              },
            ),
            TextButton(
              onPressed: () {
                setSheetState(() => value = 1.0);
                _channel.invokeMethod('setVolumeNative', {'volume': 1.0}).catchError((_) {});
              },
              child: const Text('Repor 100%'),
            ),
          ]),
        ),
      )),
    );
    if (selected != null && mounted) setState(() => _playerVolume = selected);
    else if (mounted) setState(() => _playerVolume = value);
    if (mounted) unawaited(_savePlayerPreferences());
  }

  Future<void> _showVideoFit() async {
    const modes = <String, String>{
      'fit': 'Ajustar (imagem completa)',
      'zoom': 'Ampliar (preencher e cortar)',
      'fill': 'Preencher (pode deformar)',
    };
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: FocusTraversalGroup(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
        for (final entry in modes.entries)
          ListTile(
            autofocus: entry.key == modes.keys.first,
            title: Text(entry.value, style: const TextStyle(color: Colors.white)),
            trailing: entry.key == _videoResizeMode ? const Icon(Icons.check, color: _accent) : null,
            onTap: () => Navigator.pop(context, entry.key),
          ),
      ]))),
    );
    if (selected == null) return;
    await _channel.invokeMethod('setVideoResizeModeNative', {'mode': selected});
    if (mounted) {
      setState(() => _videoResizeMode = selected);
      unawaited(_savePlayerPreferences());
    }
  }

  Future<void> _showPlayerOptions() async {
    if (!mounted) return;
    final panel = FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Text('Opções do leitor', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
          ),
          ListTile(
            autofocus: true,
            leading: const Icon(Icons.video_library, color: Colors.white70),
            title: const Text('Mudar fonte', style: TextStyle(color: Colors.white, fontSize: 16)),
            subtitle: const Text('Escolher outro stream', style: TextStyle(color: Colors.white54)),
            onTap: () {
              Navigator.pop(context);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _showSources();
              });
            },
          ),
          ListTile(leading: const Icon(Icons.audiotrack, color: Colors.white70), title: const Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Idioma e faixa original', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showAudioTracks(); }),
          ListTile(leading: const Icon(Icons.subtitles, color: Colors.white70), title: const Text('Legendas e tamanho', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Ativar, escolher idioma e ajustar letra', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showSubtitles(); }),
          ListTile(leading: const Icon(Icons.speed, color: Colors.white70), title: Text('Velocidade · ${_playbackSpeed}x', style: const TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showPlaybackSpeed(); }),
          ListTile(leading: const Icon(Icons.volume_up, color: Colors.white70), title: const Text('Volume', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVolume(); }),
          ListTile(leading: const Icon(Icons.aspect_ratio, color: Colors.white70), title: const Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVideoFit(); }),
          const Divider(color: Colors.white12, height: 12),
          ListTile(leading: const Icon(Icons.refresh, color: Colors.white70), title: const Text('Reiniciar fonte atual', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _startAt(_sourceIndex, startPositionMs: 0, playWhenReady: true); }),
          ListTile(leading: const Icon(Icons.skip_next, color: Colors.white70), title: const Text('Tentar próxima fonte', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); if (_sourceIndex + 1 < _streams.length) { _startAt(_sourceIndex + 1, startPositionMs: _positionMs, playWhenReady: _playing); } else { _showSources(); } }),
          ListTile(leading: const Icon(Icons.replay, color: Colors.white70), title: const Text('Voltar ao início', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _seekTo(0); }),
        ],
      ),
    );
    final sheetTheme = Theme.of(context).copyWith(
      colorScheme: Theme.of(context).colorScheme.copyWith(primary: _accent),
      focusColor: _accent.withOpacity(0.24),
      splashColor: _accent.withOpacity(0.14),
      highlightColor: _accent.withOpacity(0.10),
    );
    if (widget.wideLayout) {
      await showDialog<void>(
        context: context,
        barrierColor: Colors.black87,
        builder: (dialogContext) => Theme(
          data: sheetTheme,
          child: Dialog(
            backgroundColor: const Color(0xFF151515),
            insetPadding: const EdgeInsets.symmetric(horizontal: 48, vertical: 32),
            child: SizedBox(
              width: 600,
              height: MediaQuery.of(dialogContext).size.height * 0.78,
              child: panel,
            ),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        isScrollControlled: true,
        builder: (_) => Theme(
          data: sheetTheme,
          child: SafeArea(child: panel),
        ),
      );
    }
    _revealControls();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playWhenReady || _starting || _switching) return;
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_playWhenReady || _starting || _switching) return;
      _playPauseFocusNode.unfocus();
      setState(() => _controlsVisible = false);
    });
  }

  void _revealControls({bool focusPlayPause = false}) {
    if (!_controlsVisible && mounted) setState(() => _controlsVisible = true);
    if (focusPlayPause) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controlsVisible) _playPauseFocusNode.requestFocus();
      });
    }
    _scheduleHide();
  }

  String _time(int milliseconds) {
    final seconds = (milliseconds ~/ 1000).clamp(0, 999999);
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final rest = seconds % 60;
    return hours > 0
        ? '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}'
        : '${minutes.toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}';
  }

  Future<void> _close() async {
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _bufferingTimer?.cancel();
    try { await _channel.invokeMethod('stopNative'); } catch (_) {}
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _bufferingTimer?.cancel();
    _channel.invokeMethod('stopNative').catchError((_) {});
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (_forcedLandscape && widget.restorePortrait) {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    }
    _playPauseFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final maxDuration = _durationMs > 0 ? _durationMs.toDouble() : 1.0;
    final position = _positionMs.clamp(0, _durationMs > 0 ? _durationMs : 0).toDouble();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            _close();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPlayPause) {
            _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPlay) {
            if (!_playWhenReady) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPause) {
            if (_playWhenReady) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaFastForward) {
            _seekTo(_positionMs + 30000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaRewind) {
            _seekTo(_positionMs - 10000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space) {
            _revealControls(focusPlayPause: true);
            return KeyEventResult.handled;
          }
          if (!_controlsVisible) {
            _revealControls();
            if (key == LogicalKeyboardKey.arrowLeft) {
              _seekTo(_positionMs - 10000);
            } else if (key == LogicalKeyboardKey.arrowRight) {
              _seekTo(_positionMs + 30000);
            }
            // Any remote key wakes the hidden overlay; the first key is used
            // only to reveal controls, avoiding accidental activation.
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Theme(
          data: Theme.of(context).copyWith(
            focusColor: _accent.withOpacity(0.28),
            hoverColor: _accent.withOpacity(0.18),
            splashColor: _accent.withOpacity(0.16),
            highlightColor: _accent.withOpacity(0.10),
          ),
          child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _revealControls,
            onPanDown: (_) => _revealControls(),
            child: Stack(fit: StackFit.expand, children: [
          if (isAndroid)
            const AndroidView(viewType: 'km.exoplayer/player')
          else
            const Center(child: Text('O leitor KM está disponível em Android.', style: TextStyle(color: Colors.white70))),
          if (_starting)
            const Center(child: CircularProgressIndicator(color: _accent)),
          if (_buffering && !_starting && _playWhenReady && !_switching)
            const _KMBufferingOverlay(),
          if (_error != null)
            Center(child: Padding(
              padding: const EdgeInsets.all(28),
              child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, height: 1.5)),
            )),
          if (_controlsVisible)
            Positioned.fill(child: DecoratedBox(
              decoration: const BoxDecoration(gradient: LinearGradient(
                begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Color(0xAA000000), Colors.transparent, Color(0xDD000000)],
                stops: [0, .48, 1],
              )),
            )),
          if (_controlsVisible)
            SafeArea(child: Column(children: [
              Row(children: [
                IconButton(autofocus: widget.wideLayout, iconSize: widget.wideLayout ? 30 : 24, onPressed: _close, icon: const Icon(Icons.arrow_back_rounded, color: Colors.white)),
                Expanded(child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
              ]),
              const Spacer(),
              if (_error != null)
                TextButton.icon(onPressed: () => _startAt(_sourceIndex), icon: const Icon(Icons.refresh), label: const Text('Tentar novamente')),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
                child: Column(children: [
                  Slider(
                    value: position.clamp(0, maxDuration).toDouble(),
                    min: 0,
                    max: maxDuration,
                    onChanged: _durationMs <= 0 ? null : (value) => setState(() => _positionMs = value.round()),
                    onChangeEnd: _durationMs <= 0 ? null : (value) => _seekTo(value.round()),
                    activeColor: _accent,
                    inactiveColor: Colors.white24,
                  ),
                  Row(children: [
                    Text(_time(_positionMs), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                    const Spacer(),
                    Text('${_sourceIndex + 1}/${_streams.length} · ${_streams[_sourceIndex].quality}',
                      style: const TextStyle(color: Colors.white54, fontSize: 10)),
                    const Spacer(),
                    Text(_time(_durationMs), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs - 10000), icon: Icon(Icons.replay_10_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                    const SizedBox(width: 18),
                    IconButton(
                      focusNode: _playPauseFocusNode,
                      onPressed: _togglePlayback,
                      iconSize: 46,
                      icon: Icon(_playWhenReady ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded, color: Colors.white),
                    ),
                    const SizedBox(width: 18),
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs + 30000), icon: Icon(Icons.forward_30_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    IconButton(
                      tooltip: 'Escolher fonte',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showSources,
                      icon: const Icon(Icons.video_library_rounded, color: Colors.white70),
                    ),
                    IconButton(
                      tooltip: 'Legendas e tamanho',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showSubtitles,
                      icon: Icon(Icons.subtitles_rounded,
                          color: _selectedSubtitle == null ? Colors.white70 : _accent),
                    ),
                    IconButton(
                      tooltip: 'Opções do leitor',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showPlayerOptions,
                      icon: const Icon(Icons.tune_rounded, color: Colors.white70),
                    ),
                    const Spacer(),
                    Flexible(child: Text(_streams[_sourceIndex].name,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white60, fontSize: 10))),
                  ]),
                ]),
              ),
            ])),
            ]),
          ),
          ),
        ),
      ),
    );
  }
}


class _KMBufferingOverlay extends StatelessWidget {
  const _KMBufferingOverlay();

  @override
  Widget build(BuildContext context) => const Positioned.fill(
    child: ColoredBox(
      color: Color(0xE6000000),
      child: Center(
        child: SizedBox(
          width: 44,
          height: 44,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: Colors.white,
            backgroundColor: Colors.white12,
          ),
        ),
      ),
    ),
  );
}

class KmTrailerScreen extends StatefulWidget {
  const KmTrailerScreen({
    super.key,
    required this.videoKey,
    this.fallbackVideoKeys = const [],
    this.fallbackImageUrl = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String videoKey;
  final List<String> fallbackVideoKeys;
  final String fallbackImageUrl;
  final bool wideLayout;
  final bool restorePortrait;
  @override
  State<KmTrailerScreen> createState() => _KmTrailerScreenState();
}

class _KmTrailerScreenState extends State<KmTrailerScreen> {
  VideoPlayerController? _controller;
  bool _loading = true;
  bool _forcedLandscape = false;
  String? _error;
  bool _nativeAndroid = false;
  bool _nativePlaying = false;
  bool _nativePollBusy = false;
  int _nativePositionMs = 0;
  int _nativeDurationMs = 0;
  Timer? _nativePollTimer;
  static const MethodChannel _nativeChannel = MethodChannel('km.newpipe/extractor');

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android &&
        !widget.wideLayout && widget.restorePortrait) {
      _forcedLandscape = true;
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    unawaited(_loadTrailer());
  }

  Future<bool> _tryNativeTrailer(String videoId) async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      setState(() { _nativeAndroid = true; _loading = true; _error = null; });
      await WidgetsBinding.instance.endOfFrame;
      final extracted = await _nativeChannel.invokeMapMethod<String, dynamic>(
        'extractYouTubeStreams',
        {'videoId': videoId, 'maxHeight': 1080},
      ).timeout(const Duration(seconds: 12));
      final videoUrl = (extracted?['videoUrl'] ?? '').toString().trim();
      final audioUrl = (extracted?['audioUrl'] ?? '').toString().trim();
      final videoUri = Uri.tryParse(videoUrl);
      if (videoUri == null || (videoUri.scheme != 'https' && videoUri.scheme != 'http')) {
        throw Exception('NewPipe não devolveu vídeo reproduzível.');
      }
      await _nativeChannel.invokeMethod('playNative', <String, dynamic>{
        'videoUrl': videoUrl,
        'audioUrl': audioUrl,
        'videoMimeType': (extracted?['videoMimeType'] ?? '').toString(),
        'audioMimeType': (extracted?['audioMimeType'] ?? '').toString(),
        'useYoutubeHeaders': true,
        'playWhenReady': true,
      }).timeout(const Duration(seconds: 5));
      final watch = Stopwatch()..start();
      while (watch.elapsed < const Duration(seconds: 12)) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final state = await _nativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (state?['renderedFirstFrame'] == true) {
          if (!mounted) return false;
          setState(() {
            _loading = false;
            _nativePlaying = state?['playing'] == true;
            _nativePositionMs = (state?['positionMs'] as num?)?.toInt() ?? 0;
            _nativeDurationMs = (state?['durationMs'] as num?)?.toInt() ?? 0;
          });
          _nativePollTimer?.cancel();
          _nativePollTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
            unawaited(_pollNativeTrailer());
          });
          return true;
        }
        final error = (state?['error'] ?? '').toString();
        if (error.isNotEmpty) throw Exception(error);
      }
      throw TimeoutException('O trailer não apresentou o primeiro frame.');
    } catch (_) {
      try { await _nativeChannel.invokeMethod('stopNative'); } catch (_) {}
      _nativePollTimer?.cancel();
      if (mounted) setState(() {
        _nativeAndroid = false;
        _nativePlaying = false;
        _nativePositionMs = 0;
        _nativeDurationMs = 0;
      });
      return false;
    }
  }

  Future<void> _pollNativeTrailer() async {
    if (!_nativeAndroid || _nativePollBusy) return;
    _nativePollBusy = true;
    try {
      final state = await _nativeChannel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted || state == null) return;
      setState(() {
        _nativePlaying = state['playing'] == true;
        _nativePositionMs = (state['positionMs'] as num?)?.toInt() ?? _nativePositionMs;
        _nativeDurationMs = (state['durationMs'] as num?)?.toInt() ?? _nativeDurationMs;
      });
    } catch (_) {
      // A missed status poll must not interrupt trailer playback.
    } finally {
      _nativePollBusy = false;
    }
  }

  Future<void> _toggleNativeTrailer() async {
    try {
      await _nativeChannel.invokeMethod(_nativePlaying ? 'pauseNative' : 'resumeNative');
      await _pollNativeTrailer();
    } catch (_) {}
  }

  void _seekNativeTrailer(int positionMs) {
    if (_nativeDurationMs <= 0) return;
    final target = positionMs.clamp(0, _nativeDurationMs).toInt();
    setState(() => _nativePositionMs = target);
    _nativeChannel.invokeMethod('seekNative', {'positionMs': target}).catchError((_) {});
  }

  Future<void> _loadTrailer() async {
    VideoPlayerController? controller;

    Future<VideoPlayerController?> tryInitialize(Uri url) async {
      final candidate = VideoPlayerController.networkUrl(
        url,
        httpHeaders: const {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36',
          'Referer': 'https://www.youtube.com/',
          'Origin': 'https://www.youtube.com',
        },
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: false),
      );
      try {
        await candidate.initialize().timeout(const Duration(seconds: 12));
        final size = candidate.value.size;
        if (!candidate.value.isInitialized || size.width <= 0 || size.height <= 0) {
          await candidate.dispose();
          return null;
        }
        return candidate;
      } catch (_) {
        await candidate.dispose();
        return null;
      }
    }

    final candidateKeys = <String>{
      widget.videoKey,
      ...widget.fallbackVideoKeys,
    }.where((key) => key.trim().isNotEmpty).toList();

    try {
      for (final candidateKey in candidateKeys) {
        if (!mounted) return;
        controller = null;

        // Use NewPipe's separate video/audio streams first, as the Nuvio-style
        // path can retain 1080p instead of being limited to YouTube muxed formats.
        if (await _tryNativeTrailer(candidateKey)) return;

        // Fallback to HLS/muxed extraction if the native adaptive path fails.
        // Prefer KM's bundled NewPipe extractor on Android. If the returned
        // source fails its first-frame check, continue with another trailer.
        if (defaultTargetPlatform == TargetPlatform.android) {
          try {
            final extracted = await const MethodChannel('km.newpipe/extractor')
                .invokeMapMethod<String, dynamic>(
                  'extractYouTubeStream',
                  <String, dynamic>{
                    'videoId': candidateKey,
                    'maxHeight': 1080,
                    'preferHls': true,
                  },
                )
                .timeout(const Duration(seconds: 12));
            final rawUrl = (extracted?['url'] ?? '').toString().trim();
            final parsed = Uri.tryParse(rawUrl);
            if (parsed != null &&
                (parsed.scheme == 'https' || parsed.scheme == 'http')) {
              controller = await tryInitialize(parsed);
            }
          } catch (_) {
            // Continue to the secondary extractor.
          }
        }

        if (controller == null) {
          final yt = YoutubeExplode();
          try {
            final manifest = await yt.videos.streamsClient
                .getManifest(candidateKey)
                .timeout(const Duration(seconds: 12));
            final preferred = manifest.muxed
                .where((stream) => stream.videoResolution.height >= 720)
                .toList()
              ..sort((a, b) => b.videoResolution.height.compareTo(a.videoResolution.height));
            final available = manifest.muxed.toList()
              ..sort((a, b) => b.videoResolution.height.compareTo(a.videoResolution.height));
            // Use 1080p/720p whenever available; only fall below 720p when
            // YouTube exposes no stream at the requested quality or higher.
            final selected = preferred.isNotEmpty ? preferred.first
                : available.isNotEmpty ? available.first : null;
            if (selected != null) {
              controller = await tryInitialize(selected.url);
            }
          } catch (_) {
            controller = null;
          } finally {
            yt.close();
          }
        }

        final candidate = controller;
        if (candidate == null) continue;
        try {
          final before = candidate.value.position;
          await candidate.play();
          await Future<void>.delayed(const Duration(seconds: 3));
          final value = candidate.value;
          final size = value.size;
          final validImage = value.isInitialized &&
              size.width > 0 && size.height > 0;
          final advancing = value.position > before;
          if (validImage && advancing && value.errorDescription == null) {
            break;
          }
        } catch (_) {
          // A controller that cannot render or advance is not accepted.
        }
        await candidate.dispose();
        controller = null;
      }

      final readyController = controller;
      if (readyController == null) {
        throw Exception('Nenhuma fonte de vídeo conseguiu abrir o trailer.');
      }
      if (!mounted) {
        await readyController.dispose();
        return;
      }
      setState(() {
        _controller = readyController;
        _loading = false;
      });
      await readyController.play();
    } catch (_) {
      await controller?.dispose();
      if (mounted) {
        setState(() {
          _controller = null;
          _error = 'Não foi possível reproduzir este trailer. Tenta novamente mais tarde.';
          _loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _nativePollTimer?.cancel();
    if (_nativeAndroid) _nativeChannel.invokeMethod('stopNative').catchError((_) {});
    _controller?.dispose();
    if (_forcedLandscape && widget.restorePortrait) {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: Center(
            child: _nativeAndroid
                ? Stack(fit: StackFit.expand, children: [
                    const SizedBox.expand(child: AndroidView(viewType: 'km.exoplayer/player')),
                    if (_loading) const Center(child: CircularProgressIndicator(color: _accent)),
                  ])
                : _loading
                    ? const CircularProgressIndicator(color: _accent)
                    : _error != null
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          if (widget.fallbackImageUrl.isNotEmpty)
                            CachedNetworkImage(
                              imageUrl: widget.fallbackImageUrl,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => const SizedBox.shrink(),
                            ),
                          const ColoredBox(color: Color(0xAA000000)),
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.all(28),
                              child: Text(_error!, textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white70)),
                            ),
                          ),
                        ],
                      )
                    : controller != null && controller.value.isInitialized
                        ? AspectRatio(
                            aspectRatio: controller.value.aspectRatio,
                            child: VideoPlayer(controller),
                          )
                        : const SizedBox.shrink(),
          ),
        ),
        if (_nativeAndroid && !_loading)
          Positioned(
            left: 16, right: 16, bottom: 18,
            child: Row(children: [
              IconButton(
                autofocus: widget.wideLayout,
                tooltip: _nativePlaying ? 'Pausar' : 'Reproduzir',
                onPressed: _toggleNativeTrailer,
                icon: Icon(_nativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 30),
              ),
              Text(_trailerTime(Duration(milliseconds: _nativePositionMs)), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(width: 8),
              Expanded(child: Slider(
                value: _nativePositionMs.clamp(0, _nativeDurationMs > 0 ? _nativeDurationMs : 1).toDouble(),
                min: 0,
                max: (_nativeDurationMs > 0 ? _nativeDurationMs : 1).toDouble(),
                onChanged: _nativeDurationMs <= 0 ? null : (value) => setState(() => _nativePositionMs = value.round()),
                onChangeEnd: _nativeDurationMs <= 0 ? null : (value) => _seekNativeTrailer(value.round()),
                activeColor: _accent,
                inactiveColor: Colors.white24,
              )),
              const SizedBox(width: 8),
              Text(_trailerTime(Duration(milliseconds: _nativeDurationMs)), style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ]),
          ),
        if (_nativeAndroid && _error != null)
          Center(child: Text(_error!, style: const TextStyle(color: Colors.white70))),
        if (controller != null && controller.value.isInitialized)
          Positioned(
            left: 16, right: 16, bottom: 18,
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: controller,
              builder: (context, value, _) => Row(children: [
                IconButton(
                  autofocus: widget.wideLayout,
                  tooltip: value.isPlaying ? 'Pausar' : 'Reproduzir',
                  onPressed: () async {
                    if (value.isPlaying) {
                      await controller.pause();
                    } else {
                      await controller.play();
                    }
                  },
                  icon: Icon(value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: Colors.white, size: 30),
                ),
                Expanded(child: VideoProgressIndicator(controller,
                  allowScrubbing: true, colors: const VideoProgressColors(
                    playedColor: _accent, bufferedColor: Colors.white38,
                    backgroundColor: Colors.white12,
                  ))),
                const SizedBox(width: 10),
                Text(_trailerTime(value.position),
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ]),
            ),
          ),
        Positioned(
          top: MediaQuery.paddingOf(context).top + 8,
          left: 8,
          child: IconButton(
            tooltip: 'Voltar',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          ),
        ),
      ]),
    );
  }

  String _trailerTime(Duration value) {
    final minutes = value.inMinutes;
    final seconds = value.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
).hasMatch(imdbId)
          ? imdbId
          : 'tmdb:${widget.item.id}';
      final tmdbSubtitleId = 'tmdb:${widget.item.id}';
      final additionalSubtitlesFuture = opensubtitlesClient
          .findPortugueseSubtitles(
            imdbId: subtitleLookupId,
            mediaType: mediaType,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
          )
          .then((subtitles) async {
            if (subtitles.isNotEmpty || subtitleLookupId == tmdbSubtitleId) {
              return subtitles;
            }
            return opensubtitlesClient.findPortugueseSubtitles(
              imdbId: tmdbSubtitleId,
              mediaType: mediaType,
              seasonNumber: seasonNumber,
              episodeNumber: episodeNumber,
            );
          })
          .catchError((_) => <KmMediaSubtitle>[]);

      List<KmMediaStream> stremioStreams;
      try {
        stremioStreams = await streamsFuture;
        // Retry with TMDb's ID only when the IMDb lookup returns no sources.
        final tmdbLookupId = 'tmdb:${widget.item.id}';
        if (stremioStreams.isEmpty && stremioId != tmdbLookupId) {
          stremioStreams = await addonClient.findStreams(
            manifestUrls: addonUrls,
            mediaType: mediaType,
            imdbId: tmdbLookupId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          );
        }
      } catch (_) {
        addonClient.dispose();
        unawaited(additionalSubtitlesFuture.whenComplete(() {
          opensubtitlesClient.dispose();
        }));
        rethrow;
      }
      addonClient.dispose();
      unawaited(additionalSubtitlesFuture.whenComplete(() {
        opensubtitlesClient.dispose();
      }));
      if (!mounted) return;
      final combined = <String, KmMediaStream>{};
      for (final stream in stremioStreams) {
        if (!stream.isDirectHttp && !stream.isTorrent) continue;
        // Torrentio can return several files from the same infoHash. Keep
        // each file index distinct, while merging exact duplicate sources.
        final sourceKey = stream.isTorrent
            ? 'torrent:${stream.infoHash ?? stream.torrentUri ?? ''}:${stream.fileIndex ?? -1}'
            : 'http:${stream.url ?? ''}';
        combined.putIfAbsent(sourceKey, () => KmMediaStream(
          name: stream.name,
          title: stream.title,
          url: stream.url,
          torrentUri: stream.torrentUri,
          infoHash: stream.infoHash,
          fileIndex: stream.fileIndex,
          seedCount: stream.seedCount,
          originalAudio: stream.originalAudio,
          quality: stream.quality,
          qualityHeight: stream.qualityHeight,
          addon: stream.addon,
          subtitles: const <KmMediaSubtitle>[],
          requestHeaders: stream.requestHeaders,
        ));
      }
      // findStreams já devolve as fontes ordenadas pelas regras de reprodução e, em caso de empate, pelo tempo de resposta e depois pela prioridade HDHUB → Torrentio → MediaFusion → addons instalados. Não voltar a ordenar aqui: isso poderia perder a prioridade original.
      final playableStreams = combined.values.toList();
      if (playableStreams.isEmpty) {
        throw Exception('Os addons Stremio não devolveram uma fonte reproduzível para este título. Confirma a ligação e tenta novamente.');
      }
      final playbackTitle = episodeTitle == null
          ? widget.item.title
          : '${widget.item.title} · T${seasonNumber}E${episodeNumber} · $episodeTitle';
      // Do not allow music or a live TV stream to continue underneath a film/episode.
      await KmPlaybackCoordinator.stopPreviousPlayback();
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmMediaPlayerScreen(
          title: playbackTitle,
          streams: playableStreams,
          additionalSubtitles: additionalSubtitlesFuture,
          preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          wideLayout: widget.wideLayout,
          restorePortrait: MediaQuery.orientationOf(context) == Orientation.portrait,
        ),
      ));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
          duration: const Duration(seconds: 5),
          backgroundColor: const Color(0xFF252525),
        ));
      }
    } finally {
      if (mounted) setState(() => _playbackBusy = false);
    }
  }

  Future<void> _playPrimary() async {
    if (widget.item.kind == KmMediaKind.movie) {
      await _playContent();
      return;
    }
    final season = _season;
    if (season == null) return;
    if (_episodes.isEmpty) await _selectSeason(season);
    if (!mounted || _episodes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Ainda não foi possível carregar o primeiro episódio.'),
      ));
      return;
    }
    final first = _episodes.first;
    await _playContent(
      seasonNumber: season,
      episodeNumber: (first['episode_number'] as num?)?.toInt(),
      episodeTitle: (first['name'] ?? 'Episódio').toString(),
    );
  }

  bool _trailerBusy = false;

  Future<void> _trailer() async {
    if (_trailerBusy) return;
    setState(() => _trailerBusy = true);
    try {
      final officialTrailers = _videos.where((video) =>
          (video['site'] ?? '').toString().toLowerCase() == 'youtube' &&
          const ['trailer', 'teaser'].contains(
              (video['type'] ?? '').toString().toLowerCase()) &&
          (video['key'] ?? '').toString().trim().isNotEmpty).toList()
        ..sort((a, b) {
          final aOfficial = (a['name'] ?? '').toString().toLowerCase().contains('official');
          final bOfficial = (b['name'] ?? '').toString().toLowerCase().contains('official');
          return (aOfficial ? 0 : 1).compareTo(bOfficial ? 0 : 1);
        });
      final candidateKeys = officialTrailers
          .map((video) => (video['key'] ?? '').toString().trim())
          .where((key) => key.isNotEmpty).toList();
      String? videoKey = candidateKeys.isNotEmpty ? candidateKeys.first : null;
      if (videoKey == null || videoKey.isEmpty) {
        final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie
            ? 'original_title' : 'original_name'] ?? '').toString().trim();
        final searchTitle = originalTitle.isNotEmpty
            ? originalTitle : widget.item.title;
        final query = '$searchTitle ${widget.item.year} official trailer';
        // NewPipe runs the YouTube search on its worker thread and avoids
        // waiting for the slower Dart search implementation on the common path.
        try {
          final raw = await _youtubeChannel.invokeListMethod<dynamic>(
            'searchYouTube', {'query': query, 'limit': 10},
          ).timeout(const Duration(seconds: 6));
          final results = (raw ?? const <dynamic>[])
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList();
          final wantedTitles = <String>{
            searchTitle.toLowerCase(),
            widget.item.title.toLowerCase(),
          }.where((value) => value.isNotEmpty).toList();
          int score(Map<String, dynamic> item) {
            final title = (item['title'] ?? '').toString().toLowerCase();
            final uploader = (item['uploader'] ?? '').toString().toLowerCase();
            if (title.isEmpty || !wantedTitles.any(title.contains)) return -100;
            final duration = (item['duration'] as num?)?.toInt() ?? 0;
            if (duration > 600) return -100;
            var value = 10;
            if (title.contains(searchTitle.toLowerCase())) value += 8;
            if (title.contains('official')) value += 5;
            if (title.contains('trailer')) value += 8;
            if (title.contains('teaser')) value += 3;
            if (uploader.contains('official')) value += 2;
            return value;
          }
          results.sort((a, b) => score(b).compareTo(score(a)));
          candidateKeys.addAll(results
              .where((item) => score(item) >= 10)
              .map((item) => (item['id'] ?? '').toString())
              .where((id) => id.length == 11));
          if (candidateKeys.isNotEmpty) videoKey = candidateKeys.first;
        } catch (_) {
          // If NewPipe is temporarily unavailable, continue with the fallback below.
        }
        if (candidateKeys.isEmpty) {
          final yt = YoutubeExplode();
          try {
            final results = await yt.search.search(query)
                .timeout(const Duration(seconds: 5));
            final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie
                ? 'original_title' : 'original_name'] ?? '').toString().trim().toLowerCase();
            final localizedTitle = widget.item.title.toLowerCase();
            final matching = results.where((video) {
              final title = video.title.toLowerCase();
              final titleMatches = (originalTitle.isNotEmpty && title.contains(originalTitle)) ||
                  title.contains(localizedTitle);
              return titleMatches &&
                  (title.contains('trailer') || title.contains('teaser'));
            }).toList();
            candidateKeys.addAll(matching.map((video) => video.id.value));
            if (candidateKeys.isNotEmpty) videoKey = candidateKeys.first;
          } finally {
            yt.close();
          }
        }
      }
      if (!mounted) return;
      if (videoKey == null || videoKey.isEmpty) {
        throw Exception('Não foi encontrado um trailer no YouTube.');
      }
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmTrailerScreen(
          videoKey: videoKey!,
          fallbackVideoKeys: candidateKeys.skip(1).toList(),
          fallbackImageUrl: widget.item.backdrop.isNotEmpty
              ? widget.item.backdrop : widget.item.poster,
          wideLayout: widget.wideLayout,
          restorePortrait: MediaQuery.orientationOf(context) == Orientation.portrait,
        ),
      ));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error.toString().replaceFirst('Exception: ', '')),
      ));
    } finally {
      if (mounted) setState(() => _trailerBusy = false);
    }
  }

  Widget _mobileDetailNavigationBar(int currentTab) {
    const items = <(IconData, String, int)>[
      (Icons.home_rounded, 'Música', 0),
      (Icons.search_rounded, 'Pesquisa', 1),
      (Icons.live_tv_rounded, 'TV', 3),
      (Icons.movie_rounded, 'Filmes', 5),
      (Icons.tv_rounded, 'Séries', 6),
      (Icons.favorite_rounded, 'Favoritos', 7),
    ];
    return SafeArea(
      top: false,
      child: Container(
        height: 54,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0x99000000), Color(0xFF000000)],
            stops: [0.0, 0.48, 1.0],
          ),
        ),
        child: Row(children: [
          for (final item in items)
            Expanded(
              child: InkWell(
                onTap: widget.onNavigate == null ? null : () => widget.onNavigate!(item.$3),
                child: SizedBox(
                  height: 54,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(item.$1, size: 19, color: currentTab == item.$3 ? _accent : Colors.white54),
                      const SizedBox(height: 2),
                      Text(item.$2, maxLines: 1, style: TextStyle(
                        color: currentTab == item.$3 ? Colors.white : Colors.white54,
                        fontSize: 9,
                        fontWeight: currentTab == item.$3 ? FontWeight.w800 : FontWeight.w500,
                      )),
                    ],
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.wideLayout;
    final title = (_data?[widget.item.kind == KmMediaKind.movie ? 'title' : 'name'] ?? widget.item.title).toString();
    final overview = (_data?['overview'] ?? widget.item.overview).toString();
    final backdrop = (_data?['backdrop_path'] ?? widget.item.backdropPath)?.toString();
    final genres = (_data?['genres'] as List? ?? const []).whereType<Map>().map((e) => e['name'].toString()).join(' · ');
    final date = (_data?[widget.item.kind == KmMediaKind.movie ? 'release_date' : 'first_air_date'] ?? widget.item.date).toString();
    final cast = ((_data?['credits'] as Map?)?['cast'] as List? ?? const []).whereType<Map>().take(14).toList();
    final crew = ((_data?['credits'] as Map?)?['crew'] as List? ?? const [])
        .whereType<Map>()
        .where((person) => const ['Director', 'Writer', 'Screenplay', 'Creator'].contains(person['job']))
        .take(8).toList();
    final studioItems = widget.item.kind == KmMediaKind.movie
        ? (_data?['production_companies'] as List? ?? const [])
        : [...(_data?['networks'] as List? ?? const []), ...(_data?['created_by'] as List? ?? const [])];
    final studioNames = studioItems.whereType<Map>().map((e) => (e['name'] ?? '').toString()).where((e) => e.isNotEmpty).toSet().toList();
    final status = (_data?['status'] ?? '').toString();
    final originalTitle = (_data?[widget.item.kind == KmMediaKind.movie ? 'original_title' : 'original_name'] ?? '').toString();
    final episodeRuntimes = (_data?['episode_run_time'] as List? ?? const []).whereType<num>().toList();
    final runtime = widget.item.kind == KmMediaKind.movie
        ? (_data?['runtime'] as num?)?.toInt()
        : (episodeRuntimes.isEmpty ? null : episodeRuntimes.first.toInt());
    final countries = (_data?['production_countries'] as List? ?? const []).whereType<Map>()
        .map((e) => (e['name'] ?? '').toString()).where((e) => e.isNotEmpty).toList();
    final recommendedRaw = ((_data?['recommendations'] as Map?)?['results'] as List?) ?? const [];
    final similarRaw = ((_data?['similar'] as Map?)?['results'] as List?) ?? const [];
    final relatedRaw = recommendedRaw.isNotEmpty ? recommendedRaw : similarRaw;
    final relatedItems = relatedRaw.whereType<Map>()
        .map((e) => KmMediaItem.fromJson(Map<String, dynamic>.from(e), widget.item.kind))
        .where((e) => e.id > 0 && e.title.isNotEmpty && e.id != widget.item.id)
        .take(14).toList();
    return Scaffold(
      backgroundColor: Colors.black,
      bottomNavigationBar: tv ? null : _mobileDetailNavigationBar(
        widget.item.kind == KmMediaKind.movie ? 5 : 6,
      ),
      body: Stack(children: [
      CustomScrollView(slivers: [
      // Em Android TV, a página de detalhe fica sem a barra de navegação.
      if (_loading)
        const SliverFillRemaining(child: Center(child: CircularProgressIndicator(color: _accent)))
      else ...[
      SliverToBoxAdapter(child: SizedBox(
        height: tv
            ? (MediaQuery.sizeOf(context).height * 0.62)
                .clamp(500.0, 640.0).toDouble()
            : 390,
        child: Stack(fit: StackFit.expand, children: [
        if (backdrop != null && backdrop.isNotEmpty) CachedNetworkImage(imageUrl: 'https://image.tmdb.org/t/p/original' + backdrop, fit: BoxFit.cover),
        const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x55000000), Colors.black]))),
        if (tv) const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight, colors: [Color(0xCC000000), Color(0x44000000), Colors.transparent], stops: [0.0, 0.48, 1.0]))),
        Positioned(left: tv ? 42 : 18, right: 18, bottom: 24, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white, fontFamily: 'Arial',
              fontSize: tv ? 44 : 25, fontWeight: FontWeight.w900,
              letterSpacing: tv ? -0.8 : 0,
              shadows: const [Shadow(color: Colors.black87, blurRadius: 1.2, offset: Offset(0, 0.6))])),
          const SizedBox(height: 8),
          Text([if (date.length >= 4) date.substring(0, 4), if (((_data?['vote_average'] as num?)?.toDouble() ?? 0) > 0) '★ ' + ((_data?['vote_average'] as num).toDouble()).toStringAsFixed(1), if (genres.isNotEmpty) genres].join('  ·  '), style: TextStyle(color: Colors.white70, fontSize: tv ? 15 : 12)),
          const SizedBox(height: 12),
          Wrap(spacing: 9, runSpacing: 8, children: [
            _Action(
              label: _playbackBusy ? 'A preparar…' : 'Play',
              icon: Icons.play_arrow_rounded,
              onTap: _playPrimary,
              disabled: _playbackBusy,
              autofocus: true,
            ),
            _Action(label: widget.isFavorite(widget.item) ? 'Adicionado' : 'Favoritos', icon: widget.isFavorite(widget.item) ? Icons.check_rounded : Icons.add_rounded,
              onTap: () { widget.onToggleFavorite(widget.item); setState(() {}); }),
            _Action(label: _trailerBusy ? 'A procurar...' : 'Trailer',
              icon: Icons.play_circle_outline, onTap: _trailer, disabled: _trailerBusy),
          ]),
        ])),
      ]))),
      SliverToBoxAdapter(child: Padding(
        padding: EdgeInsets.fromLTRB(tv ? 42 : 20, 22, tv ? 42 : 20, 12),
        child: Center(child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: tv ? 1500 : 960),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Sinopse', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        Text(overview.isEmpty ? 'Sinopse indisponível em português.' : overview, style: const TextStyle(color: Colors.white70, height: 1.55, fontSize: 13)),
        if (_seasons.isNotEmpty) ...[
          const SizedBox(height: 26),
          const Text('Temporadas', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(
            height: tv ? 58 : 52,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _seasons.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final season = _seasons[i];
                final number = (season['season_number'] as num).toInt();
                return _Pill(
                  label: season['name'].toString(),
                  active: _season == number,
                  tv: tv,
                  onTap: () => _selectSeason(number),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
          const Text('Episódios', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(
            height: tv ? 270 : 236,
            child: ListView.separated(
              cacheExtent: tv ? 760 : 560,
              scrollDirection: Axis.horizontal,
              itemCount: _episodes.length,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, i) {
                final episode = _episodes[i];
                return _Episode(
                  e: episode,
                  tv: tv,
                  onPlay: _playbackBusy ? null : () => _playContent(
                    seasonNumber: _season,
                    episodeNumber: (episode['episode_number'] as num?)?.toInt(),
                    episodeTitle: (episode['name'] ?? 'Episódio').toString(),
                  ),
                );
              },
            ),
          ),
        ],
        if (relatedItems.isNotEmpty) ...[
          const SizedBox(height: 28),
          const Text('Relacionados', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(height: tv ? 255 : 220, child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: relatedItems.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) => KmMediaPoster(
              item: relatedItems[i], tv: tv, landscape: false,
              isFavorite: widget.isFavorite(relatedItems[i]),
              onToggleFavorite: () => widget.onToggleFavorite(relatedItems[i]),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KmMediaDetailsScreen(
                item: relatedItems[i], api: widget.api, wideLayout: widget.wideLayout,
                isFavorite: widget.isFavorite, onToggleFavorite: widget.onToggleFavorite,
                onNavigate: widget.onNavigate,
                onSettings: widget.onSettings,
              ))),
            ),
          )),
        ],
        if (crew.isNotEmpty) ...[
          const SizedBox(height: 22),
          const Text('Equipa', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: crew.map((person) {
            final name = (person['name'] ?? '').toString();
            final job = (person['job'] ?? '').toString();
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: _surface, borderRadius: BorderRadius.circular(9),
                border: Border.all(color: Colors.white10)),
              child: Text('$job · $name', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            );
          }).toList()),
        ],
        if (status.isNotEmpty || runtime != null || originalTitle.isNotEmpty || countries.isNotEmpty) ...[
          const SizedBox(height: 18),
          const Text('Informação adicional', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
          const SizedBox(height: 9),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (status.isNotEmpty) _Pill(label: status, active: false, onTap: () {}),
            if (runtime != null && runtime > 0) _Pill(label: widget.item.kind == KmMediaKind.movie ? '$runtime min' : '$runtime min/episódio', active: false, onTap: () {}),
            if (countries.isNotEmpty) _Pill(label: countries.take(3).join(' · '), active: false, onTap: () {}),
          ]),
          if (originalTitle.isNotEmpty && originalTitle.toLowerCase() != title.toLowerCase())
            Padding(padding: const EdgeInsets.only(top: 8), child: Text('Título original: $originalTitle', style: const TextStyle(color: Colors.white54, fontSize: 11))),
        ],
        if (cast.isNotEmpty) ...[
          const SizedBox(height: 24),
          const Text('Atores', style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          SizedBox(height: 148, child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: cast.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final person = cast[i];
              final name = (person['name'] ?? '').toString();
              final role = (person['character'] ?? '').toString();
              final photo = (person['profile_path'] ?? '').toString();
              return SizedBox(width: 92, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(width: 92, height: 102,
                  child: photo.isEmpty
                    ? const ColoredBox(color: _surface, child: Icon(Icons.person_outline_rounded, color: Colors.white30, size: 34))
                    : CachedNetworkImage(imageUrl: 'https://image.tmdb.org/t/p/w185' + photo, fit: BoxFit.cover))),
                const SizedBox(height: 6),
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                Text(role, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white54, fontSize: 9)),
              ]));
            },
          )),
        ],
        if (studioNames.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text(widget.item.kind == KmMediaKind.movie ? 'Estúdio / Produção' : 'Criadores / Canais', style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: studioNames.map((name) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(color: _surface, borderRadius: BorderRadius.circular(9), border: Border.all(color: Colors.white10)),
            child: Text(name, style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700)),
          )).toList()),
        ],
      ]))))),
      const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    ])]));
  }
}

class _KmDetailNavigationDelegate extends SliverPersistentHeaderDelegate {
  const _KmDetailNavigationDelegate({
    required this.tv,
    required this.currentTab,
    this.onNavigate,
    this.onSettings,
  });
  final bool tv;
  final int currentTab;
  final ValueChanged<int>? onNavigate;
  final VoidCallback? onSettings;
  @override double get minExtent => tv ? 74 : 52;
  @override double get maxExtent => minExtent;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    const items = <(String, int)>[
      ('Música', 0), ('TV', 3), ('Filmes', 5), ('Séries', 6), ('Favoritos', 7),
    ];
    if (tv) {
      return Container(
        color: Colors.black,
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: 46, height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFF090909),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: _accent.withOpacity(.78), width: 1.35),
                ),
                child: const Text('KM', style: TextStyle(
                  color: Colors.white, fontSize: 18,
                  fontWeight: FontWeight.w900, letterSpacing: -1,
                )),
              ),
            ),
            Align(
              alignment: Alignment.center,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Focus(
                      canRequestFocus: true,
                      child: Builder(builder: (context) {
                        final focused = Focus.of(context).hasFocus;
                        return InkWell(
                          borderRadius: BorderRadius.circular(18),
                          onTap: onNavigate == null ? null : () => onNavigate!(item.$2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                            decoration: BoxDecoration(
                              color: currentTab == item.$2 ? Colors.white.withOpacity(.12) : Colors.transparent,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: focused ? _accent.withOpacity(.9) :
                                  currentTab == item.$2 ? _accent.withOpacity(.85) : Colors.white.withOpacity(.08),
                                width: focused ? 1.8 : 1,
                              ),
                            ),
                            child: Text(item.$1, style: TextStyle(
                              color: currentTab == item.$2 ? Colors.white : Colors.white70,
                              fontSize: 12,
                              fontWeight: currentTab == item.$2 ? FontWeight.w800 : FontWeight.w600,
                            )),
                          ),
                        );
                      }),
                    ),
                  ),
              ]),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'Pesquisa',
                  onPressed: onNavigate == null ? null : () => onNavigate!(1),
                  icon: Icon(Icons.search_rounded,
                    color: currentTab == 1 ? Colors.white : Colors.white70, size: 25),
                ),
                IconButton(
                  tooltip: 'Definições',
                  onPressed: onSettings,
                  icon: const Icon(Icons.tune_rounded, color: Colors.white70, size: 22),
                ),
              ]),
            ),
          ],
        ),
      );
    }
    return Container(
      color: Colors.black,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: onNavigate == null ? null : () => onNavigate!(item.$2),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  decoration: BoxDecoration(
                    color: currentTab == item.$2 ? _accent.withOpacity(.18) : Colors.white.withOpacity(.045),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: currentTab == item.$2 ? _accent : Colors.white12),
                  ),
                  child: Text(item.$1, style: const TextStyle(
                    color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700,
                  )),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _KmDetailNavigationDelegate oldDelegate) =>
      oldDelegate.tv != tv || oldDelegate.currentTab != currentTab ||
      oldDelegate.onNavigate != onNavigate || oldDelegate.onSettings != onSettings;
}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.active, required this.onTap, this.tv = false});
  final String label; final bool active; final VoidCallback onTap; final bool tv;
  @override Widget build(BuildContext context) => Builder(builder: (itemContext) =>
    Focus(
      canRequestFocus: true,
      onFocusChange: (focused) {
        if (focused && tv) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
              itemContext, alignment: 0.42,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
            ));
          });
        }
      },
      child: Builder(builder: (context) {
        final focused = Focus.of(context).hasFocus;
        return InkWell(onTap: onTap, borderRadius: BorderRadius.circular(24), child: AnimatedContainer(duration: const Duration(milliseconds: 130), padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          decoration: BoxDecoration(color: active ? _accent.withOpacity(.17) : Colors.white.withOpacity(.045), borderRadius: BorderRadius.circular(24), border: Border.all(color: focused ? _accent : active ? _accent.withOpacity(.6) : Colors.white12, width: focused ? 2 : 1)),
          child: Text(label, style: TextStyle(color: active ? Colors.white : Colors.white70, fontSize: 13, fontWeight: FontWeight.w800))));
      }),
    ),
  );
}

void _ensureMediaPosterVisible(BuildContext context) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final target = context.findRenderObject();
    final scrollable = Scrollable.maybeOf(context);
    if (target is! RenderBox || !target.attached || scrollable == null) return;
    final viewportObject = scrollable.context.findRenderObject();
    if (viewportObject is! RenderBox || !viewportObject.attached) return;
    final targetRect = target.localToGlobal(Offset.zero) & target.size;
    final viewportRect = viewportObject.localToGlobal(Offset.zero) & viewportObject.size;
    if (targetRect.left < viewportRect.left - 2 ||
        targetRect.right > viewportRect.right + 2 ||
        targetRect.top < viewportRect.top - 2 ||
        targetRect.bottom > viewportRect.bottom + 2) {
      unawaited(Scrollable.ensureVisible(
        context,
        alignment: 0.42,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
      ));
    }
  });
}

class KmMediaPoster extends StatelessWidget {
  const KmMediaPoster({required this.item, required this.tv, required this.onTap, required this.isFavorite, required this.onToggleFavorite, this.landscape = false, this.expand = false});
  final KmMediaItem item; final bool tv; final VoidCallback onTap; final bool isFavorite; final VoidCallback onToggleFavorite; final bool landscape; final bool expand;
  @override Widget build(BuildContext context) => SizedBox(width: expand ? double.infinity : (landscape ? (tv ? 280 : 205) : (tv ? 165 : 128)), height: landscape ? (tv ? 150 : 112) : null, child: Builder(builder: (itemContext) => Focus(canRequestFocus: true, onFocusChange: (focused) {
    if (focused && tv) _ensureMediaPosterVisible(itemContext);
  }, onKeyEvent: (node, event) {
    // The poster also contains a separately focusable favourite button.
    // Only activate the poster when it owns primary focus.
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (event is KeyDownEvent && (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA || event.logicalKey == LogicalKeyboardKey.space)) {
      onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    final imageUrl = landscape && item.backdrop.isNotEmpty
        ? (tv && item.backdropPath != null
            ? 'https://image.tmdb.org/t/p/original${item.backdropPath}'
            : item.backdrop)
        : (item.posterPath != null
            ? 'https://image.tmdb.org/t/p/w1280${item.posterPath}'
            : item.poster);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final targetWidth = landscape ? (tv ? 280.0 : 205.0) : (tv ? 165.0 : 128.0);
    return GestureDetector(onTap: onTap, child: AnimatedContainer(
      duration: const Duration(milliseconds: 180), curve: Curves.easeOutCubic,
      transform: Matrix4.identity()..scale(focused ? 1.065 : 1.0), transformAlignment: Alignment.center,
      decoration: BoxDecoration(
        color: focused ? _accent.withOpacity(.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: focused ? _accent : Colors.white10,
          width: focused ? 2.5 : 1),
        boxShadow: focused ? [
          BoxShadow(color: _accent.withOpacity(.58), blurRadius: 24, spreadRadius: 1.5),
        ] : const []),
      child: ClipRRect(borderRadius: BorderRadius.circular(11), child: Stack(fit: StackFit.expand, children: [
        if (imageUrl.isNotEmpty) CachedNetworkImage(
          imageUrl: imageUrl, fit: BoxFit.cover,
          // Use the same high-resolution TMDb source and decode scale on
          // mobile and TV; cache dimensions remain tied to the visible card.
          memCacheWidth: (targetWidth * pixelRatio * 2).round(),
          memCacheHeight: ((landscape ? (tv ? 150.0 : 112.0) : targetWidth * 1.48) * pixelRatio * 2).round(),
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: const Duration(milliseconds: 80),
          errorWidget: (_, __, ___) => _fallback(),
        ) else _fallback(),
        Align(alignment: Alignment.bottomCenter, child: Container(height: landscape ? 58 : 70, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87])))),
        Positioned(left: 7, right: 7, bottom: 8, child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontFamily: 'Arial', fontSize: 11, fontWeight: FontWeight.w800, shadows: [Shadow(color: Colors.black87, blurRadius: 1, offset: Offset(0, 0.5))]))),
        if (item.rating > 0) Positioned(left: 7, top: 7, child: Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(7)), child: Text('★ ' + item.rating.toStringAsFixed(1), style: const TextStyle(color: Colors.white, fontSize: 9)))),
        Positioned(right: 3, top: 2, child: Material(
          color: Colors.black.withOpacity(.62), shape: const CircleBorder(),
          child: IconButton(
            tooltip: isFavorite ? 'Remover dos favoritos' : 'Guardar',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
            onPressed: onToggleFavorite,
            icon: Icon(isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: isFavorite ? _accent : Colors.white, size: 17),
          ),
        )),
      ]))));
  }))));
  Widget _fallback() => Container(color: _surface, child: const Icon(Icons.movie_outlined, color: Colors.white24, size: 38));
}

class _Hero extends StatefulWidget {
  const _Hero({required this.items, required this.tv, required this.onTap});
  final List<KmMediaItem> items;
  final bool tv;
  final ValueChanged<KmMediaItem> onTap;

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> {
  int _index = 0;
  Timer? _advance;

  @override
  void initState() {
    super.initState();
    _startAutoAdvance();
  }

  @override
  void didUpdateWidget(covariant _Hero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_index >= widget.items.length) _index = 0;
    if (oldWidget.items.length != widget.items.length) _startAutoAdvance();
  }

  void _startAutoAdvance() {
    _advance?.cancel();
    if (widget.items.length < 2) return;
    _advance = Timer.periodic(Duration(seconds: widget.tv ? 7 : 9), (_) {
      if (mounted) setState(() => _index = (_index + 1) % widget.items.length);
    });
  }

  void _move(int delta) {
    if (widget.items.length < 2) return;
    setState(() => _index = (_index + delta + widget.items.length) % widget.items.length);
    _startAutoAdvance();
  }

  @override
  void dispose() {
    _advance?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final item = widget.items[_index];
    final tv = widget.tv;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: tv ? 34 : 18, vertical: 10),
      child: SizedBox(
        height: tv
            ? (MediaQuery.sizeOf(context).height * 0.62)
                .clamp(500.0, 640.0).toDouble()
            : (MediaQuery.sizeOf(context).height * 0.46)
                .clamp(280.0, 390.0).toDouble(),
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) {
              if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                _move(-1);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                _move(1);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.select ||
                  event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                widget.onTap(item);
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => widget.onTap(item),
              child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              fit: StackFit.expand,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 450),
                  child: item.backdrop.isNotEmpty
                      ? CachedNetworkImage(
                          key: ValueKey(item.backdrop),
                          imageUrl: item.backdrop,
                          fit: BoxFit.cover,
                        )
                      : Container(key: ValueKey(item.id), color: _surface),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: tv ? Alignment.centerRight : Alignment.topCenter,
                      end: tv ? Alignment.centerLeft : Alignment.bottomCenter,
                      colors: tv
                          ? [Colors.transparent, Colors.black87]
                          : [Colors.black12, Colors.transparent, Colors.black87],
                      stops: tv ? [0.05, 1] : [0, 0.28, 1],
                    ),
                  ),
                ),
                Align(
                  alignment: tv ? Alignment.centerLeft : Alignment.bottomLeft,
                  child: Padding(
                    padding: EdgeInsets.all(tv ? 28 : 18),
                    child: SizedBox(
                      width: tv ? 620 : (MediaQuery.sizeOf(context).width * 0.84).clamp(220.0, 380.0).toDouble(),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('EM DESTAQUE', style: TextStyle(
                            color: _accent, fontSize: 10,
                            fontWeight: FontWeight.w900, letterSpacing: 1.4,
                          )),
                          const SizedBox(height: 8),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: Text(item.title, key: ValueKey(item.id),
                              maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.white, fontFamily: 'Arial',
                                fontSize: tv ? 46 : 24, fontWeight: FontWeight.w900,
                                shadows: const [Shadow(color: Colors.black87, blurRadius: 1.2, offset: Offset(0, 0.6))])),
                          ),
                          const SizedBox(height: 7),
                          Text([
                            item.year,
                            if (item.rating > 0) '★ ${item.rating.toStringAsFixed(1)}',
                          ].where((s) => s.isNotEmpty).join(' · '),
                            style: TextStyle(color: Colors.white70, fontSize: tv ? 13 : 11)),
                          const SizedBox(height: 10),
                          Text(item.overview, maxLines: tv ? 3 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.35)),
                          const SizedBox(height: 14),
                          _Action(label: 'Ver detalhes', icon: Icons.play_arrow_rounded,
                            onTap: () => widget.onTap(item), autofocus: true),
                          const SizedBox(height: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.label, required this.icon, required this.onTap, this.disabled = false, this.autofocus = false});
  final String label; final IconData icon; final VoidCallback onTap; final bool disabled, autofocus;
  @override Widget build(BuildContext context) => Focus(autofocus: autofocus, canRequestFocus: !disabled, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    return InkWell(onTap: disabled ? null : onTap, borderRadius: BorderRadius.circular(24), child: AnimatedContainer(duration: const Duration(milliseconds: 120), padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
      decoration: BoxDecoration(color: focused ? _accent : Colors.white.withOpacity(.08), borderRadius: BorderRadius.circular(24), border: Border.all(color: focused ? Colors.white : Colors.white24, width: focused ? 2 : 1)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 21, color: disabled ? Colors.white24 : Colors.white), const SizedBox(width: 7), Text(label, style: TextStyle(color: disabled ? Colors.white30 : Colors.white, fontWeight: FontWeight.w800, fontSize: 13))])));
  }));
}

class _Episode extends StatelessWidget {
  const _Episode({required this.e, required this.tv, this.onPlay});
  final Map<String, dynamic> e;
  final bool tv;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    final still = (e['still_path'] ?? '').toString();
    final enabled = onPlay != null;
    return SizedBox(
      // Fit the still and text inside the fixed-height episode rail.
      // The former 380px TV card caused a vertical RenderFlex overflow.
      width: tv ? 340 : 280,
      child: Builder(builder: (itemContext) => Focus(
        canRequestFocus: enabled,
        onFocusChange: (focused) {
          if (focused && tv && enabled) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
                itemContext, alignment: 0.5,
                duration: const Duration(milliseconds: 190),
                curve: Curves.easeOutCubic,
              ));
            });
          }
        },
        onKeyEvent: (_, event) {
          if (enabled && event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.select ||
               event.logicalKey == LogicalKeyboardKey.enter ||
               event.logicalKey == LogicalKeyboardKey.numpadEnter ||
               event.logicalKey == LogicalKeyboardKey.gameButtonA ||
               event.logicalKey == LogicalKeyboardKey.space)) {
            onPlay!();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Builder(builder: (context) {
          final focused = Focus.of(context).hasFocus;
          return InkWell(
            onTap: onPlay,
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 130),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: focused ? _accent.withOpacity(.16) : _surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: focused ? Colors.white : Colors.white12,
                  width: focused ? 2.6 : 1,
                ),
                boxShadow: focused ? [
                  BoxShadow(color: _accent.withOpacity(.32), blurRadius: 16, spreadRadius: 1),
                ] : const [],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: still.isEmpty
                          ? const ColoredBox(
                              color: Colors.black26,
                              child: Icon(Icons.live_tv, color: Colors.white30, size: 34),
                            )
                          : CachedNetworkImage(
                              imageUrl: 'https://image.tmdb.org/t/p/w500' + still,
                              fit: BoxFit.cover,
                              memCacheWidth: ((tv ? 640 : 480) * MediaQuery.devicePixelRatioOf(context)).round(),
                              memCacheHeight: ((tv ? 360 : 270) * MediaQuery.devicePixelRatioOf(context)).round(),
                              fadeInDuration: const Duration(milliseconds: 120),
                              fadeOutDuration: const Duration(milliseconds: 80),
                              errorWidget: (_, __, ___) => const ColoredBox(
                                color: _surface,
                                child: Icon(Icons.live_tv, color: Colors.white30, size: 34),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    'E' + (e['episode_number'] ?? '').toString() + ' · ' +
                        (e['name'] ?? 'Episódio').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: tv ? 13 : 12,
                       height: 1.15,
                     ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    (e['overview'] ?? '').toString().isEmpty
                        ? 'Selecionar para reproduzir'
                        : (e['overview'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10, height: 1.2),
                  ),
                ],
              ),
            ),
          );
        }),
      )),
    );
  }
}



class _KmMediaPlayerPreferences {
  static Future<void> _queue = Future.value();
  static Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/km_cache');
      if (!await directory.exists()) await directory.create(recursive: true);
      return File('${directory.path}/media_player_preferences.json');
    } catch (_) { return null; }
  }

  static Future<Map<String, dynamic>> load() async {
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  static Future<void> save(Map<String, dynamic> value) async {
    _queue = _queue.then((_) async {
      try {
        final file = await _file();
        if (file == null) return;
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(jsonEncode(value), flush: true);
        await temporary.rename(file.path);
      } catch (_) {
        // Preference persistence must never interrupt playback.
      }
    });
    await _queue;
  }
}

class KmMediaPlayerScreen extends StatefulWidget {
  const KmMediaPlayerScreen({
    super.key,
    required this.title,
    required this.streams,
    this.additionalSubtitles,
    this.preferredAudioLanguage = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String title;
  final List<KmMediaStream> streams;
  final Future<List<KmMediaSubtitle>>? additionalSubtitles;
  final String preferredAudioLanguage;
  final bool wideLayout;
  final bool restorePortrait;

  @override
  State<KmMediaPlayerScreen> createState() => _KmMediaPlayerScreenState();
}

class _KmMediaPlayerScreenState extends State<KmMediaPlayerScreen> {
  static const MethodChannel _channel = MethodChannel('km.newpipe/extractor');
  Timer? _pollTimer;
  Timer? _hideTimer;
  Timer? _bufferingTimer;
  late List<KmMediaStream> _streams;
  int _sourceIndex = 0;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _playing = false;
  bool _playWhenReady = false;
  bool _buffering = true;
  bool _starting = true;
  bool _controlsVisible = true;
  bool _switching = false;
  bool _sourcePromptOpen = false;
  bool _sourcePromptShown = false;
  bool _lateSubtitleRestartPending = false;
  String? _error;
  KmMediaSubtitle? _selectedSubtitle;
  double _subtitleSize = 0.052;
  double _playbackSpeed = 1.0;
  double _playerVolume = 1.0;
  String _videoResizeMode = 'fit';
  String _preferredSubtitleLanguage = '';
  String _preferredAudioTrack = '';
  final FocusNode _playPauseFocusNode = FocusNode(debugLabel: 'KM movie player play pause');

  @override
  void initState() {
    super.initState();
    _streams = List<KmMediaStream>.of(widget.streams);
    _selectedSubtitle = _preferredSubtitleFor(_streams.first);
    _loadAdditionalSubtitles();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Only a portrait Android session is rotated for films/episodes. The
      // original orientation is restored when the player route closes.
      if (defaultTargetPlatform == TargetPlatform.android &&
          !widget.wideLayout && widget.restorePortrait) {
        _forcedLandscape = true;
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await _restorePlayerPreferences();
      if (mounted) await _startAt(0);
    });
    _pollTimer = Timer.periodic(const Duration(milliseconds: 650), (_) => _refreshState());
    _scheduleHide();
  }

  void _loadAdditionalSubtitles() {
    final future = widget.additionalSubtitles;
    if (future == null) return;
    unawaited(future.then((additional) {
      if (!mounted || additional.isEmpty) return;
      KmMediaSubtitle? preferred;
      setState(() {
        _streams = _streams.map((stream) {
          final unique = <String, KmMediaSubtitle>{
            for (final subtitle in stream.subtitles) subtitle.url: subtitle,
          };
          for (final subtitle in additional) {
            unique.putIfAbsent(subtitle.url, () => subtitle);
          }
          return KmMediaStream(
            name: stream.name,
            title: stream.title,
            url: stream.url,
            quality: stream.quality,
            qualityHeight: stream.qualityHeight,
            addon: stream.addon,
            subtitles: unique.values.toList(),
            requestHeaders: stream.requestHeaders,
            torrentUri: stream.torrentUri,
            infoHash: stream.infoHash,
            fileIndex: stream.fileIndex,
            seedCount: stream.seedCount,
            originalAudio: stream.originalAudio,
          );
        }).toList();
        if (_selectedSubtitle == null && _preferredSubtitleLanguage != 'off') {
          preferred = _preferredSubtitleFor(_streams[_sourceIndex]);
          _selectedSubtitle = preferred;
        }
      });
      if (preferred != null) {
        if (_switching) {
          _lateSubtitleRestartPending = true;
        } else if (!_starting && _error == null) {
          unawaited(_startAt(
            _sourceIndex,
            startPositionMs: _positionMs,
            playWhenReady: _playWhenReady,
          ));
        }
      }
    }).catchError((_) {}));
  }

  bool _forcedLandscape = false;

  Future<void> _restorePlayerPreferences() async {
    final saved = await _KmMediaPlayerPreferences.load();
    if (!mounted) return;
    _subtitleSize = ((saved['subtitleSize'] as num?)?.toDouble() ?? 0.052).clamp(0.035, 0.085).toDouble();
    _playbackSpeed = ((saved['playbackSpeed'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 2.0).toDouble();
    _playerVolume = ((saved['volume'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0).toDouble();
    _videoResizeMode = (saved['videoResizeMode'] ?? 'fit').toString();
    _preferredSubtitleLanguage = (saved['subtitleLanguage'] ?? '').toString();
    _preferredAudioTrack = (saved['audioTrack'] ?? '').toString();
    final stream = _streams.first;
    _selectedSubtitle = _preferredSubtitleFor(stream);
    setState(() {});
  }

  Future<void> _savePlayerPreferences() async {
    await _KmMediaPlayerPreferences.save({
      'subtitleSize': _subtitleSize,
      'playbackSpeed': _playbackSpeed,
      'volume': _playerVolume,
      'videoResizeMode': _videoResizeMode,
      'subtitleLanguage': _preferredSubtitleLanguage,
      'audioTrack': _preferredAudioTrack,
    });
  }

  Future<void> _applySavedAudioTrack() async {
    if (_preferredAudioTrack.trim().isEmpty) return;
    try {
      final tracks = await _channel.invokeListMethod<dynamic>('audioTracksNative') ?? [];
      final wanted = _preferredAudioTrack.toLowerCase().split('|');
      for (final raw in tracks) {
        if (raw is! Map) continue;
        final language = (raw['language'] ?? '').toString().toLowerCase();
        final label = (raw['label'] ?? '').toString().toLowerCase();
        if (wanted.any((part) => part.isNotEmpty && (language == part || label.contains(part)))) {
          await _channel.invokeMethod('selectAudioTrackNative', {
            'groupIndex': raw['groupIndex'], 'trackIndex': raw['trackIndex'],
          });
          return;
        }
      }
    } catch (_) {}
  }

  KmMediaSubtitle? _preferredSubtitleFor(KmMediaStream stream) {
    if (_preferredSubtitleLanguage == 'off') return null;
    final subtitles = stream.subtitles;
    if (_preferredSubtitleLanguage.isNotEmpty) {
      final wanted = _preferredSubtitleLanguage.toLowerCase();
      for (final subtitle in subtitles) {
        if ((subtitle.lang ?? '').toLowerCase() == wanted ||
            subtitle.language.toLowerCase() == wanted) return subtitle;
      }
    }
    // Portuguese is the default subtitle language for KM.
    // If OpenSubtitles has no Portuguese match, leave subtitles off and
    // preserve every available OpenSubtitles result in the selection menu.
    for (final subtitle in subtitles) {
      final language = (subtitle.lang ?? '').toLowerCase().replaceAll('_', '-');
      final label = subtitle.language.toLowerCase();
      if (language == 'pt' || language == 'por' ||
          language == 'pt-br' || language == 'pt-pt' ||
          label.contains('portuguese') || label.contains('português')) {
        return subtitle;
      }
    }
    return null;
  }

  String _subtitleMime(KmMediaSubtitle subtitle) {
    final format = (subtitle.format ?? subtitle.url.split('?').first.split('.').last).toLowerCase();
    if (format == 'vtt' || format == 'webvtt') return 'text/vtt';
    if (format == 'ttml' || format == 'xml') return 'application/ttml+xml';
    return 'application/x-subrip';
  }

  void _watchBuffering(bool buffering) {
    if (!buffering) {
      _bufferingTimer?.cancel();
      _bufferingTimer = null;
      _sourcePromptShown = false;
      return;
    }
    if (_bufferingTimer != null || _sourcePromptShown) return;
    _bufferingTimer = Timer(const Duration(seconds: 20), () {
      _bufferingTimer = null;
      if (!mounted || !_buffering || _sourcePromptShown || _switching) return;
      _sourcePromptShown = true;
      if (_sourceIndex + 1 < _streams.length) {
        // A source that remains stalled after becoming ready is treated as
        // unhealthy; automatically continue to the next ranked source.
        unawaited(_startAt(
          _sourceIndex + 1,
          startPositionMs: _positionMs,
          playWhenReady: true,
        ));
      } else {
        _showSources();
      }
    });
  }

  Future<void> _startAt(int index, {int startPositionMs = 0, bool playWhenReady = true}) async {
    if (index < 0 || index >= _streams.length || _switching) return;
    if (!mounted) return;
    final requestedSourceChanged = index != _sourceIndex;
    _switching = true;
    _sourcePromptShown = false;
    _bufferingTimer?.cancel();
    _bufferingTimer = null;
    setState(() {
      _sourceIndex = index;
      _starting = true;
      _buffering = true;
      _playWhenReady = playWhenReady;
      _error = null;
    });
    String lastError = 'A fonte não respondeu a tempo.';
    for (var candidate = index; candidate < _streams.length; candidate++) {
      final stream = _streams[candidate];
      if (!stream.isDirectHttp && !stream.isTorrent) continue;
      try {
        if (!mounted) { _switching = false; return; }
        setState(() {
          _sourceIndex = candidate;
          if (requestedSourceChanged || candidate != index) {
            _selectedSubtitle = _preferredSubtitleFor(stream);
          }
        });
        // A fallback candidate is about to be started with the newly loaded
        // subtitle list, so it no longer needs a second restart afterwards.
        if (candidate > index) _lateSubtitleRestartPending = false;
        final args = <String, dynamic>{
          'preferredAudioLanguage': widget.preferredAudioLanguage,
          'startPositionMs': startPositionMs,
          'playWhenReady': playWhenReady,
        };
        if (stream.isTorrent) {
          args.addAll({
            'torrentUri': stream.torrentUri,
            'fileIndex': stream.fileIndex ?? -1,
          });
        } else {
          final playbackUrl = stream.url!;
          args.addAll({
            'videoUrl': playbackUrl,
            'videoMimeType': playbackUrl.toLowerCase().contains('.m3u8')
                ? 'application/x-mpegURL'
                : '',
            'headers': stream.requestHeaders,
            'useYoutubeHeaders': false,
          });
        }
        final subtitle = _selectedSubtitle;
        if (subtitle != null) {
          args.addAll({
            'subtitleUrl': subtitle.url,
            'subtitleMimeType': _subtitleMime(subtitle),
            'subtitleLanguage': subtitle.lang ?? 'por',
            'subtitleLabel': subtitle.language,
          });
        }
        if (stream.isTorrent) {
          await _channel.invokeMethod('playTorrentNative', args)
              .timeout(const Duration(seconds: 12));
        } else {
          await _channel.invokeMethod('playNative', args)
              .timeout(const Duration(seconds: 12));
        }
        // READY only means that ExoPlayer accepted the media. Keep the
        // loading state until an actual video frame has been rendered.
        final readyDeadline = DateTime.now().add(
          stream.isTorrent ? const Duration(seconds: 30) : const Duration(seconds: 10),
        );
        Map<String, dynamic>? readyState;
        while (DateTime.now().isBefore(readyDeadline)) {
          if (!mounted) { _switching = false; return; }
          final state = await _channel
              .invokeMapMethod<String, dynamic>('nativeState')
              .timeout(const Duration(seconds: 2));
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          if (state?['ready'] == true) {
            readyState = state;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        if (readyState == null) {
          throw TimeoutException('O servidor não ficou pronto a tempo.');
        }

        final frameDeadline = DateTime.now().add(
          stream.isTorrent ? const Duration(seconds: 10) : const Duration(seconds: 8),
        );
        Map<String, dynamic>? frameState;
        while (DateTime.now().isBefore(frameDeadline)) {
          if (!mounted) { _switching = false; return; }
          final state = await _channel
              .invokeMapMethod<String, dynamic>('nativeState')
              .timeout(const Duration(seconds: 2));
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          final width = (state?['videoWidth'] as num?)?.toInt() ?? 0;
          final height = (state?['videoHeight'] as num?)?.toInt() ?? 0;
          if (state?['renderedFirstFrame'] == true && width > 0 && height > 0) {
            frameState = state;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        if (frameState == null) {
          throw TimeoutException('A fonte não apresentou a primeira imagem.');
        }
        if (!mounted) { _switching = false; return; }
        setState(() {
          _starting = false;
          _buffering = frameState?['buffering'] == true;
          _playing = frameState?['playing'] == true;
          _playWhenReady = frameState?['playWhenReady'] == true;
          _positionMs = (frameState?['positionMs'] as num?)?.toInt() ?? startPositionMs;
          _durationMs = (frameState?['durationMs'] as num?)?.toInt() ?? 0;
          _error = null;
        });
        await _channel.invokeMethod('setSubtitleSize', {'size': _subtitleSize}).catchError((_) {});
        await _channel.invokeMethod('setPlaybackSpeedNative', {'speed': _playbackSpeed}).catchError((_) {});
        await _channel.invokeMethod('setVolumeNative', {'volume': _playerVolume}).catchError((_) {});
        await _channel.invokeMethod('setVideoResizeModeNative', {'mode': _videoResizeMode}).catchError((_) {});
        await _applySavedAudioTrack();
        _switching = false;
        _watchBuffering(_buffering);
        _scheduleHide();
        if (_lateSubtitleRestartPending && _selectedSubtitle != null) {
          _lateSubtitleRestartPending = false;
          final resumePosition = _positionMs;
          final resumePlayback = _playWhenReady;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(_startAt(
                _sourceIndex,
                startPositionMs: resumePosition,
                playWhenReady: resumePlayback,
              ));
            }
          });
        }
        return;
      } catch (error) {
        if (!mounted) { _switching = false; return; }
        lastError = error.toString().replaceFirst('Exception: ', '');
      }
    }
    if (mounted) {
      setState(() {
        _starting = false;
        _buffering = false;
        _playing = false;
        _playWhenReady = false;
        _error = 'Não foi possível iniciar nenhuma fonte compatível. $lastError';
      });
    }
    _switching = false;
    _lateSubtitleRestartPending = false;
    _watchBuffering(false);
    if (mounted) await _showSources();
  }

  Future<void> _refreshState() async {
    if (!mounted || _switching) return;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted || state == null) return;
      final error = (state['error'] ?? '').toString();
      if (error.isNotEmpty && !_starting) {
        _bufferingTimer?.cancel();
        _bufferingTimer = null;
        setState(() => _error = 'A ligação foi interrompida: $error');
        // If a source fails after playback has started, try the next
        // compatible source automatically. Preserve the current position
        // and the player's play/pause intent.
        if (_sourceIndex + 1 < _streams.length) {
          await _startAt(
            _sourceIndex + 1,
            startPositionMs: _positionMs,
            playWhenReady: state['playWhenReady'] == true,
          );
        } else if (!_sourcePromptShown) {
          _sourcePromptShown = true;
          await _showSources();
        }
        return;
      }
      setState(() {
        _playing = state['playing'] == true;
        _playWhenReady = state['playWhenReady'] == true;
        _buffering = state['buffering'] == true;
        _positionMs = (state['positionMs'] as num?)?.toInt() ?? _positionMs;
        _durationMs = (state['durationMs'] as num?)?.toInt() ?? _durationMs;
      });
      _watchBuffering(_buffering);
    } catch (_) {}
  }

  Future<void> _togglePlayback() async {
    try {
      if (_playWhenReady) {
        await _channel.invokeMethod('pauseNative');
      } else {
        await _channel.invokeMethod('resumeNative');
      }
      _revealControls();
      await _refreshState();
      if (_playWhenReady) _scheduleHide();
    } catch (_) {}
  }

  Future<void> _seekTo(int position) async {
    if (!mounted) return;
    // The native player queues seeks until ExoPlayer publishes a real timeline.
    // Keep remote fast-forward/rewind responsive even during initial buffering,
    // without inventing a duration that could clamp the target back to zero.
    final safe = (_durationMs > 0
        ? position.clamp(0, _durationMs)
        : position.clamp(0, 0x7fffffff)).toInt();
    try {
      await _channel.invokeMethod('seekNative', {'positionMs': safe});
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted) return;
      final actual = (state?['positionMs'] as num?)?.toInt();
      final duration = (state?['durationMs'] as num?)?.toInt() ?? _durationMs;
      setState(() {
        _positionMs = actual != null && (actual - safe).abs() < 2500
            ? actual
            : safe;
        if (duration > 0) _durationMs = duration;
      });
    } catch (_) {}
  }

  Future<void> _selectSource(int selected) async {
    if (!mounted || selected < 0 || selected >= _streams.length) return;

    // Read ExoPlayer immediately before switching. The Flutter "playing"
    // flag can be false while a stream is buffering even though playback
    // is still requested; using it here could make the newly selected source
    // appear not to have switched because it starts paused.
    var resumePosition = _positionMs;
    var resumePlayback = _playWhenReady;
    try {
      final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
      final nativePosition = (state?['positionMs'] as num?)?.toInt();
      if (nativePosition != null && nativePosition >= 0) {
        resumePosition = nativePosition;
      }
      if (state != null && state['playWhenReady'] is bool) {
        resumePlayback = state['playWhenReady'] == true;
      }
    } catch (_) {
      // Keep the last Flutter snapshot if the native state is temporarily unavailable.
    }
    if (!mounted) return;
    setState(() {
      _positionMs = resumePosition;
      _playWhenReady = resumePlayback;
    });
    // Selecting the current row is also a useful explicit retry.
    await _startAt(selected, startPositionMs: resumePosition, playWhenReady: resumePlayback);
  }

  Future<void> _showSources() async {
    if (!mounted || _sourcePromptOpen) return;
    _sourcePromptOpen = true;
    int? selected;
    try {
      selected = await showModalBottomSheet<int>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => FractionallySizedBox(
          heightFactor: 0.78,
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 20),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Text('Escolher servidor', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
                ),
                for (var i = 0; i < _streams.length; i++)
                  Card(
                    color: i == _sourceIndex ? _accent.withOpacity(0.16) : const Color(0xFF202020),
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      autofocus: i == _sourceIndex,
                      selected: i == _sourceIndex,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      leading: Icon(
                        i == _sourceIndex ? Icons.radio_button_checked : Icons.play_circle_outline_rounded,
                        color: i == _sourceIndex ? _accent : Colors.white70,
                      ),
                      title: Text(
                        _streams[i].name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '${_streams[i].quality} · ${_streams[i].addon}'
                        '${_streams[i].seedCount == null ? '' : ' · ${_streams[i].seedCount} seeds'}'
                        '${_streams[i].originalAudio ? ' · Áudio original' : ''}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                      trailing: i == _sourceIndex
                          ? const Icon(Icons.check_circle_rounded, color: _accent)
                          : const Icon(Icons.chevron_right_rounded, color: Colors.white38),
                      onTap: () => Navigator.pop(sheetContext, i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    } finally {
      _sourcePromptOpen = false;
    }
    if (!mounted || selected == null) return;
    await _selectSource(selected);
  }

  Future<void> _showSubtitles() async {
    var sheetSubtitleSize = _subtitleSize;
    final availableSubtitles = _streams[_sourceIndex].subtitles;
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(builder: (context, setSheetState) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, 10),
            child: Text('Legendas', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          ListTile(
            autofocus: true,
            leading: Icon(_selectedSubtitle == null ? Icons.radio_button_checked : Icons.radio_button_off, color: Colors.white),
            title: const Text('Sem legendas', style: TextStyle(color: Colors.white)),
            onTap: () => Navigator.pop(context, ''),
          ),
          for (final subtitle in availableSubtitles)
            ListTile(
              leading: Icon(subtitle.url == _selectedSubtitle?.url ? Icons.radio_button_checked : Icons.radio_button_off, color: subtitle.url == _selectedSubtitle?.url ? _accent : Colors.white54),
              title: Text(subtitle.language, style: const TextStyle(color: Colors.white)),
              onTap: () => Navigator.pop(context, subtitle.url),
            ),
          const Divider(color: Colors.white12, height: 24),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [const Expanded(child: Text('Tamanho da letra', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700))), Text('${(sheetSubtitleSize * 100).round()}%', style: const TextStyle(color: Colors.white70))]),
            Slider(value: sheetSubtitleSize, min: 0.035, max: 0.085, divisions: 10, activeColor: _accent,
              onChanged: (value) {
                setSheetState(() => sheetSubtitleSize = value);
                setState(() => _subtitleSize = value);
                _channel.invokeMethod('setSubtitleSize', {'size': value}).catchError((_) {});
                unawaited(_savePlayerPreferences());
              }),
            const Text('Pré-visualização Arial', style: TextStyle(fontFamily: 'Arial', color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
          ])),
        ],
      ))),
    );
    if (selected == null) return;
    final next = selected.isEmpty
        ? null
        : availableSubtitles.firstWhere((subtitle) => subtitle.url == selected);
    if (next?.url == _selectedSubtitle?.url) return;
    final old = _selectedSubtitle;
    setState(() {
      _selectedSubtitle = next;
      _preferredSubtitleLanguage = next == null ? 'off' : (next.lang ?? next.language);
    });
    unawaited(_savePlayerPreferences());
    await _startAt(_sourceIndex, startPositionMs: _positionMs, playWhenReady: _playing);
    if (_error != null && mounted) setState(() => _selectedSubtitle = old);
  }

  Future<void> _showAudioTracks() async {
    try {
      final tracks = await _channel.invokeListMethod<dynamic>('audioTracksNative') ?? [];
      if (!mounted) return;
      if (tracks.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Esta fonte não disponibiliza faixas de áudio selecionáveis.')),
        );
        return;
      }
      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        builder: (context) => SafeArea(child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
            for (final item in tracks)
              ListTile(
                autofocus: item == tracks.first,
                leading: Icon(item['selected'] == true ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: item['selected'] == true ? _accent : Colors.white54),
                title: Text('${item['language']} · ${item['label']}', style: const TextStyle(color: Colors.white)),
                subtitle: Text(((item['channels'] as num?) ?? 0) > 0 ? '${item['channels']} canais' : 'Faixa de áudio',
                    style: const TextStyle(color: Colors.white54)),
                onTap: () => Navigator.pop(context, Map<String, dynamic>.from(item as Map)),
              ),
          ],
        )),
      );
      if (selected == null) return;
      await _channel.invokeMethod('selectAudioTrackNative', {
        'groupIndex': selected['groupIndex'], 'trackIndex': selected['trackIndex'],
      });
      _preferredAudioTrack = '${selected['language'] ?? ''}|${selected['label'] ?? ''}'.toLowerCase();
      unawaited(_savePlayerPreferences());
      _revealControls();
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível mudar o áudio: $error')),
      );
    }
  }

  Future<void> _showPlaybackSpeed() async {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    final selected = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: FocusTraversalGroup(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Velocidade de reprodução', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
        for (final speed in speeds)
          ListTile(
            autofocus: speed == speeds.first,
            title: Text(speed == 1.0 ? 'Normal (1x)' : '${speed}x',
                style: TextStyle(color: Colors.white, fontWeight: speed == _playbackSpeed ? FontWeight.w900 : FontWeight.normal)),
            trailing: speed == _playbackSpeed ? const Icon(Icons.check, color: _accent) : null,
            onTap: () => Navigator.pop(context, speed),
          ),
      ]))),
    );
    if (selected == null) return;
    await _channel.invokeMethod('setPlaybackSpeedNative', {'speed': selected});
    if (mounted) {
      setState(() => _playbackSpeed = selected);
      unawaited(_savePlayerPreferences());
    }
  }

  Future<void> _showVolume() async {
    var value = _playerVolume;
    final selected = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (sheetContext) => StatefulBuilder(builder: (context, setSheetState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Icon(Icons.volume_up_rounded, color: Colors.white70),
              const SizedBox(width: 12),
              const Expanded(child: Text('Volume do leitor', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
              Text('${(value * 100).round()}%', style: const TextStyle(color: Colors.white70)),
            ]),
            Slider(
              autofocus: true,
              value: value, min: 0, max: 1, divisions: 20, activeColor: _accent,
              onChanged: (next) {
                setSheetState(() => value = next);
                _channel.invokeMethod('setVolumeNative', {'volume': next}).catchError((_) {});
              },
            ),
            TextButton(
              onPressed: () {
                setSheetState(() => value = 1.0);
                _channel.invokeMethod('setVolumeNative', {'volume': 1.0}).catchError((_) {});
              },
              child: const Text('Repor 100%'),
            ),
          ]),
        ),
      )),
    );
    if (selected != null && mounted) setState(() => _playerVolume = selected);
    else if (mounted) setState(() => _playerVolume = value);
    if (mounted) unawaited(_savePlayerPreferences());
  }

  Future<void> _showVideoFit() async {
    const modes = <String, String>{
      'fit': 'Ajustar (imagem completa)',
      'zoom': 'Ampliar (preencher e cortar)',
      'fill': 'Preencher (pode deformar)',
    };
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: FocusTraversalGroup(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900))),
        for (final entry in modes.entries)
          ListTile(
            autofocus: entry.key == modes.keys.first,
            title: Text(entry.value, style: const TextStyle(color: Colors.white)),
            trailing: entry.key == _videoResizeMode ? const Icon(Icons.check, color: _accent) : null,
            onTap: () => Navigator.pop(context, entry.key),
          ),
      ]))),
    );
    if (selected == null) return;
    await _channel.invokeMethod('setVideoResizeModeNative', {'mode': selected});
    if (mounted) {
      setState(() => _videoResizeMode = selected);
      unawaited(_savePlayerPreferences());
    }
  }

  Future<void> _showPlayerOptions() async {
    if (!mounted) return;
    final panel = FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Text('Opções do leitor', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w900)),
          ),
          ListTile(
            autofocus: true,
            leading: const Icon(Icons.video_library, color: Colors.white70),
            title: const Text('Mudar fonte', style: TextStyle(color: Colors.white, fontSize: 16)),
            subtitle: const Text('Escolher outro stream', style: TextStyle(color: Colors.white54)),
            onTap: () {
              Navigator.pop(context);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _showSources();
              });
            },
          ),
          ListTile(leading: const Icon(Icons.audiotrack, color: Colors.white70), title: const Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Idioma e faixa original', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showAudioTracks(); }),
          ListTile(leading: const Icon(Icons.subtitles, color: Colors.white70), title: const Text('Legendas e tamanho', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Ativar, escolher idioma e ajustar letra', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showSubtitles(); }),
          ListTile(leading: const Icon(Icons.speed, color: Colors.white70), title: Text('Velocidade · ${_playbackSpeed}x', style: const TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showPlaybackSpeed(); }),
          ListTile(leading: const Icon(Icons.volume_up, color: Colors.white70), title: const Text('Volume', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVolume(); }),
          ListTile(leading: const Icon(Icons.aspect_ratio, color: Colors.white70), title: const Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVideoFit(); }),
          const Divider(color: Colors.white12, height: 12),
          ListTile(leading: const Icon(Icons.refresh, color: Colors.white70), title: const Text('Reiniciar fonte atual', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _startAt(_sourceIndex, startPositionMs: 0, playWhenReady: true); }),
          ListTile(leading: const Icon(Icons.skip_next, color: Colors.white70), title: const Text('Tentar próxima fonte', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); if (_sourceIndex + 1 < _streams.length) { _startAt(_sourceIndex + 1, startPositionMs: _positionMs, playWhenReady: _playing); } else { _showSources(); } }),
          ListTile(leading: const Icon(Icons.replay, color: Colors.white70), title: const Text('Voltar ao início', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _seekTo(0); }),
        ],
      ),
    );
    final sheetTheme = Theme.of(context).copyWith(
      colorScheme: Theme.of(context).colorScheme.copyWith(primary: _accent),
      focusColor: _accent.withOpacity(0.24),
      splashColor: _accent.withOpacity(0.14),
      highlightColor: _accent.withOpacity(0.10),
    );
    if (widget.wideLayout) {
      await showDialog<void>(
        context: context,
        barrierColor: Colors.black87,
        builder: (dialogContext) => Theme(
          data: sheetTheme,
          child: Dialog(
            backgroundColor: const Color(0xFF151515),
            insetPadding: const EdgeInsets.symmetric(horizontal: 48, vertical: 32),
            child: SizedBox(
              width: 600,
              height: MediaQuery.of(dialogContext).size.height * 0.78,
              child: panel,
            ),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: const Color(0xFF151515),
        isScrollControlled: true,
        builder: (_) => Theme(
          data: sheetTheme,
          child: SafeArea(child: panel),
        ),
      );
    }
    _revealControls();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playWhenReady || _starting || _switching) return;
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_playWhenReady || _starting || _switching) return;
      _playPauseFocusNode.unfocus();
      setState(() => _controlsVisible = false);
    });
  }

  void _revealControls({bool focusPlayPause = false}) {
    if (!_controlsVisible && mounted) setState(() => _controlsVisible = true);
    if (focusPlayPause) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controlsVisible) _playPauseFocusNode.requestFocus();
      });
    }
    _scheduleHide();
  }

  String _time(int milliseconds) {
    final seconds = (milliseconds ~/ 1000).clamp(0, 999999);
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final rest = seconds % 60;
    return hours > 0
        ? '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}'
        : '${minutes.toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}';
  }

  Future<void> _close() async {
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _bufferingTimer?.cancel();
    try { await _channel.invokeMethod('stopNative'); } catch (_) {}
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _hideTimer?.cancel();
    _bufferingTimer?.cancel();
    _channel.invokeMethod('stopNative').catchError((_) {});
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (_forcedLandscape && widget.restorePortrait) {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    }
    _playPauseFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final maxDuration = _durationMs > 0 ? _durationMs.toDouble() : 1.0;
    final position = _positionMs.clamp(0, _durationMs > 0 ? _durationMs : 0).toDouble();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            _close();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPlayPause) {
            _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPlay) {
            if (!_playWhenReady) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPause) {
            if (_playWhenReady) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaFastForward) {
            _seekTo(_positionMs + 30000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaRewind) {
            _seekTo(_positionMs - 10000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space) {
            _revealControls(focusPlayPause: true);
            return KeyEventResult.handled;
          }
          if (!_controlsVisible) {
            _revealControls();
            if (key == LogicalKeyboardKey.arrowLeft) {
              _seekTo(_positionMs - 10000);
            } else if (key == LogicalKeyboardKey.arrowRight) {
              _seekTo(_positionMs + 30000);
            }
            // Any remote key wakes the hidden overlay; the first key is used
            // only to reveal controls, avoiding accidental activation.
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Theme(
          data: Theme.of(context).copyWith(
            focusColor: _accent.withOpacity(0.28),
            hoverColor: _accent.withOpacity(0.18),
            splashColor: _accent.withOpacity(0.16),
            highlightColor: _accent.withOpacity(0.10),
          ),
          child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _revealControls,
            onPanDown: (_) => _revealControls(),
            child: Stack(fit: StackFit.expand, children: [
          if (isAndroid)
            const AndroidView(viewType: 'km.exoplayer/player')
          else
            const Center(child: Text('O leitor KM está disponível em Android.', style: TextStyle(color: Colors.white70))),
          if (_starting)
            const Center(child: CircularProgressIndicator(color: _accent)),
          if (_buffering && !_starting && _playWhenReady && !_switching)
            const _KMBufferingOverlay(),
          if (_error != null)
            Center(child: Padding(
              padding: const EdgeInsets.all(28),
              child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, height: 1.5)),
            )),
          if (_controlsVisible)
            Positioned.fill(child: DecoratedBox(
              decoration: const BoxDecoration(gradient: LinearGradient(
                begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Color(0xAA000000), Colors.transparent, Color(0xDD000000)],
                stops: [0, .48, 1],
              )),
            )),
          if (_controlsVisible)
            SafeArea(child: Column(children: [
              Row(children: [
                IconButton(autofocus: widget.wideLayout, iconSize: widget.wideLayout ? 30 : 24, onPressed: _close, icon: const Icon(Icons.arrow_back_rounded, color: Colors.white)),
                Expanded(child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
              ]),
              const Spacer(),
              if (_error != null)
                TextButton.icon(onPressed: () => _startAt(_sourceIndex), icon: const Icon(Icons.refresh), label: const Text('Tentar novamente')),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
                child: Column(children: [
                  Slider(
                    value: position.clamp(0, maxDuration).toDouble(),
                    min: 0,
                    max: maxDuration,
                    onChanged: _durationMs <= 0 ? null : (value) => setState(() => _positionMs = value.round()),
                    onChangeEnd: _durationMs <= 0 ? null : (value) => _seekTo(value.round()),
                    activeColor: _accent,
                    inactiveColor: Colors.white24,
                  ),
                  Row(children: [
                    Text(_time(_positionMs), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                    const Spacer(),
                    Text('${_sourceIndex + 1}/${_streams.length} · ${_streams[_sourceIndex].quality}',
                      style: const TextStyle(color: Colors.white54, fontSize: 10)),
                    const Spacer(),
                    Text(_time(_durationMs), style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  ]),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs - 10000), icon: Icon(Icons.replay_10_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                    const SizedBox(width: 18),
                    IconButton(
                      focusNode: _playPauseFocusNode,
                      onPressed: _togglePlayback,
                      iconSize: 46,
                      icon: Icon(_playWhenReady ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded, color: Colors.white),
                    ),
                    const SizedBox(width: 18),
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs + 30000), icon: Icon(Icons.forward_30_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    IconButton(
                      tooltip: 'Escolher fonte',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showSources,
                      icon: const Icon(Icons.video_library_rounded, color: Colors.white70),
                    ),
                    IconButton(
                      tooltip: 'Legendas e tamanho',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showSubtitles,
                      icon: Icon(Icons.subtitles_rounded,
                          color: _selectedSubtitle == null ? Colors.white70 : _accent),
                    ),
                    IconButton(
                      tooltip: 'Opções do leitor',
                      iconSize: widget.wideLayout ? 28 : 23,
                      visualDensity: VisualDensity.compact,
                      onPressed: _showPlayerOptions,
                      icon: const Icon(Icons.tune_rounded, color: Colors.white70),
                    ),
                    const Spacer(),
                    Flexible(child: Text(_streams[_sourceIndex].name,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white60, fontSize: 10))),
                  ]),
                ]),
              ),
            ])),
            ]),
          ),
          ),
        ),
      ),
    );
  }
}


class _KMBufferingOverlay extends StatelessWidget {
  const _KMBufferingOverlay();

  @override
  Widget build(BuildContext context) => const Positioned.fill(
    child: ColoredBox(
      color: Color(0xE6000000),
      child: Center(
        child: SizedBox(
          width: 44,
          height: 44,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: Colors.white,
            backgroundColor: Colors.white12,
          ),
        ),
      ),
    ),
  );
}

class KmTrailerScreen extends StatefulWidget {
  const KmTrailerScreen({
    super.key,
    required this.videoKey,
    this.fallbackVideoKeys = const [],
    this.fallbackImageUrl = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String videoKey;
  final List<String> fallbackVideoKeys;
  final String fallbackImageUrl;
  final bool wideLayout;
  final bool restorePortrait;
  @override
  State<KmTrailerScreen> createState() => _KmTrailerScreenState();
}

class _KmTrailerScreenState extends State<KmTrailerScreen> {
  VideoPlayerController? _controller;
  bool _loading = true;
  bool _forcedLandscape = false;
  String? _error;
  bool _nativeAndroid = false;
  bool _nativePlaying = false;
  bool _nativePollBusy = false;
  int _nativePositionMs = 0;
  int _nativeDurationMs = 0;
  Timer? _nativePollTimer;
  static const MethodChannel _nativeChannel = MethodChannel('km.newpipe/extractor');

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android &&
        !widget.wideLayout && widget.restorePortrait) {
      _forcedLandscape = true;
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    unawaited(_loadTrailer());
  }

  Future<bool> _tryNativeTrailer(String videoId) async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      setState(() { _nativeAndroid = true; _loading = true; _error = null; });
      await WidgetsBinding.instance.endOfFrame;
      final extracted = await _nativeChannel.invokeMapMethod<String, dynamic>(
        'extractYouTubeStreams',
        {'videoId': videoId, 'maxHeight': 1080},
      ).timeout(const Duration(seconds: 12));
      final videoUrl = (extracted?['videoUrl'] ?? '').toString().trim();
      final audioUrl = (extracted?['audioUrl'] ?? '').toString().trim();
      final videoUri = Uri.tryParse(videoUrl);
      if (videoUri == null || (videoUri.scheme != 'https' && videoUri.scheme != 'http')) {
        throw Exception('NewPipe não devolveu vídeo reproduzível.');
      }
      await _nativeChannel.invokeMethod('playNative', <String, dynamic>{
        'videoUrl': videoUrl,
        'audioUrl': audioUrl,
        'videoMimeType': (extracted?['videoMimeType'] ?? '').toString(),
        'audioMimeType': (extracted?['audioMimeType'] ?? '').toString(),
        'useYoutubeHeaders': true,
        'playWhenReady': true,
      }).timeout(const Duration(seconds: 5));
      final watch = Stopwatch()..start();
      while (watch.elapsed < const Duration(seconds: 12)) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final state = await _nativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (state?['renderedFirstFrame'] == true) {
          if (!mounted) return false;
          setState(() {
            _loading = false;
            _nativePlaying = state?['playing'] == true;
            _nativePositionMs = (state?['positionMs'] as num?)?.toInt() ?? 0;
            _nativeDurationMs = (state?['durationMs'] as num?)?.toInt() ?? 0;
          });
          _nativePollTimer?.cancel();
          _nativePollTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
            unawaited(_pollNativeTrailer());
          });
          return true;
        }
        final error = (state?['error'] ?? '').toString();
        if (error.isNotEmpty) throw Exception(error);
      }
      throw TimeoutException('O trailer não apresentou o primeiro frame.');
    } catch (_) {
      try { await _nativeChannel.invokeMethod('stopNative'); } catch (_) {}
      _nativePollTimer?.cancel();
      if (mounted) setState(() {
        _nativeAndroid = false;
        _nativePlaying = false;
        _nativePositionMs = 0;
        _nativeDurationMs = 0;
      });
      return false;
    }
  }

  Future<void> _pollNativeTrailer() async {
    if (!_nativeAndroid || _nativePollBusy) return;
    _nativePollBusy = true;
    try {
      final state = await _nativeChannel.invokeMapMethod<String, dynamic>('nativeState');
      if (!mounted || state == null) return;
      setState(() {
        _nativePlaying = state['playing'] == true;
        _nativePositionMs = (state['positionMs'] as num?)?.toInt() ?? _nativePositionMs;
        _nativeDurationMs = (state['durationMs'] as num?)?.toInt() ?? _nativeDurationMs;
      });
    } catch (_) {
      // A missed status poll must not interrupt trailer playback.
    } finally {
      _nativePollBusy = false;
    }
  }

  Future<void> _toggleNativeTrailer() async {
    try {
      await _nativeChannel.invokeMethod(_nativePlaying ? 'pauseNative' : 'resumeNative');
      await _pollNativeTrailer();
    } catch (_) {}
  }

  void _seekNativeTrailer(int positionMs) {
    if (_nativeDurationMs <= 0) return;
    final target = positionMs.clamp(0, _nativeDurationMs).toInt();
    setState(() => _nativePositionMs = target);
    _nativeChannel.invokeMethod('seekNative', {'positionMs': target}).catchError((_) {});
  }

  Future<void> _loadTrailer() async {
    VideoPlayerController? controller;

    Future<VideoPlayerController?> tryInitialize(Uri url) async {
      final candidate = VideoPlayerController.networkUrl(
        url,
        httpHeaders: const {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36',
          'Referer': 'https://www.youtube.com/',
          'Origin': 'https://www.youtube.com',
        },
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: false),
      );
      try {
        await candidate.initialize().timeout(const Duration(seconds: 12));
        final size = candidate.value.size;
        if (!candidate.value.isInitialized || size.width <= 0 || size.height <= 0) {
          await candidate.dispose();
          return null;
        }
        return candidate;
      } catch (_) {
        await candidate.dispose();
        return null;
      }
    }

    final candidateKeys = <String>{
      widget.videoKey,
      ...widget.fallbackVideoKeys,
    }.where((key) => key.trim().isNotEmpty).toList();

    try {
      for (final candidateKey in candidateKeys) {
        if (!mounted) return;
        controller = null;

        // Use NewPipe's separate video/audio streams first, as the Nuvio-style
        // path can retain 1080p instead of being limited to YouTube muxed formats.
        if (await _tryNativeTrailer(candidateKey)) return;

        // Fallback to HLS/muxed extraction if the native adaptive path fails.
        // Prefer KM's bundled NewPipe extractor on Android. If the returned
        // source fails its first-frame check, continue with another trailer.
        if (defaultTargetPlatform == TargetPlatform.android) {
          try {
            final extracted = await const MethodChannel('km.newpipe/extractor')
                .invokeMapMethod<String, dynamic>(
                  'extractYouTubeStream',
                  <String, dynamic>{
                    'videoId': candidateKey,
                    'maxHeight': 1080,
                    'preferHls': true,
                  },
                )
                .timeout(const Duration(seconds: 12));
            final rawUrl = (extracted?['url'] ?? '').toString().trim();
            final parsed = Uri.tryParse(rawUrl);
            if (parsed != null &&
                (parsed.scheme == 'https' || parsed.scheme == 'http')) {
              controller = await tryInitialize(parsed);
            }
          } catch (_) {
            // Continue to the secondary extractor.
          }
        }

        if (controller == null) {
          final yt = YoutubeExplode();
          try {
            final manifest = await yt.videos.streamsClient
                .getManifest(candidateKey)
                .timeout(const Duration(seconds: 12));
            final preferred = manifest.muxed
                .where((stream) => stream.videoResolution.height >= 720)
                .toList()
              ..sort((a, b) => b.videoResolution.height.compareTo(a.videoResolution.height));
            final available = manifest.muxed.toList()
              ..sort((a, b) => b.videoResolution.height.compareTo(a.videoResolution.height));
            // Use 1080p/720p whenever available; only fall below 720p when
            // YouTube exposes no stream at the requested quality or higher.
            final selected = preferred.isNotEmpty ? preferred.first
                : available.isNotEmpty ? available.first : null;
            if (selected != null) {
              controller = await tryInitialize(selected.url);
            }
          } catch (_) {
            controller = null;
          } finally {
            yt.close();
          }
        }

        final candidate = controller;
        if (candidate == null) continue;
        try {
          final before = candidate.value.position;
          await candidate.play();
          await Future<void>.delayed(const Duration(seconds: 3));
          final value = candidate.value;
          final size = value.size;
          final validImage = value.isInitialized &&
              size.width > 0 && size.height > 0;
          final advancing = value.position > before;
          if (validImage && advancing && value.errorDescription == null) {
            break;
          }
        } catch (_) {
          // A controller that cannot render or advance is not accepted.
        }
        await candidate.dispose();
        controller = null;
      }

      final readyController = controller;
      if (readyController == null) {
        throw Exception('Nenhuma fonte de vídeo conseguiu abrir o trailer.');
      }
      if (!mounted) {
        await readyController.dispose();
        return;
      }
      setState(() {
        _controller = readyController;
        _loading = false;
      });
      await readyController.play();
    } catch (_) {
      await controller?.dispose();
      if (mounted) {
        setState(() {
          _controller = null;
          _error = 'Não foi possível reproduzir este trailer. Tenta novamente mais tarde.';
          _loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _nativePollTimer?.cancel();
    if (_nativeAndroid) _nativeChannel.invokeMethod('stopNative').catchError((_) {});
    _controller?.dispose();
    if (_forcedLandscape && widget.restorePortrait) {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        Positioned.fill(
          child: Center(
            child: _nativeAndroid
                ? Stack(fit: StackFit.expand, children: [
                    const SizedBox.expand(child: AndroidView(viewType: 'km.exoplayer/player')),
                    if (_loading) const Center(child: CircularProgressIndicator(color: _accent)),
                  ])
                : _loading
                    ? const CircularProgressIndicator(color: _accent)
                    : _error != null
                    ? Stack(
                        fit: StackFit.expand,
                        children: [
                          if (widget.fallbackImageUrl.isNotEmpty)
                            CachedNetworkImage(
                              imageUrl: widget.fallbackImageUrl,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => const SizedBox.shrink(),
                            ),
                          const ColoredBox(color: Color(0xAA000000)),
                          Center(
                            child: Padding(
                              padding: const EdgeInsets.all(28),
                              child: Text(_error!, textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.white70)),
                            ),
                          ),
                        ],
                      )
                    : controller != null && controller.value.isInitialized
                        ? AspectRatio(
                            aspectRatio: controller.value.aspectRatio,
                            child: VideoPlayer(controller),
                          )
                        : const SizedBox.shrink(),
          ),
        ),
        if (_nativeAndroid && !_loading)
          Positioned(
            left: 16, right: 16, bottom: 18,
            child: Row(children: [
              IconButton(
                autofocus: widget.wideLayout,
                tooltip: _nativePlaying ? 'Pausar' : 'Reproduzir',
                onPressed: _toggleNativeTrailer,
                icon: Icon(_nativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 30),
              ),
              Text(_trailerTime(Duration(milliseconds: _nativePositionMs)), style: const TextStyle(color: Colors.white70, fontSize: 12)),
              const SizedBox(width: 8),
              Expanded(child: Slider(
                value: _nativePositionMs.clamp(0, _nativeDurationMs > 0 ? _nativeDurationMs : 1).toDouble(),
                min: 0,
                max: (_nativeDurationMs > 0 ? _nativeDurationMs : 1).toDouble(),
                onChanged: _nativeDurationMs <= 0 ? null : (value) => setState(() => _nativePositionMs = value.round()),
                onChangeEnd: _nativeDurationMs <= 0 ? null : (value) => _seekNativeTrailer(value.round()),
                activeColor: _accent,
                inactiveColor: Colors.white24,
              )),
              const SizedBox(width: 8),
              Text(_trailerTime(Duration(milliseconds: _nativeDurationMs)), style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ]),
          ),
        if (_nativeAndroid && _error != null)
          Center(child: Text(_error!, style: const TextStyle(color: Colors.white70))),
        if (controller != null && controller.value.isInitialized)
          Positioned(
            left: 16, right: 16, bottom: 18,
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: controller,
              builder: (context, value, _) => Row(children: [
                IconButton(
                  autofocus: widget.wideLayout,
                  tooltip: value.isPlaying ? 'Pausar' : 'Reproduzir',
                  onPressed: () async {
                    if (value.isPlaying) {
                      await controller.pause();
                    } else {
                      await controller.play();
                    }
                  },
                  icon: Icon(value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: Colors.white, size: 30),
                ),
                Expanded(child: VideoProgressIndicator(controller,
                  allowScrubbing: true, colors: const VideoProgressColors(
                    playedColor: _accent, bufferedColor: Colors.white38,
                    backgroundColor: Colors.white12,
                  ))),
                const SizedBox(width: 10),
                Text(_trailerTime(value.position),
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
              ]),
            ),
          ),
        Positioned(
          top: MediaQuery.paddingOf(context).top + 8,
          left: 8,
          child: IconButton(
            tooltip: 'Voltar',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
          ),
        ),
      ]),
    );
  }

  String _trailerTime(Duration value) {
    final minutes = value.inMinutes;
    final seconds = value.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
