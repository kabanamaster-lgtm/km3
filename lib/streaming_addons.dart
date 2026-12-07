import 'dart:convert';

import 'package:http/http.dart' as http;

/// Stremio-compatible addon client used by KM's Films and Series module.
/// Direct HTTP streams are passed to ExoPlayer; magnet sources are converted
/// into native libtorrent sessions and loopback HTTP streams by KM's Android bridge.
class KmAddonStream {
  const KmAddonStream({
    required this.name,
    required this.title,
    required this.url,
    required this.quality,
    required this.qualityHeight,
    required this.addon,
    this.infoHash,
    this.fileIdx,
    this.subtitles = const [],
    this.behaviorHints,
    this.requestHeaders = const {},
    this.sources = const [],
    this.seeders,
  });

  final String name;
  final String title;
  final String? url;
  final String quality;
  final int? qualityHeight;
  final String addon;
  final String? infoHash;
  final int? fileIdx;
  final List<KmAddonSubtitle> subtitles;
  final Map<String, dynamic>? behaviorHints;
  final Map<String, String> requestHeaders;
  final List<String> sources;
  final int? seeders;

  bool get isMagnet => (url ?? '').toLowerCase().startsWith('magnet:') || (infoHash?.isNotEmpty ?? false);
  bool get needsTorrentEngine => isMagnet || (url ?? '').toLowerCase().startsWith('torrent:');

  String? get torrentUri {
    final rawUrl = (url ?? '').trim();
    if (rawUrl.toLowerCase().startsWith('magnet:')) return rawUrl;
    var hash = (infoHash ?? '').trim();
    if (hash.isEmpty && rawUrl.toLowerCase().startsWith('torrent:')) {
      hash = rawUrl.substring('torrent:'.length).trim();
    }
    if (hash.isEmpty) return null;
    final trackers = sources
        .where((source) => source.toLowerCase().startsWith('tracker:'))
        .map((source) => source.substring('tracker:'.length).trim())
        .where((tracker) => tracker.startsWith('udp://') || tracker.startsWith('http://') || tracker.startsWith('https://'));
    final buffer = StringBuffer('magnet:?xt=urn:btih:$hash&dn=KM');
    for (final tracker in trackers) {
      buffer.write('&tr=${Uri.encodeComponent(tracker)}');
    }
    return buffer.toString();
  }
  bool get isDirectHttp =>
      (url ?? '').startsWith('https://') || (url ?? '').startsWith('http://');
}

class KmAddonSubtitle {
  const KmAddonSubtitle({
    required this.id,
    required this.url,
    required this.language,
    this.lang,
    this.format,
  });

  final String id;
  final String url;
  final String language;
  final String? lang;
  final String? format;

  bool get isPortuguese => language.toLowerCase().contains('portugu');
  bool get isBrazilianPortuguese {
    final value = '${language.toLowerCase()} ${lang ?? ''}'.toLowerCase();
    return value.contains('brazil') ||
        value.contains('brasil') ||
        value.contains('pt-br') ||
        value.contains('pob');
  }

  bool get isEuropeanPortuguese {
    if (isBrazilianPortuguese) return false;
    final value = '${language.toLowerCase()} ${lang ?? ''}'.toLowerCase();
    return value.contains('portugal') || value.contains('pt-pt') ||
        (lang?.toLowerCase() == 'por');
  }
}

class KmStremioAddon {
  const KmStremioAddon({
    required this.name,
    required this.baseUrl,
    required this.resources,
    this.id = '',
  });

  final String name;
  final String id;
  final Uri baseUrl;
  final Set<String> resources;

  bool get supportsStreams => resources.contains('stream');
  bool get supportsSubtitles => resources.contains('subtitles');

  static Future<KmStremioAddon> fromManifest(
    Uri manifestUri, {
    http.Client? client,
  }) async {
    final response = await (client ?? http.Client()).get(manifestUri).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw HttpException('Addon manifest returned HTTP ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final resources = <String>{};
    for (final item in (json['resources'] as List? ?? const [])) {
      if (item is String) {
        resources.add(item);
      } else if (item is Map<String, dynamic> && item['name'] is String) {
        resources.add(item['name'] as String);
      }
    }
    return KmStremioAddon(
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? json['name'] as String
          : 'Stremio addon',
      id: json['id'] as String? ?? '',
      baseUrl: manifestUri.replace(path: manifestUri.path.replaceFirst(RegExp(r'/manifest\.json$'), ''), query: null),
      resources: resources,
    );
  }

  Uri endpoint(String resource, String type, String id) {
    final safeId = Uri.encodeComponent(id);
    return baseUrl.replace(
      path: '${baseUrl.path}/$resource/$type/$safeId.json'.replaceAll('//', '/'),
      query: null,
    );
  }

  Future<List<KmAddonStream>> getStreams({
    required String type,
    required String id,
    http.Client? client,
  }) async {
    if (!supportsStreams) return const [];
    final response = await (client ?? http.Client()).get(endpoint('stream', type, id)).timeout(const Duration(seconds: 22));
    if (response.statusCode != 200) return const [];
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final entries = data['streams'] as List? ?? const [];
    final results = <KmAddonStream>[];
    for (final item in entries.whereType<Map>()) {
      final stream = Map<String, dynamic>.from(item);
      final title = '${stream['title'] ?? ''}';
      final name = '${stream['name'] ?? ''}';
      final description = '${stream['description'] ?? ''}';
      final combined = '$name $title $description';
      if (KmStreamingRules.isCamRelease(combined)) continue;

      final url = stream['url'] as String?;
      final infoHash = stream['infoHash'] as String?;
      final sources = stream['sources'] as List?;
      final sourceQuality = sources?.join(' ') ?? '';
      final qualityText = '$combined $sourceQuality';
      final effectiveQuality = KmStreamingRules.qualityFrom(qualityText);
      final effectiveHeight = KmStreamingRules.heightFrom(effectiveQuality, qualityText);
      // KM mantém o limite máximo de 1080p e rejeita resoluções não verificáveis.
      if (effectiveHeight == null || effectiveHeight > 1080) continue;

      final seedText = '$combined ${stream['seeders'] ?? ''} ${stream['peers'] ?? ''}';
      final seedMatch = RegExp(r'(?:seeders?|seeds?|s)\\s*[:=]?\\s*(\\d+)', caseSensitive: false).firstMatch(seedText);
      final seeders = (stream['seeders'] is num)
          ? (stream['seeders'] as num).toInt()
          : int.tryParse(seedMatch?.group(1) ?? '');

      final behaviorHints = stream['behaviorHints'] is Map
          ? Map<String, dynamic>.from(stream['behaviorHints'] as Map)
          : null;
      final proxyHeaders = behaviorHints?['proxyHeaders'];
      final request = proxyHeaders is Map ? proxyHeaders['request'] : null;
      final requestHeaders = <String, String>{};
      if (request is Map) {
        for (final entry in request.entries) {
          final key = entry.key.toString().trim();
          final value = entry.value.toString().trim();
          if (key.isNotEmpty && value.isNotEmpty) requestHeaders[key] = value;
        }
      }

      results.add(KmAddonStream(
        name: name.isEmpty ? 'Fonte' : name,
        title: title.isEmpty ? description : title,
        url: url,
        quality: effectiveQuality,
        qualityHeight: effectiveHeight,
        addon: this.name,
        infoHash: infoHash,
        fileIdx: stream['fileIdx'] is num ? (stream['fileIdx'] as num).toInt() : null,
        behaviorHints: behaviorHints,
        requestHeaders: requestHeaders,
        sources: sources?.map((source) => source.toString()).toList() ?? const [],
        seeders: seeders,
      ));
    }
    results.sort((a, b) {
      // Prefer 1080p, then the best advertised swarm size; use direct HTTP
      // as a tie-breaker because it usually starts without torrent metadata.
      final quality = (b.qualityHeight ?? 0).compareTo(a.qualityHeight ?? 0);
      if (quality != 0) return quality;
      final seeds = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
      if (seeds != 0) return seeds;
      if (a.isDirectHttp != b.isDirectHttp) return a.isDirectHttp ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    return results;
  }

  Future<List<KmAddonSubtitle>> getSubtitles({
    required String type,
    required String id,
    http.Client? client,
  }) async {
    if (!supportsSubtitles) return const [];
    final response = await (client ?? http.Client()).get(endpoint('subtitles', type, id)).timeout(const Duration(seconds: 18));
    if (response.statusCode != 200) return const [];
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final entries = data['subtitles'] as List? ?? const [];
    final subtitles = <KmAddonSubtitle>[];
    for (final item in entries.whereType<Map>()) {
      final subtitle = Map<String, dynamic>.from(item);
      final url = subtitle['url'] as String?;
      if (url == null || url.isEmpty) continue;
      final language = '${subtitle['lang'] ?? subtitle['language'] ?? ''}';
      final lang = subtitle['lang'] as String?;
      subtitles.add(KmAddonSubtitle(
        id: '${subtitle['id'] ?? url}',
        url: url,
        language: language,
        lang: lang,
        format: subtitle['format'] as String?,
      ));
    }
    subtitles.sort((a, b) {
      int rank(KmAddonSubtitle s) {
        if (s.isEuropeanPortuguese) return 0;
        if (s.isBrazilianPortuguese) return 1;
        if (s.isPortuguese) return 2;
        return 3;
      }
      return rank(a).compareTo(rank(b));
    });
    return subtitles;
  }
}

class KmStreamingRules {
  static final RegExp _cam = RegExp(
    r'\b(cam|hdcam|camrip|cam[- .]?rip|hd[- .]?cam|telesync|telecine|ts|tsrip|xbet|workprint)\b',
    caseSensitive: false,
  );

  static bool isCamRelease(String value) => _cam.hasMatch(value);

  static String qualityFrom(String value) {
    final text = value.toLowerCase();
    if (RegExp(r'\b(2160p|4k|uhd)\b').hasMatch(text)) return '4K';
    if (RegExp(r'\b1080[pi]?\b').hasMatch(text)) return '1080p';
    if (RegExp(r'\b(720[pi]?)\b').hasMatch(text)) return '720p';
    if (RegExp(r'\b(576[pi]?|480[pi]?)\b').hasMatch(text)) return 'SD';
    return 'Desconhecida';
  }

  static int? heightFrom(String quality, String value) {
    final text = '$quality $value'.toLowerCase();
    if (RegExp(r'\b(2160p|4k|uhd)\b').hasMatch(text)) return 2160;
    if (RegExp(r'\b1080[pi]?\b').hasMatch(text)) return 1080;
    if (RegExp(r'\b720[pi]?\b').hasMatch(text)) return 720;
    if (RegExp(r'\b576[pi]?\b').hasMatch(text)) return 576;
    if (RegExp(r'\b480[pi]?\b').hasMatch(text)) return 480;
    return null;
  }

  static List<KmAddonSubtitle> prioritizePortuguese(
    Iterable<KmAddonSubtitle> subtitles,
  ) {
    final result = subtitles.toList();
    result.sort((a, b) {
      int rank(KmAddonSubtitle s) => s.isEuropeanPortuguese
          ? 0
          : s.isBrazilianPortuguese
              ? 1
              : s.isPortuguese
                  ? 2
                  : 3;
      return rank(a).compareTo(rank(b));
    });
    return result;
  }
}

class HttpException implements Exception {
  HttpException(this.message);
  final String message;
  @override
  String toString() => message;
}


/// Built-in addon catalogue. Addons are installed by KM automatically; no manual
/// addon URL entry is exposed in the normal user flow.
class KmStreamingAddonRegistry {
  KmStreamingAddonRegistry({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  void dispose() => _client.close();

  static final Uri torrentioManifest =
      Uri.parse('https://torrentio.strem.fun/manifest.json');
  static final Uri openSubtitlesManifest =
      Uri.parse('https://opensubtitles-v3.strem.io/manifest.json');

  Future<List<KmStremioAddon>> installBuiltIns({
    http.Client? client,
  }) async {
    final manifests = <Uri>[torrentioManifest, openSubtitlesManifest];
    final activeClient = client ?? _client;
    final installed = <KmStremioAddon>[];
    for (final manifest in manifests) {
      try {
        installed.add(await KmStremioAddon.fromManifest(manifest, client: activeClient));
      } catch (_) {
        // A temporary addon outage must not prevent the catalogue from opening.
      }
    }
    return installed;
  }

  Future<List<KmAddonStream>> findStreams({
    required String type,
    required String id,
    http.Client? client,
  }) async {
    final activeClient = client ?? _client;
    final addons = await installBuiltIns(client: activeClient);
    final streamAddons = addons.where((addon) => addon.supportsStreams);
    final results = <KmAddonStream>[];
    for (final addon in streamAddons) {
      try {
        results.addAll(await addon.getStreams(type: type, id: id, client: activeClient));
      } catch (_) {
        // Continue with the remaining providers.
      }
    }
    results.removeWhere((stream) =>
        KmStreamingRules.isCamRelease('${stream.name} ${stream.title}'));
    results.sort((a, b) {
      // Rank the best 1080p options first, then the largest advertised swarm.
      final quality = (b.qualityHeight ?? 0).compareTo(a.qualityHeight ?? 0);
      if (quality != 0) return quality;
      final seeds = (b.seeders ?? -1).compareTo(a.seeders ?? -1);
      if (seeds != 0) return seeds;
      if (a.isDirectHttp != b.isDirectHttp) return a.isDirectHttp ? -1 : 1;
      return a.addon.compareTo(b.addon);
    });
    return results;
  }

  Future<List<KmAddonSubtitle>> findSubtitles({
    required String type,
    required String id,
    http.Client? client,
  }) async {
    final activeClient = client ?? _client;
    final addons = await installBuiltIns(client: activeClient);
    final subtitleAddons = addons.where((addon) => addon.supportsSubtitles);
    final results = <KmAddonSubtitle>[];
    for (final addon in subtitleAddons) {
      try {
        results.addAll(await addon.getSubtitles(type: type, id: id, client: activeClient));
      } catch (_) {
        // A subtitle provider failure should not stop other providers.
      }
    }
    return KmStreamingRules.prioritizePortuguese(results);
  }
}
