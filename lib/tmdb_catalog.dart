import 'stremio_addons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'km_media_stream.dart' show KmMediaStream, KmMediaSubtitle, KmMediaRules;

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
  String get poster => posterPath == null ? '' : 'https://image.tmdb.org/t/p/w500' + posterPath!;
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
  static Future<void> _queue = Future.value();

  static Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/km_cache');
      if (!await directory.exists()) await directory.create(recursive: true);
      return File('${directory.path}/tmdb_v1.json');
    } catch (_) { return null; }
  }

  static Future<Map<String, dynamic>> _readStore() async {
    await _queue;
    if (_store != null) return _store!;
    _store = <String, dynamic>{};
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) _store = Map<String, dynamic>.from(decoded);
      }
    } catch (_) { _store = <String, dynamic>{}; }
    return _store!;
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
      final ordered = store.entries.toList()
        ..sort((a, b) => ((a.value is Map ? a.value['savedAt'] : 0) as num)
            .compareTo((b.value is Map ? b.value['savedAt'] : 0) as num));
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
        // Disk-cache failures must never interrupt playback or navigation.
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

  Future<Map<String, dynamic>> get(
    String path, [Map<String, String> extra = const {}], {
    bool useCache = true, bool allowStale = true,
  }) async {
    if (!configured) throw Exception('Falta configurar a chave TMDb na compilação.');
    final params = <String, String>{'language': 'pt-PT', ...extra};
    final cacheParams = params.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final cacheKey = 'request:$path?${cacheParams.map((e) => '${e.key}=${e.value}').join('&')}';
    final ttl = path.startsWith('/search/') ? const Duration(minutes: 30)
        : path.contains('/season/') ? const Duration(hours: 12)
        : RegExp(r'^/(movie|tv)/[0-9]+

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
    if (category == 'Em destaque') {
      path = '/trending/' + type + '/week';
    } else if (category == 'A passar agora') {
      path = kind == KmMediaKind.movie ? '/movie/now_playing' : '/tv/on_the_air';
    } else if (category == 'A estrear') {
      path = kind == KmMediaKind.movie ? '/movie/upcoming' : '/tv/on_the_air';
    } else if (category == 'Mais vistos' || category == 'Populares') {
      path = '/' + type + '/popular';
    } else if (category == 'Melhores avaliados') {
      path = '/' + type + '/top_rated';
    } else if (category == 'Streaming' || provider != null) {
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
      final data = await get(path, params, useCache: false, allowStale: false);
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
      data = await get('/discover/' + type, params);
    } else {
      data = await get('/search/' + type,
          {'query': cleanQuery, 'region': 'PT', 'include_adult': 'false'});
    }
    return (data['results'] as List? ?? const []).whereType<Map>()
      .map((j) => KmMediaItem.fromJson(j, kind))
      .where((m) => m.id > 0 && m.title.isNotEmpty).toList();
  }

  Future<Map<String, dynamic>> details(KmMediaItem item) async {
    final type = item.kind == KmMediaKind.movie ? 'movie' : 'tv';
    var data = await get('/' + type + '/' + item.id.toString(), {'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
    if ((data['overview'] ?? '').toString().trim().isEmpty) {
      try {
        final ptbr = await get('/' + type + '/' + item.id.toString(), {'language': 'pt-BR', 'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
        if ((ptbr['overview'] ?? '').toString().trim().isNotEmpty) data = {...data, ...ptbr};
      } catch (_) {}
    }
    return data;
  }

  Future<List<Map<String, dynamic>>> episodes(int id, int season) async {
    final data = await get('/tv/' + id.toString() + '/season/' + season.toString());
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
  static const _categories = ['Em destaque', 'Populares', 'A passar agora', 'Streaming', 'Netflix', 'Max', 'Prime Video', 'Disney+', 'Apple TV+', 'SkyShowtime', 'Filmin', 'Melhores avaliados', 'A estrear'];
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
    final width = MediaQuery.sizeOf(context).width;
    final columns = tv ? 6 : (width >= 1000 ? 5 : width >= 600 ? 4 : 3);
    final horizontalPadding = tv ? 34.0 : 18.0;
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: Padding(
          padding: EdgeInsets.fromLTRB(tv ? 42 : 20, tv ? 26 : 20, tv ? 42 : 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_label, style: TextStyle(color: Colors.white, fontSize: tv ? 36 : 29, fontWeight: FontWeight.w900, letterSpacing: -0.7)),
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
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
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
          SliverToBoxAdapter(child: _Hero(
            items: (_sections['Em destaque'] ?? const <KmMediaItem>[]).take(8).toList(),
            tv: tv,
            onTap: _details,
          )),
          for (final category in _categories.where((value) => value != 'Em destaque'))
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
      final values = await Future.wait([
        widget.api.catalogue(widget.kind, 'Em destaque'),
        widget.api.catalogue(widget.kind, 'Populares'),
      ]);
      final seen = <int>{};
      final items = <KmMediaItem>[];
      for (final item in values.expand((list) => list)) {
        if (seen.add(item.id)) items.add(item);
      }
      if (mounted) setState(() { _items = items.take(12).toList(); _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _items.isEmpty) return const SizedBox.shrink();
    final tv = widget.wideLayout;
    final width = MediaQuery.sizeOf(context).width;
    final columns = tv ? 6 : (width >= 1000 ? 5 : width >= 600 ? 4 : 3);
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
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: _items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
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
      final videos = ((d['videos'] as Map?)?['results'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e))
        .where((e) => (e['site'] ?? '').toString().toLowerCase() == 'youtube' && (e['key'] ?? '').toString().isNotEmpty).toList();
      videos.sort((a, b) => ((a['type'] == 'Trailer') ? 0 : 1).compareTo((b['type'] == 'Trailer') ? 0 : 1));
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
      if (widget.item.kind == KmMediaKind.series && _season != null) {
        await _selectSeason(_season!);
      }
    } catch (_) { if (mounted) setState(() => _loading = false); }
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
      var stremioStreams = <KmMediaStream>[];
      final addonUrls = await KmStremioAddonSettings.load();
      if (addonUrls.isNotEmpty) {
        final client = KmStremioAddonClient();
        try {
          stremioStreams = await client.findStreams(
            manifestUrls: addonUrls,
            mediaType: widget.item.kind == KmMediaKind.movie ? 'movie' : 'series',
            imdbId: stremioId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          );
        } finally { client.dispose(); }
      }
      final opensubtitlesClient = KmStremioAddonClient();
      List<KmMediaSubtitle> portugueseSubtitles = [];
      if (imdbId != null && imdbId.startsWith('tt')) {
        try {
          portugueseSubtitles = await opensubtitlesClient.findPortugueseSubtitles(
            imdbId: imdbId,
            mediaType: widget.item.kind == KmMediaKind.movie ? 'movie' : 'series',
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
          );
        } finally {
          opensubtitlesClient.dispose();
        }
      } else {
        opensubtitlesClient.dispose();
      }
      if (!mounted) return;
      final combined = <String, KmMediaStream>{};
      for (final stream in stremioStreams) {
        if (!stream.isDirectHttp && !stream.isTorrent) continue;
        final mergedSubtitles = <String, KmMediaSubtitle>{
          for (final subtitle in [...stream.subtitles, ...portugueseSubtitles])
            subtitle.url: subtitle,
        }.values.toList();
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
          subtitles: mergedSubtitles,
          requestHeaders: stream.requestHeaders,
        ));
      }
      final playableStreams = combined.values.toList()
        ..sort(KmMediaRules.compareStreamsForPlayback);
      if (playableStreams.isEmpty) {
        throw Exception('Os addons Stremio não devolveram uma fonte reproduzível para este título. Confirma a ligação e tenta novamente.');
      }
      final playbackTitle = episodeTitle == null
          ? widget.item.title
          : '${widget.item.title} · T${seasonNumber}E${episodeNumber} · $episodeTitle';
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmMediaPlayerScreen(
          title: playbackTitle,
          streams: playableStreams,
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
          (video['type'] ?? '').toString().toLowerCase() == 'trailer' &&
          (video['key'] ?? '').toString().trim().isNotEmpty).toList();
      String? videoKey = officialTrailers.isNotEmpty
          ? officialTrailers.first['key']?.toString()
          : null;
      if (videoKey == null || videoKey.isEmpty) {
        final yt = YoutubeExplode();
        try {
          final query = '${widget.item.title} ${widget.item.year} official trailer';
          final results = await yt.search.search(query);
          final preferred = results.where((video) {
            final title = video.title.toLowerCase();
            return title.contains(widget.item.title.toLowerCase()) &&
                (title.contains('trailer') || title.contains('teaser') ||
                 title.contains('official'));
          }).toList();
          final matching = preferred.isNotEmpty ? preferred : results.where(
              (video) => video.title.toLowerCase().contains(
                  widget.item.title.toLowerCase())).toList();
          if (matching.isNotEmpty) videoKey = matching.first.id.value;
        } finally {
          yt.close();
        }
      }
      if (!mounted) return;
      if (videoKey == null || videoKey.isEmpty) {
        throw Exception('Não foi encontrado um trailer no YouTube.');
      }
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmTrailerScreen(
          videoKey: videoKey!,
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
      if (tv)
        SliverPersistentHeader(
          pinned: true,
          delegate: _KmDetailNavigationDelegate(
            tv: true,
            currentTab: widget.item.kind == KmMediaKind.movie ? 5 : 6,
            onNavigate: widget.onNavigate,
            onSettings: widget.onSettings,
          ),
        ),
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
            style: TextStyle(color: Colors.white, fontSize: tv ? 44 : 25,
              fontWeight: FontWeight.w900, letterSpacing: tv ? -0.8 : 0)),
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
              itemContext, alignment: 0.5,
              duration: const Duration(milliseconds: 190),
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

class KmMediaPoster extends StatelessWidget {
  const KmMediaPoster({required this.item, required this.tv, required this.onTap, required this.isFavorite, required this.onToggleFavorite, this.landscape = false, this.expand = false});
  final KmMediaItem item; final bool tv; final VoidCallback onTap; final bool isFavorite; final VoidCallback onToggleFavorite; final bool landscape; final bool expand;
  @override Widget build(BuildContext context) => SizedBox(width: expand ? double.infinity : (landscape ? (tv ? 280 : 205) : (tv ? 165 : 128)), height: landscape ? (tv ? 150 : 112) : null, child: Builder(builder: (itemContext) => Focus(canRequestFocus: true, onFocusChange: (focused) {
    if (focused && tv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
          itemContext, alignment: 0.5,
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        ));
      });
    }
  }, onKeyEvent: (_, event) {
    if (event is KeyDownEvent && (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA || event.logicalKey == LogicalKeyboardKey.space)) {
      onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    final imageUrl = landscape && item.backdrop.isNotEmpty ? item.backdrop : item.poster;
    return GestureDetector(onTap: onTap, child: AnimatedContainer(duration: const Duration(milliseconds: 130), transform: Matrix4.identity()..scale(focused ? 1.045 : 1.0), transformAlignment: Alignment.center,
      decoration: BoxDecoration(
        color: focused ? _accent.withOpacity(.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: focused ? _accent : Colors.white10,
          width: focused ? 3 : 1),
        boxShadow: focused ? [
          BoxShadow(color: _accent.withOpacity(.52), blurRadius: 20, spreadRadius: 1),
        ] : const []),
      child: ClipRRect(borderRadius: BorderRadius.circular(11), child: Stack(fit: StackFit.expand, children: [
        if (imageUrl.isNotEmpty) CachedNetworkImage(imageUrl: imageUrl, fit: BoxFit.cover, errorWidget: (_, __, ___) => _fallback()) else _fallback(),
        Align(alignment: Alignment.bottomCenter, child: Container(height: landscape ? 58 : 70, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87])))),
        Positioned(left: 7, right: 7, bottom: 8, child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800))),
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
                              style: TextStyle(color: Colors.white,
                                fontSize: tv ? 46 : 24, fontWeight: FontWeight.w900)),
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
      width: tv ? 380 : 280,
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
                      fontSize: tv ? 14 : 12,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    (e['overview'] ?? '').toString().isEmpty
                        ? 'Selecionar para reproduzir'
                        : (e['overview'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10, height: 1.3),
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



class KmMediaPlayerScreen extends StatefulWidget {
  const KmMediaPlayerScreen({
    super.key,
    required this.title,
    required this.streams,
    this.preferredAudioLanguage = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String title;
  final List<KmMediaStream> streams;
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
  int _sourceIndex = 0;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _playing = false;
  bool _buffering = true;
  bool _starting = true;
  bool _controlsVisible = true;
  bool _switching = false;
  bool _sourcePromptOpen = false;
  bool _sourcePromptShown = false;
  String? _error;
  KmMediaSubtitle? _selectedSubtitle;
  double _subtitleSize = 0.052;
  double _playbackSpeed = 1.0;
  double _playerVolume = 1.0;
  String _videoResizeMode = 'fit';
  final FocusNode _playPauseFocusNode = FocusNode(debugLabel: 'KM movie player play pause');

  @override
  void initState() {
    super.initState();
    _selectedSubtitle = _preferredSubtitleFor(widget.streams.first);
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
      if (mounted) await _startAt(0);
    });
    _pollTimer = Timer.periodic(const Duration(milliseconds: 650), (_) => _refreshState());
    _scheduleHide();
  }

  bool _forcedLandscape = false;

  KmMediaSubtitle? _preferredSubtitleFor(KmMediaStream stream) {
    final subtitles = KmMediaRules.prioritizePortuguese(stream.subtitles);
    for (final subtitle in subtitles) {
      if (subtitle.isEuropeanPortuguese) return subtitle;
    }
    for (final subtitle in subtitles) {
      if (subtitle.isPortuguese && !subtitle.isBrazilianPortuguese) return subtitle;
    }
    for (final subtitle in subtitles) {
      if (subtitle.isBrazilianPortuguese) return subtitle;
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
      if (_sourceIndex + 1 < widget.streams.length) {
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
    if (index < 0 || index >= widget.streams.length || _switching) return;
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
      _error = null;
    });
    String lastError = 'A fonte não respondeu a tempo.';
    for (var candidate = index; candidate < widget.streams.length; candidate++) {
      final stream = widget.streams[candidate];
      if (!stream.isDirectHttp && !stream.isTorrent) continue;
      try {
        if (!mounted) { _switching = false; return; }
        setState(() {
          _sourceIndex = candidate;
          if (requestedSourceChanged || candidate != index) {
            _selectedSubtitle = _preferredSubtitleFor(stream);
          }
        });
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
        final maxAttempts = stream.isTorrent ? 120 : 30;
        for (var attempt = 0; attempt < maxAttempts; attempt++) {
          await Future.delayed(const Duration(milliseconds: 500));
          final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          if (state?['ready'] == true) {
            if (!mounted) return;
            setState(() {
              _starting = false;
              _buffering = state?['buffering'] == true;
              _playing = state?['playing'] == true;
              _positionMs = (state?['positionMs'] as num?)?.toInt() ?? startPositionMs;
              _durationMs = (state?['durationMs'] as num?)?.toInt() ?? 0;
              _error = null;
            });
            _switching = false;
            _watchBuffering(_buffering);
            _scheduleHide();
            return;
          }
        }
        throw TimeoutException('Tempo de ligação excedido.');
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
        _error = 'Não foi possível iniciar nenhuma fonte compatível. $lastError';
      });
    }
    _switching = false;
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
        if (_sourceIndex + 1 < widget.streams.length) {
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
        _buffering = state['buffering'] == true;
        _positionMs = (state['positionMs'] as num?)?.toInt() ?? _positionMs;
        _durationMs = (state['durationMs'] as num?)?.toInt() ?? _durationMs;
      });
      _watchBuffering(_buffering);
    } catch (_) {}
  }

  Future<void> _togglePlayback() async {
    try {
      if (_playing) {
        await _channel.invokeMethod('pauseNative');
      } else {
        await _channel.invokeMethod('resumeNative');
      }
      _revealControls();
      await _refreshState();
      if (_playing) _scheduleHide();
    } catch (_) {}
  }

  Future<void> _seekTo(int position) async {
    final upperBound = _durationMs > 0 ? _durationMs : 86400000;
    final safe = position.clamp(0, upperBound).toInt();
    try {
      await _channel.invokeMethod('seekNative', {'positionMs': safe});
      setState(() => _positionMs = safe);
    } catch (_) {}
  }

  Future<void> _showSources() async {
    if (!mounted || _sourcePromptOpen) return;
    _sourcePromptOpen = true;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, 10),
            child: Text('Escolher fonte', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          for (var i = 0; i < widget.streams.length; i++)
            ListTile(
              autofocus: i == 0,
              leading: Icon(i == _sourceIndex ? Icons.radio_button_checked : Icons.radio_button_off, color: i == _sourceIndex ? _accent : Colors.white54),
              title: Text(widget.streams[i].name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
              subtitle: Text(
                '${widget.streams[i].quality} · ${widget.streams[i].addon}'
                '${widget.streams[i].seedCount == null ? '' : ' · ${widget.streams[i].seedCount} seeds'}'
                '${widget.streams[i].originalAudio ? ' · Áudio original' : ''}',
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
              onTap: () => Navigator.pop(context, i),
            ),
        ],
      )),
    );
    _sourcePromptOpen = false;
    if (!mounted) return;
    if (selected != null && selected != _sourceIndex) {
      await _startAt(selected, startPositionMs: _positionMs, playWhenReady: _playing);
    }
  }

  Future<void> _showSubtitles() async {
    var sheetSubtitleSize = _subtitleSize;
    final availableSubtitles = widget.streams[_sourceIndex].subtitles;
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
    setState(() => _selectedSubtitle = next);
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
    if (mounted) setState(() => _playbackSpeed = selected);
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
    if (mounted) setState(() => _videoResizeMode = selected);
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
            onTap: () { Navigator.pop(context); _showSources(); },
          ),
          ListTile(leading: const Icon(Icons.audiotrack, color: Colors.white70), title: const Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Idioma e faixa original', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showAudioTracks(); }),
          ListTile(leading: const Icon(Icons.subtitles, color: Colors.white70), title: const Text('Legendas e tamanho', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Ativar, escolher idioma e ajustar letra', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showSubtitles(); }),
          ListTile(leading: const Icon(Icons.speed, color: Colors.white70), title: Text('Velocidade · ${_playbackSpeed}x', style: const TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showPlaybackSpeed(); }),
          ListTile(leading: const Icon(Icons.volume_up, color: Colors.white70), title: const Text('Volume', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVolume(); }),
          ListTile(leading: const Icon(Icons.aspect_ratio, color: Colors.white70), title: const Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVideoFit(); }),
          const Divider(color: Colors.white12, height: 12),
          ListTile(leading: const Icon(Icons.refresh, color: Colors.white70), title: const Text('Reiniciar fonte atual', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _startAt(_sourceIndex, startPositionMs: 0, playWhenReady: true); }),
          ListTile(leading: const Icon(Icons.skip_next, color: Colors.white70), title: const Text('Tentar próxima fonte', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); if (_sourceIndex + 1 < widget.streams.length) { _startAt(_sourceIndex + 1, startPositionMs: _positionMs, playWhenReady: _playing); } else { _showSources(); } }),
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
    // Keep controls available to a TV remote: hiding the focused control can
    // strand D-pad focus on a widget that no longer exists.
    if (!_playing || widget.wideLayout) return;
    _hideTimer = Timer(const Duration(seconds: 6), () {
      if (mounted && _playing) setState(() => _controlsVisible = false);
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
            if (!_playing) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPause) {
            if (_playing) _togglePlayback();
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
          if (!_controlsVisible && key == LogicalKeyboardKey.arrowLeft) {
            _seekTo(_positionMs - 10000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (!_controlsVisible && key == LogicalKeyboardKey.arrowRight) {
            _seekTo(_positionMs + 30000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (!_controlsVisible && (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown)) {
            _revealControls();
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
            child: Stack(fit: StackFit.expand, children: [
          if (isAndroid)
            const AndroidView(viewType: 'km.exoplayer/player')
          else
            const Center(child: Text('O leitor KM está disponível em Android.', style: TextStyle(color: Colors.white70))),
          if (_starting || _buffering)
            const Center(child: CircularProgressIndicator(color: _accent)),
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
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Escolher fonte', onPressed: _showSources,
                  icon: const Icon(Icons.video_library_rounded, color: Colors.white70)),
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Legendas e tamanho', onPressed: _showSubtitles,
                  icon: Icon(Icons.subtitles_rounded, color: _selectedSubtitle == null ? Colors.white70 : _accent)),
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Opções do leitor', onPressed: _showPlayerOptions,
                  icon: const Icon(Icons.tune_rounded, color: Colors.white70)),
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
                    Text('${_sourceIndex + 1}/${widget.streams.length} · ${widget.streams[_sourceIndex].quality}',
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
                      icon: Icon(_playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded, color: Colors.white),
                    ),
                    const SizedBox(width: 18),
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs + 30000), icon: Icon(Icons.forward_30_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                  ]),
                  const SizedBox(height: 6),
                  Text(widget.streams[_sourceIndex].name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10)),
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

class KmTrailerScreen extends StatefulWidget {
  const KmTrailerScreen({
    super.key,
    required this.videoKey,
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String videoKey;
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
        await candidate.initialize().timeout(const Duration(seconds: 30));
        return candidate;
      } catch (_) {
        await candidate.dispose();
        return null;
      }
    }

    try {
      // Prefer KM's bundled NewPipe extractor on Android. If the returned
      // stream itself cannot be opened, continue to the YoutubeExplode fallback.
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          final extracted = await const MethodChannel('km.newpipe/extractor')
              .invokeMapMethod<String, dynamic>(
                'extractYouTubeStream',
                <String, dynamic>{
                  'videoId': widget.videoKey,
                  'maxHeight': 1080,
                  'preferHls': true,
                },
              )
              .timeout(const Duration(seconds: 35));
          final rawUrl = (extracted?['url'] ?? '').toString().trim();
          final parsed = Uri.tryParse(rawUrl);
          if (parsed != null &&
              (parsed.scheme == 'https' || parsed.scheme == 'http')) {
            controller = await tryInitialize(parsed);
          }
        } catch (_) {
          // Fall through to the secondary extractor below.
        }
      }

      if (controller == null) {
        final yt = YoutubeExplode();
        try {
          final manifest = await yt.videos.streamsClient
              .getManifest(widget.videoKey)
              .timeout(const Duration(seconds: 25));
          controller = await tryInitialize(
            manifest.muxed.withHighestBitrate().url,
          );
        } finally {
          yt.close();
        }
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
            child: _loading
                ? const CircularProgressIndicator(color: _accent)
                : _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(_error!, textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70)),
                      )
                    : controller != null && controller.value.isInitialized
                        ? AspectRatio(
                            aspectRatio: controller.value.aspectRatio,
                            child: VideoPlayer(controller),
                          )
                        : const SizedBox.shrink(),
          ),
        ),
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
).hasMatch(path) ? const Duration(days: 7)
        : const Duration(hours: 8);
    final cached = useCache ? await _KmTmdbDiskCache.read(cacheKey, ttl: ttl) : null;
    if (cached != null && cached.isFresh && cached.value is Map) {
      return Map<String, dynamic>.from(cached.value as Map);
    }
    if (_apiKey.isNotEmpty) params['api_key'] = _apiKey;
    final headers = <String, String>{'Accept': 'application/json'};
    if (_readToken.isNotEmpty) headers['Authorization'] = 'Bearer ' + _readToken;
    try {
      final response = await _client.get(Uri.parse(_base + path).replace(queryParameters: params), headers: headers).timeout(const Duration(seconds: 18));
      if (response.statusCode != 200) throw Exception('TMDb HTTP ' + response.statusCode.toString());
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) throw Exception('Resposta inválida do TMDb.');
      final result = Map<String, dynamic>.from(decoded);
      if (useCache) await _KmTmdbDiskCache.write(cacheKey, result);
      return result;
    } catch (_) {
      if (allowStale && cached != null && cached.value is Map) {
        return Map<String, dynamic>.from(cached.value as Map);
      }
      rethrow;
    }
  }

  Future<KmTmdbCacheEntry?> cachedCatalogue(KmMediaKind kind, String category) =>
      _KmTmdbDiskCache.read('catalogue:${kind.name}:$category',
          ttl: const Duration(hours: 8));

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
    if (category == 'Em destaque') {
      path = '/trending/' + type + '/week';
    } else if (category == 'A passar agora') {
      path = kind == KmMediaKind.movie ? '/movie/now_playing' : '/tv/on_the_air';
    } else if (category == 'A estrear') {
      path = kind == KmMediaKind.movie ? '/movie/upcoming' : '/tv/on_the_air';
    } else if (category == 'Mais vistos' || category == 'Populares') {
      path = '/' + type + '/popular';
    } else if (category == 'Melhores avaliados') {
      path = '/' + type + '/top_rated';
    } else if (category == 'Streaming' || provider != null) {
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
    final data = await get(path, params);
    return (data['results'] as List? ?? const []).whereType<Map>()
      .map((j) => KmMediaItem.fromJson(j, kind))
      .where((m) => m.id > 0 && m.title.isNotEmpty).toList();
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
      data = await get('/discover/' + type, params);
    } else {
      data = await get('/search/' + type,
          {'query': cleanQuery, 'region': 'PT', 'include_adult': 'false'});
    }
    return (data['results'] as List? ?? const []).whereType<Map>()
      .map((j) => KmMediaItem.fromJson(j, kind))
      .where((m) => m.id > 0 && m.title.isNotEmpty).toList();
  }

  Future<Map<String, dynamic>> details(KmMediaItem item) async {
    final type = item.kind == KmMediaKind.movie ? 'movie' : 'tv';
    var data = await get('/' + type + '/' + item.id.toString(), {'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
    if ((data['overview'] ?? '').toString().trim().isEmpty) {
      try {
        final ptbr = await get('/' + type + '/' + item.id.toString(), {'language': 'pt-BR', 'append_to_response': 'videos,credits,external_ids,recommendations,similar'});
        if ((ptbr['overview'] ?? '').toString().trim().isNotEmpty) data = {...data, ...ptbr};
      } catch (_) {}
    }
    return data;
  }

  Future<List<Map<String, dynamic>>> episodes(int id, int season) async {
    final data = await get('/tv/' + id.toString() + '/season/' + season.toString());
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
  static const _categories = ['Em destaque', 'Populares', 'A passar agora', 'Streaming', 'Netflix', 'Max', 'Prime Video', 'Disney+', 'Apple TV+', 'SkyShowtime', 'Filmin', 'Melhores avaliados', 'A estrear'];
  String get _label => widget.kind == KmMediaKind.movie ? 'Filmes' : 'Séries';

  @override
  void initState() { super.initState(); _api = KmTmdbService(); _load(); }
  @override
  void dispose() { _searchTimer?.cancel(); _search.dispose(); _api.dispose(); super.dispose(); }

  Future<void> _load() async {
    if (!_api.configured) { setState(() { _loading = false; _error = 'O catálogo TMDb precisa da chave de API configurada na compilação. Não é necessária qualquer configuração dentro da KM.'; }); return; }
    setState(() { _loading = true; _error = null; });
    String? firstError;
    final values = await Future.wait(_categories.map((c) async {
      try { return MapEntry(c, await _api.catalogue(widget.kind, c)); }
      catch (error) { firstError ??= error.toString(); return MapEntry(c, <KmMediaItem>[]); }
    }));
    if (!mounted) return;
    setState(() { for (final v in values) { _sections[v.key] = v.value; } _loading = false; if (_sections.values.every((v) => v.isEmpty)) _error = 'Não foi possível carregar o catálogo TMDb. ' + (firstError ?? 'Verifica a ligação e a chave configurada no GitHub Actions.'); });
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
    final width = MediaQuery.sizeOf(context).width;
    final columns = tv ? 6 : (width >= 1000 ? 5 : width >= 600 ? 4 : 3);
    final horizontalPadding = tv ? 34.0 : 18.0;
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(child: Padding(
          padding: EdgeInsets.fromLTRB(tv ? 42 : 20, tv ? 26 : 20, tv ? 42 : 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_label, style: TextStyle(color: Colors.white, fontSize: tv ? 36 : 29, fontWeight: FontWeight.w900, letterSpacing: -0.7)),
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
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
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
          SliverToBoxAdapter(child: _Hero(
            items: (_sections['Em destaque'] ?? const <KmMediaItem>[]).take(8).toList(),
            tv: tv,
            onTap: _details,
          )),
          for (final category in _categories.where((value) => value != 'Em destaque'))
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
      final values = await Future.wait([
        widget.api.catalogue(widget.kind, 'Em destaque'),
        widget.api.catalogue(widget.kind, 'Populares'),
      ]);
      final seen = <int>{};
      final items = <KmMediaItem>[];
      for (final item in values.expand((list) => list)) {
        if (seen.add(item.id)) items.add(item);
      }
      if (mounted) setState(() { _items = items.take(12).toList(); _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loading && _items.isEmpty) return const SizedBox.shrink();
    final tv = widget.wideLayout;
    final width = MediaQuery.sizeOf(context).width;
    final columns = tv ? 6 : (width >= 1000 ? 5 : width >= 600 ? 4 : 3);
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
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            itemCount: _items.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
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
      final videos = ((d['videos'] as Map?)?['results'] as List? ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e))
        .where((e) => (e['site'] ?? '').toString().toLowerCase() == 'youtube' && (e['key'] ?? '').toString().isNotEmpty).toList();
      videos.sort((a, b) => ((a['type'] == 'Trailer') ? 0 : 1).compareTo((b['type'] == 'Trailer') ? 0 : 1));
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
      if (widget.item.kind == KmMediaKind.series && _season != null) {
        await _selectSeason(_season!);
      }
    } catch (_) { if (mounted) setState(() => _loading = false); }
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
      var stremioStreams = <KmMediaStream>[];
      final addonUrls = await KmStremioAddonSettings.load();
      if (addonUrls.isNotEmpty) {
        final client = KmStremioAddonClient();
        try {
          stremioStreams = await client.findStreams(
            manifestUrls: addonUrls,
            mediaType: widget.item.kind == KmMediaKind.movie ? 'movie' : 'series',
            imdbId: stremioId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            preferredAudioLanguage: (_data?['original_language'] ?? '').toString(),
          );
        } finally { client.dispose(); }
      }
      final opensubtitlesClient = KmStremioAddonClient();
      List<KmMediaSubtitle> portugueseSubtitles = [];
      if (imdbId != null && imdbId.startsWith('tt')) {
        try {
          portugueseSubtitles = await opensubtitlesClient.findPortugueseSubtitles(
            imdbId: imdbId,
            mediaType: widget.item.kind == KmMediaKind.movie ? 'movie' : 'series',
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
          );
        } finally {
          opensubtitlesClient.dispose();
        }
      } else {
        opensubtitlesClient.dispose();
      }
      if (!mounted) return;
      final combined = <String, KmMediaStream>{};
      for (final stream in stremioStreams) {
        if (!stream.isDirectHttp && !stream.isTorrent) continue;
        final mergedSubtitles = <String, KmMediaSubtitle>{
          for (final subtitle in [...stream.subtitles, ...portugueseSubtitles])
            subtitle.url: subtitle,
        }.values.toList();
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
          subtitles: mergedSubtitles,
          requestHeaders: stream.requestHeaders,
        ));
      }
      final playableStreams = combined.values.toList()
        ..sort(KmMediaRules.compareStreamsForPlayback);
      if (playableStreams.isEmpty) {
        throw Exception('Os addons Stremio não devolveram uma fonte reproduzível para este título. Confirma a ligação e tenta novamente.');
      }
      final playbackTitle = episodeTitle == null
          ? widget.item.title
          : '${widget.item.title} · T${seasonNumber}E${episodeNumber} · $episodeTitle';
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmMediaPlayerScreen(
          title: playbackTitle,
          streams: playableStreams,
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
          (video['type'] ?? '').toString().toLowerCase() == 'trailer' &&
          (video['key'] ?? '').toString().trim().isNotEmpty).toList();
      String? videoKey = officialTrailers.isNotEmpty
          ? officialTrailers.first['key']?.toString()
          : null;
      if (videoKey == null || videoKey.isEmpty) {
        final yt = YoutubeExplode();
        try {
          final query = '${widget.item.title} ${widget.item.year} official trailer';
          final results = await yt.search.search(query);
          final preferred = results.where((video) {
            final title = video.title.toLowerCase();
            return title.contains(widget.item.title.toLowerCase()) &&
                (title.contains('trailer') || title.contains('teaser') ||
                 title.contains('official'));
          }).toList();
          final matching = preferred.isNotEmpty ? preferred : results.where(
              (video) => video.title.toLowerCase().contains(
                  widget.item.title.toLowerCase())).toList();
          if (matching.isNotEmpty) videoKey = matching.first.id.value;
        } finally {
          yt.close();
        }
      }
      if (!mounted) return;
      if (videoKey == null || videoKey.isEmpty) {
        throw Exception('Não foi encontrado um trailer no YouTube.');
      }
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => KmTrailerScreen(
          videoKey: videoKey!,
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
      if (tv)
        SliverPersistentHeader(
          pinned: true,
          delegate: _KmDetailNavigationDelegate(
            tv: true,
            currentTab: widget.item.kind == KmMediaKind.movie ? 5 : 6,
            onNavigate: widget.onNavigate,
            onSettings: widget.onSettings,
          ),
        ),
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
            style: TextStyle(color: Colors.white, fontSize: tv ? 44 : 25,
              fontWeight: FontWeight.w900, letterSpacing: tv ? -0.8 : 0)),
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
              itemContext, alignment: 0.5,
              duration: const Duration(milliseconds: 190),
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

class KmMediaPoster extends StatelessWidget {
  const KmMediaPoster({required this.item, required this.tv, required this.onTap, required this.isFavorite, required this.onToggleFavorite, this.landscape = false, this.expand = false});
  final KmMediaItem item; final bool tv; final VoidCallback onTap; final bool isFavorite; final VoidCallback onToggleFavorite; final bool landscape; final bool expand;
  @override Widget build(BuildContext context) => SizedBox(width: expand ? double.infinity : (landscape ? (tv ? 280 : 205) : (tv ? 165 : 128)), height: landscape ? (tv ? 150 : 112) : null, child: Builder(builder: (itemContext) => Focus(canRequestFocus: true, onFocusChange: (focused) {
    if (focused && tv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (itemContext.mounted) unawaited(Scrollable.ensureVisible(
          itemContext, alignment: 0.5,
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        ));
      });
    }
  }, onKeyEvent: (_, event) {
    if (event is KeyDownEvent && (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA || event.logicalKey == LogicalKeyboardKey.space)) {
      onTap();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }, child: Builder(builder: (context) {
    final focused = Focus.of(context).hasFocus;
    final imageUrl = landscape && item.backdrop.isNotEmpty ? item.backdrop : item.poster;
    return GestureDetector(onTap: onTap, child: AnimatedContainer(duration: const Duration(milliseconds: 130), transform: Matrix4.identity()..scale(focused ? 1.045 : 1.0), transformAlignment: Alignment.center,
      decoration: BoxDecoration(
        color: focused ? _accent.withOpacity(.10) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: focused ? _accent : Colors.white10,
          width: focused ? 3 : 1),
        boxShadow: focused ? [
          BoxShadow(color: _accent.withOpacity(.52), blurRadius: 20, spreadRadius: 1),
        ] : const []),
      child: ClipRRect(borderRadius: BorderRadius.circular(11), child: Stack(fit: StackFit.expand, children: [
        if (imageUrl.isNotEmpty) CachedNetworkImage(imageUrl: imageUrl, fit: BoxFit.cover, errorWidget: (_, __, ___) => _fallback()) else _fallback(),
        Align(alignment: Alignment.bottomCenter, child: Container(height: landscape ? 58 : 70, decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87])))),
        Positioned(left: 7, right: 7, bottom: 8, child: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800))),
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
                              style: TextStyle(color: Colors.white,
                                fontSize: tv ? 46 : 24, fontWeight: FontWeight.w900)),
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
      width: tv ? 380 : 280,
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
                      fontSize: tv ? 14 : 12,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    (e['overview'] ?? '').toString().isEmpty
                        ? 'Selecionar para reproduzir'
                        : (e['overview'] ?? '').toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10, height: 1.3),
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



class KmMediaPlayerScreen extends StatefulWidget {
  const KmMediaPlayerScreen({
    super.key,
    required this.title,
    required this.streams,
    this.preferredAudioLanguage = '',
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String title;
  final List<KmMediaStream> streams;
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
  int _sourceIndex = 0;
  int _positionMs = 0;
  int _durationMs = 0;
  bool _playing = false;
  bool _buffering = true;
  bool _starting = true;
  bool _controlsVisible = true;
  bool _switching = false;
  bool _sourcePromptOpen = false;
  bool _sourcePromptShown = false;
  String? _error;
  KmMediaSubtitle? _selectedSubtitle;
  double _subtitleSize = 0.052;
  double _playbackSpeed = 1.0;
  double _playerVolume = 1.0;
  String _videoResizeMode = 'fit';
  final FocusNode _playPauseFocusNode = FocusNode(debugLabel: 'KM movie player play pause');

  @override
  void initState() {
    super.initState();
    _selectedSubtitle = _preferredSubtitleFor(widget.streams.first);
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
      if (mounted) await _startAt(0);
    });
    _pollTimer = Timer.periodic(const Duration(milliseconds: 650), (_) => _refreshState());
    _scheduleHide();
  }

  bool _forcedLandscape = false;

  KmMediaSubtitle? _preferredSubtitleFor(KmMediaStream stream) {
    final subtitles = KmMediaRules.prioritizePortuguese(stream.subtitles);
    for (final subtitle in subtitles) {
      if (subtitle.isEuropeanPortuguese) return subtitle;
    }
    for (final subtitle in subtitles) {
      if (subtitle.isPortuguese && !subtitle.isBrazilianPortuguese) return subtitle;
    }
    for (final subtitle in subtitles) {
      if (subtitle.isBrazilianPortuguese) return subtitle;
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
      if (_sourceIndex + 1 < widget.streams.length) {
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
    if (index < 0 || index >= widget.streams.length || _switching) return;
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
      _error = null;
    });
    String lastError = 'A fonte não respondeu a tempo.';
    for (var candidate = index; candidate < widget.streams.length; candidate++) {
      final stream = widget.streams[candidate];
      if (!stream.isDirectHttp && !stream.isTorrent) continue;
      try {
        if (!mounted) { _switching = false; return; }
        setState(() {
          _sourceIndex = candidate;
          if (requestedSourceChanged || candidate != index) {
            _selectedSubtitle = _preferredSubtitleFor(stream);
          }
        });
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
        final maxAttempts = stream.isTorrent ? 120 : 30;
        for (var attempt = 0; attempt < maxAttempts; attempt++) {
          await Future.delayed(const Duration(milliseconds: 500));
          final state = await _channel.invokeMapMethod<String, dynamic>('nativeState');
          final error = (state?['error'] ?? '').toString();
          if (error.isNotEmpty) throw Exception(error);
          if (state?['ready'] == true) {
            if (!mounted) return;
            setState(() {
              _starting = false;
              _buffering = state?['buffering'] == true;
              _playing = state?['playing'] == true;
              _positionMs = (state?['positionMs'] as num?)?.toInt() ?? startPositionMs;
              _durationMs = (state?['durationMs'] as num?)?.toInt() ?? 0;
              _error = null;
            });
            _switching = false;
            _watchBuffering(_buffering);
            _scheduleHide();
            return;
          }
        }
        throw TimeoutException('Tempo de ligação excedido.');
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
        _error = 'Não foi possível iniciar nenhuma fonte compatível. $lastError';
      });
    }
    _switching = false;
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
        if (_sourceIndex + 1 < widget.streams.length) {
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
        _buffering = state['buffering'] == true;
        _positionMs = (state['positionMs'] as num?)?.toInt() ?? _positionMs;
        _durationMs = (state['durationMs'] as num?)?.toInt() ?? _durationMs;
      });
      _watchBuffering(_buffering);
    } catch (_) {}
  }

  Future<void> _togglePlayback() async {
    try {
      if (_playing) {
        await _channel.invokeMethod('pauseNative');
      } else {
        await _channel.invokeMethod('resumeNative');
      }
      _revealControls();
      await _refreshState();
      if (_playing) _scheduleHide();
    } catch (_) {}
  }

  Future<void> _seekTo(int position) async {
    final upperBound = _durationMs > 0 ? _durationMs : 86400000;
    final safe = position.clamp(0, upperBound).toInt();
    try {
      await _channel.invokeMethod('seekNative', {'positionMs': safe});
      setState(() => _positionMs = safe);
    } catch (_) {}
  }

  Future<void> _showSources() async {
    if (!mounted || _sourcePromptOpen) return;
    _sourcePromptOpen = true;
    final selected = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: const Color(0xFF151515),
      builder: (context) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 18, 18, 10),
            child: Text('Escolher fonte', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          for (var i = 0; i < widget.streams.length; i++)
            ListTile(
              autofocus: i == 0,
              leading: Icon(i == _sourceIndex ? Icons.radio_button_checked : Icons.radio_button_off, color: i == _sourceIndex ? _accent : Colors.white54),
              title: Text(widget.streams[i].name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
              subtitle: Text(
                '${widget.streams[i].quality} · ${widget.streams[i].addon}'
                '${widget.streams[i].seedCount == null ? '' : ' · ${widget.streams[i].seedCount} seeds'}'
                '${widget.streams[i].originalAudio ? ' · Áudio original' : ''}',
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
              onTap: () => Navigator.pop(context, i),
            ),
        ],
      )),
    );
    _sourcePromptOpen = false;
    if (!mounted) return;
    if (selected != null && selected != _sourceIndex) {
      await _startAt(selected, startPositionMs: _positionMs, playWhenReady: _playing);
    }
  }

  Future<void> _showSubtitles() async {
    var sheetSubtitleSize = _subtitleSize;
    final availableSubtitles = widget.streams[_sourceIndex].subtitles;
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
    setState(() => _selectedSubtitle = next);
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
    if (mounted) setState(() => _playbackSpeed = selected);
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
    if (mounted) setState(() => _videoResizeMode = selected);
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
            onTap: () { Navigator.pop(context); _showSources(); },
          ),
          ListTile(leading: const Icon(Icons.audiotrack, color: Colors.white70), title: const Text('Faixa de áudio', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Idioma e faixa original', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showAudioTracks(); }),
          ListTile(leading: const Icon(Icons.subtitles, color: Colors.white70), title: const Text('Legendas e tamanho', style: TextStyle(color: Colors.white, fontSize: 16)), subtitle: const Text('Ativar, escolher idioma e ajustar letra', style: TextStyle(color: Colors.white54)), onTap: () { Navigator.pop(context); _showSubtitles(); }),
          ListTile(leading: const Icon(Icons.speed, color: Colors.white70), title: Text('Velocidade · ${_playbackSpeed}x', style: const TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showPlaybackSpeed(); }),
          ListTile(leading: const Icon(Icons.volume_up, color: Colors.white70), title: const Text('Volume', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVolume(); }),
          ListTile(leading: const Icon(Icons.aspect_ratio, color: Colors.white70), title: const Text('Tamanho da imagem', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _showVideoFit(); }),
          const Divider(color: Colors.white12, height: 12),
          ListTile(leading: const Icon(Icons.refresh, color: Colors.white70), title: const Text('Reiniciar fonte atual', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); _startAt(_sourceIndex, startPositionMs: 0, playWhenReady: true); }),
          ListTile(leading: const Icon(Icons.skip_next, color: Colors.white70), title: const Text('Tentar próxima fonte', style: TextStyle(color: Colors.white, fontSize: 16)), onTap: () { Navigator.pop(context); if (_sourceIndex + 1 < widget.streams.length) { _startAt(_sourceIndex + 1, startPositionMs: _positionMs, playWhenReady: _playing); } else { _showSources(); } }),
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
    // Keep controls available to a TV remote: hiding the focused control can
    // strand D-pad focus on a widget that no longer exists.
    if (!_playing || widget.wideLayout) return;
    _hideTimer = Timer(const Duration(seconds: 6), () {
      if (mounted && _playing) setState(() => _controlsVisible = false);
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
            if (!_playing) _togglePlayback();
            _revealControls();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPause) {
            if (_playing) _togglePlayback();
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
          if (!_controlsVisible && key == LogicalKeyboardKey.arrowLeft) {
            _seekTo(_positionMs - 10000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (!_controlsVisible && key == LogicalKeyboardKey.arrowRight) {
            _seekTo(_positionMs + 30000);
            _revealControls();
            return KeyEventResult.handled;
          }
          if (!_controlsVisible && (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown)) {
            _revealControls();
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
            child: Stack(fit: StackFit.expand, children: [
          if (isAndroid)
            const AndroidView(viewType: 'km.exoplayer/player')
          else
            const Center(child: Text('O leitor KM está disponível em Android.', style: TextStyle(color: Colors.white70))),
          if (_starting || _buffering)
            const Center(child: CircularProgressIndicator(color: _accent)),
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
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Escolher fonte', onPressed: _showSources,
                  icon: const Icon(Icons.video_library_rounded, color: Colors.white70)),
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Legendas e tamanho', onPressed: _showSubtitles,
                  icon: Icon(Icons.subtitles_rounded, color: _selectedSubtitle == null ? Colors.white70 : _accent)),
                IconButton(iconSize: widget.wideLayout ? 30 : 24, tooltip: 'Opções do leitor', onPressed: _showPlayerOptions,
                  icon: const Icon(Icons.tune_rounded, color: Colors.white70)),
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
                    Text('${_sourceIndex + 1}/${widget.streams.length} · ${widget.streams[_sourceIndex].quality}',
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
                      icon: Icon(_playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded, color: Colors.white),
                    ),
                    const SizedBox(width: 18),
                    IconButton(iconSize: widget.wideLayout ? 42 : 30, onPressed: () => _seekTo(_positionMs + 30000), icon: Icon(Icons.forward_30_rounded, color: Colors.white, size: widget.wideLayout ? 38 : 30)),
                  ]),
                  const SizedBox(height: 6),
                  Text(widget.streams[_sourceIndex].name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white60, fontSize: 10)),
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

class KmTrailerScreen extends StatefulWidget {
  const KmTrailerScreen({
    super.key,
    required this.videoKey,
    this.wideLayout = false,
    this.restorePortrait = true,
  });
  final String videoKey;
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
        await candidate.initialize().timeout(const Duration(seconds: 30));
        return candidate;
      } catch (_) {
        await candidate.dispose();
        return null;
      }
    }

    try {
      // Prefer KM's bundled NewPipe extractor on Android. If the returned
      // stream itself cannot be opened, continue to the YoutubeExplode fallback.
      if (defaultTargetPlatform == TargetPlatform.android) {
        try {
          final extracted = await const MethodChannel('km.newpipe/extractor')
              .invokeMapMethod<String, dynamic>(
                'extractYouTubeStream',
                <String, dynamic>{
                  'videoId': widget.videoKey,
                  'maxHeight': 1080,
                  'preferHls': true,
                },
              )
              .timeout(const Duration(seconds: 35));
          final rawUrl = (extracted?['url'] ?? '').toString().trim();
          final parsed = Uri.tryParse(rawUrl);
          if (parsed != null &&
              (parsed.scheme == 'https' || parsed.scheme == 'http')) {
            controller = await tryInitialize(parsed);
          }
        } catch (_) {
          // Fall through to the secondary extractor below.
        }
      }

      if (controller == null) {
        final yt = YoutubeExplode();
        try {
          final manifest = await yt.videos.streamsClient
              .getManifest(widget.videoKey)
              .timeout(const Duration(seconds: 25));
          controller = await tryInitialize(
            manifest.muxed.withHighestBitrate().url,
          );
        } finally {
          yt.close();
        }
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
            child: _loading
                ? const CircularProgressIndicator(color: _accent)
                : _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(28),
                        child: Text(_error!, textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70)),
                      )
                    : controller != null && controller.value.isInitialized
                        ? AspectRatio(
                            aspectRatio: controller.value.aspectRatio,
                            child: VideoPlayer(controller),
                          )
                        : const SizedBox.shrink(),
          ),
        ),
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
