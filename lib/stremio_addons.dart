import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'nuvio_providers.dart';

/// Persists user-configured Stremio manifest URLs on this device.
class KmStremioAddonSettings {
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

  static Future<List<String>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return <String>[];
      final value = jsonDecode(await file.readAsString());
      if (value is! List) return <String>[];
      return value
          .map((entry) => entry.toString().trim())
          .where(_isHttpUrl)
          .toSet()
          .toList();
    } catch (_) {
      return <String>[];
    }
  }

  static Future<void> save(Iterable<String> urls) async {
    final values = urls
        .map((value) => value.trim())
        .where(_isHttpUrl)
        .toSet()
        .toList();
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(values), flush: true);
  }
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

/// Reads the public Stremio Addon protocol. KM only forwards authorized,
/// directly playable HTTP(S) media URLs to its player. Torrent/magnet,
/// infoHash, YouTube-ID and external-player results are not supported.
class KmStremioAddonClient {
  KmStremioAddonClient({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  static const _manifestTimeout = Duration(seconds: 10);
  static const _streamTimeout = Duration(seconds: 14);
  static const _maxStreamsPerAddon = 40;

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
        !RegExp(r'[0-9]+').hasMatch(imdbId.substring(2)) ||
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
            langName.toLowerCase().contains('brasil');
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
      return KmNuvioRules.prioritizePortuguese(subtitles);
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

      // Do not invoke Torrentio. Its torrent/debrid-oriented results are
      // outside the direct, authorized-source scope supported by KM.
      if (identity.contains('torrentio')) return <_KmStremioCandidate>[];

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

        // These fields describe non-direct stream types in the Stremio
        // protocol. They are intentionally not interpreted as media URLs.
        if (stream.containsKey('infoHash') ||
            stream.containsKey('ytId') ||
            stream.containsKey('externalUrl')) {
          continue;
        }

        final url = (stream['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        if (uri == null ||
            !_isHttpUri(uri) ||
            RegExp(r'\.torrent(?:$|[?#])', caseSensitive: false)
                .hasMatch(url)) {
          continue;
        }

        final behavior = stream['behaviorHints'];
        final filename = behavior is Map
            ? (behavior['filename'] ?? '').toString()
            : '';
        final label = [
          stream['name'],
          stream['title'],
          stream['description'],
          filename,
          uri.pathSegments.isEmpty ? '' : uri.pathSegments.last,
        ].where((value) => value != null && value.toString().trim().isNotEmpty)
            .join(' ');

        if (KmNuvioRules.isCamRelease(label)) continue;

        final quality = KmNuvioRules.qualityFrom(label);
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
          url: url,
          quality: quality == 'Desconhecida' ? 'Auto' : quality,
          qualityHeight: KmNuvioRules.heightFrom(quality, label),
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
    if (!RegExp(r'^tt[0-9]+$').hasMatch(imdbId)) {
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
        final url = candidate.stream.url;
        if (url != null) unique.putIfAbsent(url, () => candidate);
      }
    }

    final sorted = unique.values.toList()
      ..sort((a, b) {
        int qualityRank(KmMediaStream stream) {
          if (stream.qualityHeight == 1080) return 0;
          if (stream.qualityHeight == 720) return 1;
          if (stream.quality == 'Auto') return 2;
          if (stream.qualityHeight != null) return 3;
          return 4;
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
).hasMatch(imdbId) ||
        (mediaType != 'movie' && mediaType != 'series')) return [];
    if (mediaType == 'series' &&
        (seasonNumber == null || episodeNumber == null)) return [];
    final contentId = mediaType == 'movie'
        ? imdbId
        : '$imdbId:$seasonNumber:$episodeNumber';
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
        final portuguese = lang == 'por' || lang == 'pt' ||
            lang == 'pt-pt' || langName.toLowerCase().contains('portugu');
        if (!portuguese) continue;
        final format = (item['mimeType'] ?? item['format'] ?? uri!.path.split('.').last).toString();
        subtitles.add(KmMediaSubtitle(
          id: (item['id'] ?? url).toString(),
          url: url,
          language: langName.isEmpty ? (lang == 'pt-br' ? 'Português (Brasil)' : 'Português') : langName,
          lang: lang,
          format: format,
        ));
      }
      return KmNuvioRules.prioritizePortuguese(subtitles);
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

      // Do not invoke Torrentio. Its torrent/debrid-oriented results are
      // outside the direct, authorized-source scope supported by KM.
      if (identity.contains('torrentio')) return <_KmStremioCandidate>[];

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

        // These fields describe non-direct stream types in the Stremio
        // protocol. They are intentionally not interpreted as media URLs.
        if (stream.containsKey('infoHash') ||
            stream.containsKey('ytId') ||
            stream.containsKey('externalUrl')) {
          continue;
        }

        final url = (stream['url'] ?? '').toString().trim();
        final uri = Uri.tryParse(url);
        if (uri == null ||
            !_isHttpUri(uri) ||
            RegExp(r'\.torrent(?:$|[?#])', caseSensitive: false)
                .hasMatch(url)) {
          continue;
        }

        final behavior = stream['behaviorHints'];
        final filename = behavior is Map
            ? (behavior['filename'] ?? '').toString()
            : '';
        final label = [
          stream['name'],
          stream['title'],
          stream['description'],
          filename,
          uri.pathSegments.isEmpty ? '' : uri.pathSegments.last,
        ].where((value) => value != null && value.toString().trim().isNotEmpty)
            .join(' ');

        if (KmNuvioRules.isCamRelease(label)) continue;

        final quality = KmNuvioRules.qualityFrom(label);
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
          url: url,
          quality: quality == 'Desconhecida' ? 'Auto' : quality,
          qualityHeight: KmNuvioRules.heightFrom(quality, label),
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
    if (!RegExp(r'^tt[0-9]+$').hasMatch(imdbId)) {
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
        final url = candidate.stream.url;
        if (url != null) unique.putIfAbsent(url, () => candidate);
      }
    }

    final sorted = unique.values.toList()
      ..sort((a, b) {
        int qualityRank(KmMediaStream stream) {
          if (stream.qualityHeight == 1080) return 0;
          if (stream.qualityHeight == 720) return 1;
          if (stream.quality == 'Auto') return 2;
          if (stream.qualityHeight != null) return 3;
          return 4;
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
