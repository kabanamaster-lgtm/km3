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
    final urls = <String>[torrentioManifest];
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
      // A damaged preferences file must not disable the built-in Torrentio.
    }
    final seen = <String>{};
    return urls.where((url) => _isHttpUrl(url) && seen.add(url)).map((url) =>
      KmStremioAddonEntry(
        url: url,
        enabled: url == torrentioManifest || !disabled.contains(url),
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
    final seen = <String>{torrentioManifest};
    final entries = <KmStremioAddonEntry>[
      const KmStremioAddonEntry(url: torrentioManifest, enabled: true),
      ...urls.map((value) => value.trim())
          .where((url) => url != torrentioManifest && _isHttpUrl(url) && seen.add(url))
          .map((url) => KmStremioAddonEntry(url: url, enabled: previous[url] ?? true)),
    ];
    await _write(entries);
  }

  static Future<void> setEnabled(String url, bool enabled) async {
    if (url == torrentioManifest) return;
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
              ? (isBrazilian ? 'Português (Brasil)' : 'Português (Portugal)')
              : langName,
          lang: isBrazilian ? 'pt-br' : (lang == 'por' ? 'pt-pt' : lang),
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
  }) async {
    if (mediaType != 'movie' && mediaType != 'series') {
      return <KmMediaStream>[];
    }
    final contentIdBase = imdbId.trim();
    final isImdbId = RegExp(r'^tt[0-9]+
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
        int qualityRank(KmMediaStream stream) {
          final height = stream.qualityHeight;
          if (height != null && height >= 4320) return 0;
          if (height != null && height >= 2160) return 1;
          if (height != null && height >= 1440) return 2;
          if (height != null && height >= 1080) return 3;
          if (height != null && height >= 720) return 4;
          if (stream.quality == 'Auto') return 5;
          if (height != null) return 6;
          return 7;
        }

        final quality = qualityRank(a.stream).compareTo(qualityRank(b.stream));
        if (quality != 0) return quality;
        final speed = a.responseTimeMs.compareTo(b.responseTimeMs);
        return speed != 0 ? speed : a.sourceOrder.compareTo(b.sourceOrder);
      });

    return sorted.map((candidate) => candidate.stream).toList();
  }

  void dispose() => _client.close();
}
).hasMatch(contentIdBase);
    final isTmdbId = RegExp(r'^tmdb:[0-9]+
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
        ? imdbId
        : '$imdbId:$seasonNumber:$episodeNumber';

    // Query configured addons concurrently so a slow addon does not delay
    // results from faster addons. Each addon has independent timeouts.
    final batches = await Future.wait(
      urls.asMap().entries.map((entry) => _queryAddon(
            rawUrl: entry.value,
            mediaType: mediaType,
            contentId: contentId,
            sourceOrder: entry.key,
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
        int qualityRank(KmMediaStream stream) {
          final height = stream.qualityHeight;
          if (height != null && height >= 2160) return 0;
          if (height != null && height >= 1440) return 1;
          if (height != null && height >= 1080) return 2;
          if (height != null && height >= 720) return 3;
          if (stream.quality == 'Auto') return 4;
          if (height != null) return 5;
          return 6;
        }

        final quality = qualityRank(a.stream).compareTo(qualityRank(b.stream));
        if (quality != 0) return quality;
        final speed = a.responseTimeMs.compareTo(b.responseTimeMs);
        return speed != 0 ? speed : a.sourceOrder.compareTo(b.sourceOrder);
      });

    return sorted.map((candidate) => candidate.stream).toList();
  }

  void dispose() => _client.close();
}
).hasMatch(contentIdBase);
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
        ? imdbId
        : '$imdbId:$seasonNumber:$episodeNumber';

    // Query configured addons concurrently so a slow addon does not delay
    // results from faster addons. Each addon has independent timeouts.
    final batches = await Future.wait(
      urls.asMap().entries.map((entry) => _queryAddon(
            rawUrl: entry.value,
            mediaType: mediaType,
            contentId: contentId,
            sourceOrder: entry.key,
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
        int qualityRank(KmMediaStream stream) {
          final height = stream.qualityHeight;
          if (height != null && height >= 2160) return 0;
          if (height != null && height >= 1440) return 1;
          if (height != null && height >= 1080) return 2;
          if (height != null && height >= 720) return 3;
          if (stream.quality == 'Auto') return 4;
          if (height != null) return 5;
          return 6;
        }

        final quality = qualityRank(a.stream).compareTo(qualityRank(b.stream));
        if (quality != 0) return quality;
        final speed = a.responseTimeMs.compareTo(b.responseTimeMs);
        return speed != 0 ? speed : a.sourceOrder.compareTo(b.sourceOrder);
      });

    return sorted.map((candidate) => candidate.stream).toList();
  }

  void dispose() => _client.close();
}
