import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'km_media_stream.dart';

/// Persists user-configured Stremio manifest URLs on this device.
class KmStremioAddonEntry {
  const KmStremioAddonEntry({required this.url, required this.enabled});
  final String url;
  final bool enabled;
}

class KmStremioAddonSettings {
  static const String hdhubManifest = 'https://hdhub.thevolecitor.qzz.io/eyJ0b3Jib3giOiJ1bnNldCIsInF1YWxpdGllcyI6IjIxNjBwLDEwODBwLDcyMHAiLCJzb3J0IjoiZGVzYyJ9/manifest.json';
  static const String torrentioManifest = 'https://torrentio.strem.fun/manifest.json';

  static Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/km_cache/stremio_addons.json');
  }

  static bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  static Future<List<KmStremioAddonEntry>> loadEntries() async {
    // HDHUB is the first built-in source; Torrentio remains second.
    final urls = <String>[hdhubManifest, torrentioManifest];
    final disabled = <String>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        List<dynamic> rawUrls;
        List<dynamic> rawDisabled = const [];
        if (decoded is List) {
          rawUrls = decoded;
        } else if (decoded is Map) {
          rawUrls = decoded['addons'] is List ? decoded['addons'] as List : const [];
          rawDisabled = decoded['disabled'] is List ? decoded['disabled'] as List : const [];
        } else {
          rawUrls = const [];
        }
        urls.addAll(rawUrls.map((entry) => entry.toString().trim()));
        disabled.addAll(rawDisabled.map((value) => value.toString()));
      }
    } catch (_) {
      // A damaged preferences file falls back to the default enabled state.
    }
    final seen = <String>{};
    return urls.where((url) => _isHttpUrl(url) && seen.add(url)).map((url) =>
      KmStremioAddonEntry(
        url: url,
        enabled: !disabled.contains(url),
      ),
    ).toList();
  }

  static Future<List<String>> load() async =>
      (await loadEntries()).where((entry) => entry.enabled).map((entry) => entry.url).toList();

  static Future<void> _write(List<KmStremioAddonEntry> entries) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final payload = jsonEncode({
      'addons': entries.map((entry) => entry.url).toList(),
      'disabled': entries.where((entry) => !entry.enabled).map((entry) => entry.url).toList(),
    });
    // Commit the new addon list atomically so an interrupted update cannot
    // leave a truncated settings file and silently lose installed addons.
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(payload, flush: true);
    await temporary.rename(file.path);
  }

  static Future<void> save(Iterable<String> urls) async {
    final previous = {for (final entry in await loadEntries()) entry.url: entry.enabled};
    final seen = <String>{hdhubManifest, torrentioManifest};
    final entries = <KmStremioAddonEntry>[
      KmStremioAddonEntry(url: hdhubManifest, enabled: previous[hdhubManifest] ?? true),
      KmStremioAddonEntry(url: torrentioManifest, enabled: previous[torrentioManifest] ?? true),
      ...urls.map((value) => value.trim())
          .where((url) => url != hdhubManifest && url != torrentioManifest && _isHttpUrl(url) && seen.add(url))
          .map((url) => KmStremioAddonEntry(url: url, enabled: previous[url] ?? true)),
    ];
    await _write(entries);
  }

  static Future<void> setEnabled(String url, bool enabled) async {
    final entries = await loadEntries();
    await _write(entries.map((entry) => entry.url == url
        ? KmStremioAddonEntry(url: entry.url, enabled: enabled)
        : entry).toList());
  }
}

class KmStremioAddonManifest {
  const KmStremioAddonManifest({
    required this.name,
    required this.description,
    required this.version,
    required this.types,
    required this.supportsStreams,
  });
  final String name;
  final String description;
  final String version;
  final List<String> types;
  final bool supportsStreams;
}

class _KmStremioCandidate {
  const _KmStremioCandidate({
    required this.stream,
    required this.responseTimeMs,
    required this.sourceOrder,
  });

  final KmMediaStream stream;
  final int responseTimeMs;
  final int sourceOrder;
}

class _KmStremioCachedBatch {
  const _KmStremioCachedBatch({required this.candidates, required this.isFresh});
  final List<_KmStremioCandidate> candidates;
  final bool isFresh;
}

class _KmStremioStreamCache {
  static const int _maxEntries = 80;
  static Map<String, dynamic>? _store;
  static Future<Map<String, dynamic>>? _loading;
  static Future<void> _queue = Future.value();

  static String keyFor(String input) {
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(input)) {
      hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
    }
    return 'stream:$hash';
  }

  static Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final directory = Directory('${root.path}/km_cache');
      if (!await directory.exists()) await directory.create(recursive: true);
      return File('${directory.path}/stremio_streams_v1.json');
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
    } catch (_) { loaded = <String, dynamic>{}; }
    _store = loaded;
    return loaded;
  }

  static List<_KmStremioCandidate> _decode(dynamic raw, int sourceOrder) {
    if (raw is! List) return <_KmStremioCandidate>[];
    final result = <_KmStremioCandidate>[];
    for (final entry in raw.whereType<Map>()) {
      final data = entry['stream'];
      if (data is! Map) continue;
      final subtitles = (data['subtitles'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => KmMediaSubtitle(
            id: (item['id'] ?? '').toString(),
            url: (item['url'] ?? '').toString(),
            language: (item['language'] ?? '').toString(),
            lang: item['lang']?.toString(),
            format: item['format']?.toString(),
          )).toList();
      final headers = <String, String>{};
      final rawHeaders = data['requestHeaders'];
      if (rawHeaders is Map) {
        for (final header in rawHeaders.entries) {
          headers[header.key.toString()] = header.value.toString();
        }
      }
      final stream = KmMediaStream(
        name: (data['name'] ?? '').toString(),
        title: (data['title'] ?? '').toString(),
        url: data['url']?.toString(),
        quality: (data['quality'] ?? 'Auto').toString(),
        qualityHeight: (data['qualityHeight'] as num?)?.toInt(),
        addon: (data['addon'] ?? '').toString(),
        subtitles: subtitles,
        requestHeaders: headers,
        torrentUri: data['torrentUri']?.toString(),
        infoHash: data['infoHash']?.toString(),
        fileIndex: (data['fileIndex'] as num?)?.toInt(),
        seedCount: (data['seedCount'] as num?)?.toInt(),
        originalAudio: data['originalAudio'] == true,
      );
      result.add(_KmStremioCandidate(
        stream: stream,
        responseTimeMs: (entry['responseTimeMs'] as num?)?.toInt() ?? 0,
        sourceOrder: sourceOrder,
      ));
    }
    return result;
  }

  static List<Map<String, dynamic>> _encode(
      List<_KmStremioCandidate> candidates) =>
      candidates.map((candidate) {
        final stream = candidate.stream;
        return <String, dynamic>{
          'responseTimeMs': candidate.responseTimeMs,
          'stream': <String, dynamic>{
            'name': stream.name,
            'title': stream.title,
            'url': stream.url,
            'quality': stream.quality,
            'qualityHeight': stream.qualityHeight,
            'addon': stream.addon,
            'torrentUri': stream.torrentUri,
            'infoHash': stream.infoHash,
            'fileIndex': stream.fileIndex,
            'seedCount': stream.seedCount,
            'originalAudio': stream.originalAudio,
            'requestHeaders': stream.requestHeaders,
            'subtitles': stream.subtitles.map((subtitle) => <String, dynamic>{
              'id': subtitle.id,
              'url': subtitle.url,
              'language': subtitle.language,
              'lang': subtitle.lang,
              'format': subtitle.format,
            }).toList(),
          },
        };
      }).toList();

  static Future<_KmStremioCachedBatch?> read(
    String key, {
    required Duration ttl,
    required Duration maxAge,
    required int sourceOrder,
  }) async {
    try {
      final raw = (await _readStore())[key];
      if (raw is! Map || raw['value'] is! List) return null;
      final savedAt = DateTime.fromMillisecondsSinceEpoch(
          (raw['savedAt'] as num?)?.toInt() ?? 0);
      final age = DateTime.now().difference(savedAt);
      if (age.isNegative || age > maxAge) return null;
      final candidates = _decode(raw['value'], sourceOrder);
      if (candidates.isEmpty) return null;
      return _KmStremioCachedBatch(
        candidates: candidates,
        isFresh: age <= ttl,
      );
    } catch (_) { return null; }
  }

  static Future<void> write(
      String key, List<_KmStremioCandidate> candidates) async {
    if (candidates.isEmpty) return;
    try {
      final store = await _readStore();
      store[key] = {
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'value': _encode(candidates),
      };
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
          // A cache write must never block or break stream selection.
        }
      });
      await _queue;
    } catch (_) {}
  }
}

/// Reads the public Stremio Addon protocol. Direct HTTP(S) sources are
/// forwarded to ExoPlayer; magnet, infoHash and .torrent sources are handed to
/// KM's bundled BitTorrent bridge, which streams the selected video file into
/// the same native player. A debrid service is optional, not required.
class KmStremioAddonClient {
  KmStremioAddonClient({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  static const _manifestTimeout = Duration(seconds: 10);
  static const _streamTimeout = Duration(seconds: 14);
  static const _maxStreamsPerAddon = 40;

  Future<KmStremioAddonManifest> inspectManifest(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (!_isHttpUri(uri) || uri!.userInfo.isNotEmpty) {
      throw Exception('Introduz um URL HTTP ou HTTPS válido, sem credenciais.');
    }
    final response = await _client.get(uri, headers: const {'Accept': 'application/json'})
        .timeout(_manifestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw Exception('O servidor do addon respondeu HTTP ${response.statusCode}.');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) throw Exception('O manifesto não contém JSON válido.');
    final manifest = Map<String, dynamic>.from(decoded);
    final name = (manifest['name'] ?? manifest['id'] ?? uri.host).toString().trim();
    final types = (manifest['types'] as List? ?? const []).map((v) => v.toString()).toList();
    final resources = manifest['resources'];
    final supportsStreams = _supportsStreamResource(resources) &&
        (types.contains('movie') || types.contains('series'));
    if (name.isEmpty) throw Exception('O manifesto não identifica o addon.');
    return KmStremioAddonManifest(
      name: name,
      description: (manifest['description'] ?? '').toString(),
      version: (manifest['version'] ?? '').toString(),
      types: types,
      supportsStreams: supportsStreams,
    );
  }


  static const String openSubtitlesManifest =
      'https://opensubtitles-v3.strem.io/manifest.json';

  Uri? _resourceEndpoint(Uri manifestUri, String resource, String mediaType, String contentId) {
    var base = manifestUri;
    if (base.path.endsWith('/manifest.json')) {
      base = base.replace(
        path: base.path.substring(0, base.path.length - 'manifest.json'.length),
        query: null,
        fragment: null,
      );
    } else {
      base = base.replace(
        path: base.path.endsWith('/') ? base.path : '${base.path}/',
        query: null,
        fragment: null,
      );
    }
    var endpoint = base.resolve('${resource}/${mediaType}/${contentId}.json');
    if (manifestUri.hasQuery) {
      endpoint = endpoint.replace(queryParameters: manifestUri.queryParameters);
    }
    return _isHttpUri(endpoint) ? endpoint : null;
  }

  /// Queries subtitle resources exposed by every enabled Stremio addon.
  /// Broken or stream-only addons are skipped independently.
  Future<List<KmMediaSubtitle>> findSubtitles({
    required Iterable<String> manifestUrls,
    required String imdbId,
    required String mediaType,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if ((mediaType != 'movie' && mediaType != 'series') ||
        !RegExp(r'^(tt[0-9]+|tmdb:[0-9]+)
    required String imdbId,
    required String mediaType,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if (!imdbId.startsWith('tt') ||
        int.tryParse(imdbId.substring(2)) == null ||
        (mediaType != 'movie' && mediaType != 'series')) return [];
    if (mediaType == 'series' &&
        (seasonNumber == null || episodeNumber == null)) return [];
    final contentId = mediaType == 'movie'
        ? imdbId
        : imdbId + ':' + seasonNumber.toString() + ':' + episodeNumber.toString();
    final manifestUri = Uri.parse(openSubtitlesManifest);
    try {
      final manifestResponse = await _client.get(manifestUri,
          headers: const {'Accept': 'application/json'}).timeout(_manifestTimeout);
      if (manifestResponse.statusCode != HttpStatus.ok) return [];
      final manifest = jsonDecode(manifestResponse.body);
      if (manifest is! Map || !_supportsResource(manifest['resources'], 'subtitles')) return [];
      final types = manifest['types'];
      if (types is! List || !types.map((e) => e.toString()).contains(mediaType)) return [];
      final endpoint = _resourceEndpoint(manifestUri, 'subtitles', mediaType, contentId);
      if (endpoint == null) return [];
      final response = await _client.get(endpoint,
          headers: const {'Accept': 'application/json'}).timeout(_streamTimeout);
      if (response.statusCode != HttpStatus.ok) return [];
      final payload = jsonDecode(response.body);
      if (payload is! Map || payload['subtitles'] is! List) return [];
      final subtitles = <KmMediaSubtitle>[];
      for (final raw in (payload['subtitles'] as List).take(100)) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final url = (item['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        if (!_isHttpUri(uri)) continue;
        final lang = (item['lang'] ?? item['language'] ?? '').toString().toLowerCase();
        final langName = (item['langName'] ?? item['languageName'] ?? '').toString();
        final isPortuguese = lang == 'por' || lang == 'pt' ||
            lang == 'pt-pt' || lang == 'pob' ||
            langName.toLowerCase().contains('portugu');
        if (!isPortuguese) continue;
        final format = (item['mimeType'] ?? item['format'] ??
            uri!.path.split('.').last).toString();
        final isBrazilian = lang == 'pob' || lang == 'pt-br' ||
            (langName.toLowerCase().contains('brasil') ||
            langName.toLowerCase().contains('brazil'));
        subtitles.add(KmMediaSubtitle(
          id: (item['id'] ?? url).toString(),
          url: url,
          language: langName.isEmpty
              ? (isBrazilian ? 'Português (Brasil)' : 'Português')
              : langName,
          lang: isBrazilian ? 'pt-br' : (lang == 'pt-pt' || langName.toLowerCase().contains('portugal') ? 'pt-pt' : 'por'),
          format: format,
        ));
      }
      return KmMediaRules.prioritizePortuguese(subtitles);
    } catch (_) {
      return [];
    }
  }

  bool _supportsResource(dynamic resources, String name) {
    if (resources is! List) return false;
    return resources.any((resource) {
      if (resource is String) return resource == name;
      return resource is Map && resource['name'] == name;
    });
  }

  bool _isHttpUri(Uri? uri) =>
      uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;

  bool _supportsStreamResource(dynamic resources) {
    if (resources is! List) return false;
    return resources.any((resource) {
      if (resource is String) return resource == 'stream';
      if (resource is Map) return resource['name'] == 'stream';
      return false;
    });
  }

  Uri? _streamEndpoint(Uri manifestUri, String mediaType, String contentId) {
    var base = manifestUri;
    if (base.path.endsWith('/manifest.json')) {
      base = base.replace(
        path: base.path.substring(0, base.path.length - 'manifest.json'.length),
        query: null,
        fragment: null,
      );
    } else {
      base = base.replace(
        path: base.path.endsWith('/') ? base.path : '${base.path}/',
        query: null,
        fragment: null,
      );
    }

    var endpoint = base.resolve('stream/$mediaType/$contentId.json');
    // Addon configuration tokens are commonly supplied as manifest query
    // parameters and must also be sent to the stream endpoint.
    if (manifestUri.hasQuery) {
      endpoint = endpoint.replace(queryParameters: manifestUri.queryParameters);
    }
    return _isHttpUri(endpoint) ? endpoint : null;
  }

  Future<List<_KmStremioCandidate>> _queryAddon({
    required String rawUrl,
    required String mediaType,
    required String contentId,
    required int sourceOrder,
    String? preferredAudioLanguage,
  }) async {
    final cacheKey = _KmStremioStreamCache.keyFor(
      '$rawUrl|$mediaType|$contentId|${preferredAudioLanguage ?? ''}',
    );
    final cached = await _KmStremioStreamCache.read(
      cacheKey,
      ttl: const Duration(minutes: 10),
      maxAge: const Duration(hours: 24),
      sourceOrder: sourceOrder,
    );
    if (cached != null && cached.isFresh) return cached.candidates;

    final result = await _queryAddonNetwork(
      rawUrl: rawUrl,
      mediaType: mediaType,
      contentId: contentId,
      sourceOrder: sourceOrder,
      preferredAudioLanguage: preferredAudioLanguage,
    );
    if (result.isNotEmpty) {
      await _KmStremioStreamCache.write(cacheKey, result);
      return result;
    }
    // When an addon is temporarily offline, retain its last useful stream list
    // for up to a day instead of leaving the user with an empty source picker.
    final reusableTorrents = cached?.candidates
        .where((candidate) => candidate.stream.isTorrent).toList() ??
        <_KmStremioCandidate>[];
    return reusableTorrents.isNotEmpty ? reusableTorrents : result;
  }

  Future<List<_KmStremioCandidate>> _queryAddonNetwork({
    required String rawUrl,
    required String mediaType,
    required String contentId,
    required int sourceOrder,
    String? preferredAudioLanguage,
  }) async {
    try {
      final manifestUri = Uri.tryParse(rawUrl.trim());
      if (manifestUri == null || !_isHttpUri(manifestUri)) {
        return <_KmStremioCandidate>[];
      }

      final manifestResponse = await _client
          .get(manifestUri, headers: const {'Accept': 'application/json'})
          .timeout(_manifestTimeout);
      if (manifestResponse.statusCode != HttpStatus.ok) return <_KmStremioCandidate>[];

      final manifestJson = jsonDecode(manifestResponse.body);
      if (manifestJson is! Map) return <_KmStremioCandidate>[];
      final manifest = Map<String, dynamic>.from(manifestJson);
      final types = manifest['types'];
      if (!_supportsStreamResource(manifest['resources']) ||
          types is! List ||
          !types.map((value) => value.toString()).contains(mediaType)) {
        return <_KmStremioCandidate>[];
      }

      final addonName =
          (manifest['name'] ?? manifest['id'] ?? manifestUri.host).toString();
      final identity =
          '${manifest['id'] ?? ''} $addonName ${manifestUri.host}'
              .toLowerCase();

      final endpoint = _streamEndpoint(manifestUri, mediaType, contentId);
      if (endpoint == null) return <_KmStremioCandidate>[];

      final stopwatch = Stopwatch()..start();
      final response = await _client
          .get(endpoint, headers: const {'Accept': 'application/json'})
          .timeout(_streamTimeout);
      stopwatch.stop();
      if (response.statusCode != HttpStatus.ok) return <_KmStremioCandidate>[];

      final payload = jsonDecode(response.body);
      if (payload is! Map || payload['streams'] is! List) return <_KmStremioCandidate>[];

      final streams = <KmMediaStream>[];
      for (final raw in (payload['streams'] as List).take(_maxStreamsPerAddon)) {
        if (raw is! Map) continue;
        final stream = Map<String, dynamic>.from(raw);

        // A direct HTTP(S) URL is played by ExoPlayer. Magnet/infoHash
        // results are retained separately and routed through KMTorrentBridge.
        if (stream.containsKey('ytId') ||
            stream.containsKey('externalUrl')) {
          continue;
        }

        final url = (stream['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        final behavior = stream['behaviorHints'];
        final filename = behavior is Map
            ? (behavior['filename'] ?? '').toString()
            : '';
        final label = [
          stream['name'],
          stream['title'],
          stream['description'],
          filename,
          if (uri != null && uri.pathSegments.isNotEmpty) uri.pathSegments.last,
        ].where((value) => value != null && value.toString().trim().isNotEmpty)
            .join(' ');

        final isTorrentFile = RegExp(r'\.torrent(?:$|[?#])',
            caseSensitive: false).hasMatch(url);
        final isDirectHttp = uri != null && _isHttpUri(uri) && !isTorrentFile;
        final rawInfoHash = (stream['infoHash'] ?? '').toString().trim();
        final infoHash = RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(rawInfoHash)
            ? rawInfoHash
            : null;
        final rawFileIndex = stream['fileIdx'] ?? stream['fileIndex'];
        final fileIndex = rawFileIndex is num
            ? rawFileIndex.toInt()
            : int.tryParse(rawFileIndex?.toString() ?? '');
        String? torrentUri;
        if (url.toLowerCase().startsWith('magnet:') || isTorrentFile) {
          torrentUri = url;
        } else if (!isDirectHttp && infoHash != null) {
          final trackers = stream['sources'] is List
              ? (stream['sources'] as List)
                  .map((value) => value.toString())
                  .where((value) => value.startsWith('tracker:'))
                  .map((value) => value.substring('tracker:'.length))
                  .where((value) => value.isNotEmpty)
              : const <String>[];
          final trackerQuery = trackers
              .map((value) => '&tr=${Uri.encodeComponent(value)}')
              .join();
          final displayName = label.trim().isEmpty ? 'KM stream' : label.trim();
          torrentUri = 'magnet:?xt=urn:btih:$infoHash'
              '&dn=${Uri.encodeComponent(displayName)}$trackerQuery';
        }
        if (!isDirectHttp && torrentUri == null) continue;
        if (KmMediaRules.isCamRelease(label)) continue;

        final quality = KmMediaRules.qualityFrom(label);
        // KM intentionally excludes UHD/4K and 8K streams, even when an
        // addon manifest advertises 2160p. Keep 1440p and below available.
        if (quality == '4K' || quality == '8K') continue;
        final seedCount = KmMediaRules.seedCountFrom(
          stream['seeders'] ?? stream['seeds'] ?? stream['seedCount'],
          label,
        );
        final audioMetadata = [
          stream['audioLanguage'],
          stream['audioLanguages'],
          stream['audio_language'],
          stream['audio_languages'],
        ].where((value) => value != null).join(' ').toLowerCase();
        final preferred = (preferredAudioLanguage ?? '').trim().toLowerCase();
        const languageAliases = <String, List<String>>{
          'en': ['english', 'eng'], 'es': ['spanish', 'spa', 'esp'],
          'fr': ['french', 'fre', 'fra'], 'de': ['german', 'ger', 'deu'],
          'it': ['italian', 'ita'], 'pt': ['portuguese', 'por'],
          'ja': ['japanese', 'jpn'], 'ko': ['korean', 'kor'],
          'zh': ['chinese', 'chi', 'zho'], 'ru': ['russian', 'rus'],
          'hi': ['hindi', 'hin'], 'ar': ['arabic', 'ara'],
          'nl': ['dutch', 'dut', 'nld'], 'sv': ['swedish', 'swe'],
          'no': ['norwegian', 'nor'], 'da': ['danish', 'dan'],
          'pl': ['polish', 'pol'], 'tr': ['turkish', 'tur'],
          'th': ['thai', 'tha'], 'vi': ['vietnamese', 'vie'],
          'id': ['indonesian', 'ind'], 'cs': ['czech', 'ces'],
          'hu': ['hungarian', 'hun'], 'ro': ['romanian', 'ron'],
          'el': ['greek', 'ell'], 'he': ['hebrew', 'heb'],
          'uk': ['ukrainian', 'ukr'],
        };
        final languageText = '$label $audioMetadata'.toLowerCase();
        final aliases = languageAliases[preferred] ?? [preferred];
        final languageMatch = preferred.isNotEmpty && aliases.any((alias) {
          if (alias.length <= 3) {
            return RegExp(r'(^|[^a-z])' + RegExp.escape(alias) + r'([^a-z]|$)')
                .hasMatch(languageText);
          }
          return languageText.contains(alias);
        });
        final originalAudio = RegExp(r'\boriginal(?: audio| language)?\b')
                .hasMatch(languageText) ||
            languageMatch;
        final headers = <String, String>{};
        final proxyHeaders = behavior is Map ? behavior['proxyHeaders'] : null;
        final rawHeaders = proxyHeaders is Map && proxyHeaders['request'] is Map
            ? proxyHeaders['request']
            : (proxyHeaders is Map ? proxyHeaders : stream['headers']);
        if (rawHeaders is Map) {
          for (final entry in rawHeaders.entries) {
            final key = entry.key.toString().trim();
            final value = entry.value.toString().trim();
            if (key.isNotEmpty && value.isNotEmpty) {
              headers[key] = value;
            }
          }
        }

        streams.add(KmMediaStream(
          name: addonName,
          title: label.trim().isEmpty ? addonName : label.trim(),
          url: isDirectHttp ? url : null,
          torrentUri: torrentUri,
          infoHash: infoHash,
          fileIndex: fileIndex,
          seedCount: seedCount,
          originalAudio: originalAudio,
          quality: quality == 'Desconhecida' ? 'Auto' : quality,
          qualityHeight: KmMediaRules.heightFrom(quality, label),
          addon: addonName,
          requestHeaders: headers,
        ));
      }

      if (streams.isEmpty) return <_KmStremioCandidate>[];
      return streams.map((stream) => _KmStremioCandidate(
        stream: stream,
        responseTimeMs: stopwatch.elapsedMilliseconds,
        sourceOrder: sourceOrder,
      )).toList();
    } on TimeoutException {
      return <_KmStremioCandidate>[];
    } catch (_) {
      // A broken addon must never prevent other configured addons from
      // returning their results.
      return <_KmStremioCandidate>[];
    }
  }

  Future<List<KmMediaStream>> findStreams({
    required Iterable<String> manifestUrls,
    required String mediaType,
    required String imdbId,
    int? seasonNumber,
    int? episodeNumber,
    String? preferredAudioLanguage,
  }) async {
    if (mediaType != 'movie' && mediaType != 'series') {
      return <KmMediaStream>[];
    }
    final contentIdBase = imdbId.trim();
    final isImdbId = RegExp(r'^tt[0-9]+$').hasMatch(contentIdBase);
    final isTmdbId = RegExp(r'^tmdb:[0-9]+$').hasMatch(contentIdBase);
    if (!isImdbId && !isTmdbId) {
      return <KmMediaStream>[];
    }
    if (mediaType == 'series' &&
        (seasonNumber == null ||
            episodeNumber == null ||
            seasonNumber < 0 ||
            episodeNumber < 1)) {
      return <KmMediaStream>[];
    }

    final urls = manifestUrls
        .map((value) => value.trim())
        .where((value) => _isHttpUri(Uri.tryParse(value)))
        .toSet()
        .toList();
    if (urls.isEmpty) return <KmMediaStream>[];

    final contentId = mediaType == 'movie'
        ? contentIdBase
        : '$contentIdBase:$seasonNumber:$episodeNumber';

    // Query configured addons concurrently so a slow addon does not delay
    // results from faster addons. Each addon has independent timeouts.
    final batches = await Future.wait(
      urls.asMap().entries.map((entry) => _queryAddon(
            rawUrl: entry.value,
            mediaType: mediaType,
            contentId: contentId,
            sourceOrder: entry.key,
             preferredAudioLanguage: preferredAudioLanguage,
          )),
    );

    final unique = <String, _KmStremioCandidate>{};
    for (final batch in batches) {
      for (final candidate in batch) {
        final stream = candidate.stream;
        final key = stream.url != null
            ? 'http:${stream.url}'
            : 'torrent:${stream.infoHash ?? stream.torrentUri ?? ''}:${stream.fileIndex ?? -1}';
        if (key != 'torrent:') unique.putIfAbsent(key, () => candidate);
      }
    }

    final sorted = unique.values.toList()
      ..sort((a, b) {
        final playback = KmMediaRules.compareStreamsForPlayback(a.stream, b.stream);
        if (playback != 0) return playback;
        // Preserve configured addon priority after the playback-quality
        // rules: HDHUB first, then Torrentio, then user-installed addons.
        final source = a.sourceOrder.compareTo(b.sourceOrder);
        return source != 0 ? source : a.responseTimeMs.compareTo(b.responseTimeMs);
      });

    return sorted.map((candidate) => candidate.stream).toList();
  }

  void dispose() => _client.close();
}).hasMatch(imdbId)) return [];
    if (mediaType == 'series' && (seasonNumber == null || episodeNumber == null)) return [];
    final contentId = mediaType == 'movie'
        ? imdbId
        : '$imdbId:$seasonNumber:$episodeNumber';
    final urls = manifestUrls.map((value) => value.trim())
        .where((value) => _isHttpUri(Uri.tryParse(value))).toSet().toList();
    final batches = await Future.wait(urls.map((rawUrl) async {
      try {
        final manifestUri = Uri.parse(rawUrl);
        final manifestResponse = await _client.get(manifestUri,
            headers: const {'Accept': 'application/json'}).timeout(_manifestTimeout);
        if (manifestResponse.statusCode != HttpStatus.ok) return <KmMediaSubtitle>[];
        final manifest = jsonDecode(manifestResponse.body);
        if (manifest is! Map ||
            !_supportsResource(manifest['resources'], 'subtitles') ||
            (manifest['types'] is! List) ||
            !(manifest['types'] as List).map((value) => value.toString()).contains(mediaType)) {
          return <KmMediaSubtitle>[];
        }
        final endpoint = _resourceEndpoint(manifestUri, 'subtitles', mediaType, contentId);
        if (endpoint == null) return <KmMediaSubtitle>[];
        final response = await _client.get(endpoint,
            headers: const {'Accept': 'application/json'}).timeout(_streamTimeout);
        if (response.statusCode != HttpStatus.ok) return <KmMediaSubtitle>[];
        final payload = jsonDecode(response.body);
        if (payload is! Map || payload['subtitles'] is! List) return <KmMediaSubtitle>[];
        final subtitles = <KmMediaSubtitle>[];
        for (final raw in (payload['subtitles'] as List).take(100)) {
          if (raw is! Map) continue;
          final url = (raw['url'] ?? '').toString().trim();
          final uri = Uri.tryParse(url);
          if (!_isHttpUri(uri)) continue;
          final rawLang = (raw['lang'] ?? raw['language'] ?? '').toString().trim();
          final langName = (raw['langName'] ?? raw['languageName'] ?? '').toString().trim();
          final normalized = rawLang.toLowerCase();
          final language = langName.isNotEmpty ? langName : rawLang;
          final isBrazilian = normalized == 'pob' || normalized == 'pt-br' ||
              language.toLowerCase().contains('brasil') ||
              language.toLowerCase().contains('brazil');
          subtitles.add(KmMediaSubtitle(
            id: (raw['id'] ?? url).toString(),
            url: url,
            language: language.isEmpty ? 'Desconhecido' : language,
            lang: isBrazilian ? 'pt-br' :
                (normalized == 'pt-pt' || language.toLowerCase().contains('portugal')
                    ? 'pt-pt' : (normalized.isEmpty ? null : normalized)),
            format: (raw['mimeType'] ?? raw['format'] ?? uri!.path.split('.').last).toString(),
          ));
        }
        return subtitles;
      } catch (_) {
        return <KmMediaSubtitle>[];
      }
    }));
    final unique = <String, KmMediaSubtitle>{};
    for (final batch in batches) {
      for (final subtitle in batch) {
        unique.putIfAbsent(subtitle.url, () => subtitle);
      }
    }
    return KmMediaRules.prioritizePortuguese(unique.values);
  }

  Future<List<KmMediaSubtitle>> findPortugueseSubtitles({
    required String imdbId,
    required String mediaType,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if (!imdbId.startsWith('tt') ||
        int.tryParse(imdbId.substring(2)) == null ||
        (mediaType != 'movie' && mediaType != 'series')) return [];
    if (mediaType == 'series' &&
        (seasonNumber == null || episodeNumber == null)) return [];
    final contentId = mediaType == 'movie'
        ? imdbId
        : imdbId + ':' + seasonNumber.toString() + ':' + episodeNumber.toString();
    final manifestUri = Uri.parse(openSubtitlesManifest);
    try {
      final manifestResponse = await _client.get(manifestUri,
          headers: const {'Accept': 'application/json'}).timeout(_manifestTimeout);
      if (manifestResponse.statusCode != HttpStatus.ok) return [];
      final manifest = jsonDecode(manifestResponse.body);
      if (manifest is! Map || !_supportsResource(manifest['resources'], 'subtitles')) return [];
      final types = manifest['types'];
      if (types is! List || !types.map((e) => e.toString()).contains(mediaType)) return [];
      final endpoint = _resourceEndpoint(manifestUri, 'subtitles', mediaType, contentId);
      if (endpoint == null) return [];
      final response = await _client.get(endpoint,
          headers: const {'Accept': 'application/json'}).timeout(_streamTimeout);
      if (response.statusCode != HttpStatus.ok) return [];
      final payload = jsonDecode(response.body);
      if (payload is! Map || payload['subtitles'] is! List) return [];
      final subtitles = <KmMediaSubtitle>[];
      for (final raw in (payload['subtitles'] as List).take(100)) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final url = (item['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        if (!_isHttpUri(uri)) continue;
        final lang = (item['lang'] ?? item['language'] ?? '').toString().toLowerCase();
        final langName = (item['langName'] ?? item['languageName'] ?? '').toString();
        final isPortuguese = lang == 'por' || lang == 'pt' ||
            lang == 'pt-pt' || lang == 'pob' ||
            langName.toLowerCase().contains('portugu');
        if (!isPortuguese) continue;
        final format = (item['mimeType'] ?? item['format'] ??
            uri!.path.split('.').last).toString();
        final isBrazilian = lang == 'pob' || lang == 'pt-br' ||
            (langName.toLowerCase().contains('brasil') ||
            langName.toLowerCase().contains('brazil'));
        subtitles.add(KmMediaSubtitle(
          id: (item['id'] ?? url).toString(),
          url: url,
          language: langName.isEmpty
              ? (isBrazilian ? 'Português (Brasil)' : 'Português')
              : langName,
          lang: isBrazilian ? 'pt-br' : (lang == 'pt-pt' || langName.toLowerCase().contains('portugal') ? 'pt-pt' : 'por'),
          format: format,
        ));
      }
      return KmMediaRules.prioritizePortuguese(subtitles);
    } catch (_) {
      return [];
    }
  }

  bool _supportsResource(dynamic resources, String name) {
    if (resources is! List) return false;
    return resources.any((resource) {
      if (resource is String) return resource == name;
      return resource is Map && resource['name'] == name;
    });
  }

  bool _isHttpUri(Uri? uri) =>
      uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;

  bool _supportsStreamResource(dynamic resources) {
    if (resources is! List) return false;
    return resources.any((resource) {
      if (resource is String) return resource == 'stream';
      if (resource is Map) return resource['name'] == 'stream';
      return false;
    });
  }

  Uri? _streamEndpoint(Uri manifestUri, String mediaType, String contentId) {
    var base = manifestUri;
    if (base.path.endsWith('/manifest.json')) {
      base = base.replace(
        path: base.path.substring(0, base.path.length - 'manifest.json'.length),
        query: null,
        fragment: null,
      );
    } else {
      base = base.replace(
        path: base.path.endsWith('/') ? base.path : '${base.path}/',
        query: null,
        fragment: null,
      );
    }

    var endpoint = base.resolve('stream/$mediaType/$contentId.json');
    // Addon configuration tokens are commonly supplied as manifest query
    // parameters and must also be sent to the stream endpoint.
    if (manifestUri.hasQuery) {
      endpoint = endpoint.replace(queryParameters: manifestUri.queryParameters);
    }
    return _isHttpUri(endpoint) ? endpoint : null;
  }

  Future<List<_KmStremioCandidate>> _queryAddon({
    required String rawUrl,
    required String mediaType,
    required String contentId,
    required int sourceOrder,
    String? preferredAudioLanguage,
  }) async {
    final cacheKey = _KmStremioStreamCache.keyFor(
      '$rawUrl|$mediaType|$contentId|${preferredAudioLanguage ?? ''}',
    );
    final cached = await _KmStremioStreamCache.read(
      cacheKey,
      ttl: const Duration(minutes: 10),
      maxAge: const Duration(hours: 24),
      sourceOrder: sourceOrder,
    );
    if (cached != null && cached.isFresh) return cached.candidates;

    final result = await _queryAddonNetwork(
      rawUrl: rawUrl,
      mediaType: mediaType,
      contentId: contentId,
      sourceOrder: sourceOrder,
      preferredAudioLanguage: preferredAudioLanguage,
    );
    if (result.isNotEmpty) {
      await _KmStremioStreamCache.write(cacheKey, result);
      return result;
    }
    // When an addon is temporarily offline, retain its last useful stream list
    // for up to a day instead of leaving the user with an empty source picker.
    final reusableTorrents = cached?.candidates
        .where((candidate) => candidate.stream.isTorrent).toList() ??
        <_KmStremioCandidate>[];
    return reusableTorrents.isNotEmpty ? reusableTorrents : result;
  }

  Future<List<_KmStremioCandidate>> _queryAddonNetwork({
    required String rawUrl,
    required String mediaType,
    required String contentId,
    required int sourceOrder,
    String? preferredAudioLanguage,
  }) async {
    try {
      final manifestUri = Uri.tryParse(rawUrl.trim());
      if (manifestUri == null || !_isHttpUri(manifestUri)) {
        return <_KmStremioCandidate>[];
      }

      final manifestResponse = await _client
          .get(manifestUri, headers: const {'Accept': 'application/json'})
          .timeout(_manifestTimeout);
      if (manifestResponse.statusCode != HttpStatus.ok) return <_KmStremioCandidate>[];

      final manifestJson = jsonDecode(manifestResponse.body);
      if (manifestJson is! Map) return <_KmStremioCandidate>[];
      final manifest = Map<String, dynamic>.from(manifestJson);
      final types = manifest['types'];
      if (!_supportsStreamResource(manifest['resources']) ||
          types is! List ||
          !types.map((value) => value.toString()).contains(mediaType)) {
        return <_KmStremioCandidate>[];
      }

      final addonName =
          (manifest['name'] ?? manifest['id'] ?? manifestUri.host).toString();
      final identity =
          '${manifest['id'] ?? ''} $addonName ${manifestUri.host}'
              .toLowerCase();

      final endpoint = _streamEndpoint(manifestUri, mediaType, contentId);
      if (endpoint == null) return <_KmStremioCandidate>[];

      final stopwatch = Stopwatch()..start();
      final response = await _client
          .get(endpoint, headers: const {'Accept': 'application/json'})
          .timeout(_streamTimeout);
      stopwatch.stop();
      if (response.statusCode != HttpStatus.ok) return <_KmStremioCandidate>[];

      final payload = jsonDecode(response.body);
      if (payload is! Map || payload['streams'] is! List) return <_KmStremioCandidate>[];

      final streams = <KmMediaStream>[];
      for (final raw in (payload['streams'] as List).take(_maxStreamsPerAddon)) {
        if (raw is! Map) continue;
        final stream = Map<String, dynamic>.from(raw);

        // A direct HTTP(S) URL is played by ExoPlayer. Magnet/infoHash
        // results are retained separately and routed through KMTorrentBridge.
        if (stream.containsKey('ytId') ||
            stream.containsKey('externalUrl')) {
          continue;
        }

        final url = (stream['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        final behavior = stream['behaviorHints'];
        final filename = behavior is Map
            ? (behavior['filename'] ?? '').toString()
            : '';
        final label = [
          stream['name'],
          stream['title'],
          stream['description'],
          filename,
          if (uri != null && uri.pathSegments.isNotEmpty) uri.pathSegments.last,
        ].where((value) => value != null && value.toString().trim().isNotEmpty)
            .join(' ');

        final isTorrentFile = RegExp(r'\.torrent(?:$|[?#])',
            caseSensitive: false).hasMatch(url);
        final isDirectHttp = uri != null && _isHttpUri(uri) && !isTorrentFile;
        final rawInfoHash = (stream['infoHash'] ?? '').toString().trim();
        final infoHash = RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(rawInfoHash)
            ? rawInfoHash
            : null;
        final rawFileIndex = stream['fileIdx'] ?? stream['fileIndex'];
        final fileIndex = rawFileIndex is num
            ? rawFileIndex.toInt()
            : int.tryParse(rawFileIndex?.toString() ?? '');
        String? torrentUri;
        if (url.toLowerCase().startsWith('magnet:') || isTorrentFile) {
          torrentUri = url;
        } else if (!isDirectHttp && infoHash != null) {
          final trackers = stream['sources'] is List
              ? (stream['sources'] as List)
                  .map((value) => value.toString())
                  .where((value) => value.startsWith('tracker:'))
                  .map((value) => value.substring('tracker:'.length))
                  .where((value) => value.isNotEmpty)
              : const <String>[];
          final trackerQuery = trackers
              .map((value) => '&tr=${Uri.encodeComponent(value)}')
              .join();
          final displayName = label.trim().isEmpty ? 'KM stream' : label.trim();
          torrentUri = 'magnet:?xt=urn:btih:$infoHash'
              '&dn=${Uri.encodeComponent(displayName)}$trackerQuery';
        }
        if (!isDirectHttp && torrentUri == null) continue;
        if (KmMediaRules.isCamRelease(label)) continue;

        final quality = KmMediaRules.qualityFrom(label);
        // KM intentionally excludes UHD/4K and 8K streams, even when an
        // addon manifest advertises 2160p. Keep 1440p and below available.
        if (quality == '4K' || quality == '8K') continue;
        final seedCount = KmMediaRules.seedCountFrom(
          stream['seeders'] ?? stream['seeds'] ?? stream['seedCount'],
          label,
        );
        final audioMetadata = [
          stream['audioLanguage'],
          stream['audioLanguages'],
          stream['audio_language'],
          stream['audio_languages'],
        ].where((value) => value != null).join(' ').toLowerCase();
        final preferred = (preferredAudioLanguage ?? '').trim().toLowerCase();
        const languageAliases = <String, List<String>>{
          'en': ['english', 'eng'], 'es': ['spanish', 'spa', 'esp'],
          'fr': ['french', 'fre', 'fra'], 'de': ['german', 'ger', 'deu'],
          'it': ['italian', 'ita'], 'pt': ['portuguese', 'por'],
          'ja': ['japanese', 'jpn'], 'ko': ['korean', 'kor'],
          'zh': ['chinese', 'chi', 'zho'], 'ru': ['russian', 'rus'],
          'hi': ['hindi', 'hin'], 'ar': ['arabic', 'ara'],
          'nl': ['dutch', 'dut', 'nld'], 'sv': ['swedish', 'swe'],
          'no': ['norwegian', 'nor'], 'da': ['danish', 'dan'],
          'pl': ['polish', 'pol'], 'tr': ['turkish', 'tur'],
          'th': ['thai', 'tha'], 'vi': ['vietnamese', 'vie'],
          'id': ['indonesian', 'ind'], 'cs': ['czech', 'ces'],
          'hu': ['hungarian', 'hun'], 'ro': ['romanian', 'ron'],
          'el': ['greek', 'ell'], 'he': ['hebrew', 'heb'],
          'uk': ['ukrainian', 'ukr'],
        };
        final languageText = '$label $audioMetadata'.toLowerCase();
        final aliases = languageAliases[preferred] ?? [preferred];
        final languageMatch = preferred.isNotEmpty && aliases.any((alias) {
          if (alias.length <= 3) {
            return RegExp(r'(^|[^a-z])' + RegExp.escape(alias) + r'([^a-z]|$)')
                .hasMatch(languageText);
          }
          return languageText.contains(alias);
        });
        final originalAudio = RegExp(r'\boriginal(?: audio| language)?\b')
                .hasMatch(languageText) ||
            languageMatch;
        final headers = <String, String>{};
        final proxyHeaders = behavior is Map ? behavior['proxyHeaders'] : null;
        final rawHeaders = proxyHeaders is Map && proxyHeaders['request'] is Map
            ? proxyHeaders['request']
            : (proxyHeaders is Map ? proxyHeaders : stream['headers']);
        if (rawHeaders is Map) {
          for (final entry in rawHeaders.entries) {
            final key = entry.key.toString().trim();
            final value = entry.value.toString().trim();
            if (key.isNotEmpty && value.isNotEmpty) {
              headers[key] = value;
            }
          }
        }

        streams.add(KmMediaStream(
          name: addonName,
          title: label.trim().isEmpty ? addonName : label.trim(),
          url: isDirectHttp ? url : null,
          torrentUri: torrentUri,
          infoHash: infoHash,
          fileIndex: fileIndex,
          seedCount: seedCount,
          originalAudio: originalAudio,
          quality: quality == 'Desconhecida' ? 'Auto' : quality,
          qualityHeight: KmMediaRules.heightFrom(quality, label),
          addon: addonName,
          requestHeaders: headers,
        ));
      }

      if (streams.isEmpty) return <_KmStremioCandidate>[];
      return streams.map((stream) => _KmStremioCandidate(
        stream: stream,
        responseTimeMs: stopwatch.elapsedMilliseconds,
        sourceOrder: sourceOrder,
      )).toList();
    } on TimeoutException {
      return <_KmStremioCandidate>[];
    } catch (_) {
      // A broken addon must never prevent other configured addons from
      // returning their results.
      return <_KmStremioCandidate>[];
    }
  }

  Future<List<KmMediaStream>> findStreams({
    required Iterable<String> manifestUrls,
    required String mediaType,
    required String imdbId,
    int? seasonNumber,
    int? episodeNumber,
    String? preferredAudioLanguage,
  }) async {
    if (mediaType != 'movie' && mediaType != 'series') {
      return <KmMediaStream>[];
    }
    final contentIdBase = imdbId.trim();
    final isImdbId = RegExp(r'^tt[0-9]+$').hasMatch(contentIdBase);
    final isTmdbId = RegExp(r'^tmdb:[0-9]+$').hasMatch(contentIdBase);
    if (!isImdbId && !isTmdbId) {
      return <KmMediaStream>[];
    }
    if (mediaType == 'series' &&
        (seasonNumber == null ||
            episodeNumber == null ||
            seasonNumber < 0 ||
            episodeNumber < 1)) {
      return <KmMediaStream>[];
    }

    final urls = manifestUrls
        .map((value) => value.trim())
        .where((value) => _isHttpUri(Uri.tryParse(value)))
        .toSet()
        .toList();
    if (urls.isEmpty) return <KmMediaStream>[];

    final contentId = mediaType == 'movie'
        ? contentIdBase
        : '$contentIdBase:$seasonNumber:$episodeNumber';

    // Query configured addons concurrently so a slow addon does not delay
    // results from faster addons. Each addon has independent timeouts.
    final batches = await Future.wait(
      urls.asMap().entries.map((entry) => _queryAddon(
            rawUrl: entry.value,
            mediaType: mediaType,
            contentId: contentId,
            sourceOrder: entry.key,
             preferredAudioLanguage: preferredAudioLanguage,
          )),
    );

    final unique = <String, _KmStremioCandidate>{};
    for (final batch in batches) {
      for (final candidate in batch) {
        final stream = candidate.stream;
        final key = stream.url != null
            ? 'http:${stream.url}'
            : 'torrent:${stream.infoHash ?? stream.torrentUri ?? ''}:${stream.fileIndex ?? -1}';
        if (key != 'torrent:') unique.putIfAbsent(key, () => candidate);
      }
    }

    final sorted = unique.values.toList()
      ..sort((a, b) {
        final playback = KmMediaRules.compareStreamsForPlayback(a.stream, b.stream);
        if (playback != 0) return playback;
        // Preserve configured addon priority after the playback-quality
        // rules: HDHUB first, then Torrentio, then user-installed addons.
        final source = a.sourceOrder.compareTo(b.sourceOrder);
        return source != 0 ? source : a.responseTimeMs.compareTo(b.responseTimeMs);
      });

    return sorted.map((candidate) => candidate.stream).toList();
  }

  void dispose() => _client.close();
}