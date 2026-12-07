import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'nuvio_providers.dart';

/// Stremio manifest client. Only direct HTTP(S) sources are supported;
/// torrent, magnet, infoHash, ytId and external-player results are ignored.
class KmStremioAddonSettings {
  static Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/km_cache/stremio_addons.json');
  }
  static Future<List<String>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return <String>[];
      final value = jsonDecode(await file.readAsString());
      if (value is! List) return <String>[];
      return value.map((v) => v.toString().trim())
        .where((v) => v.startsWith('https://') || v.startsWith('http://'))
        .toSet().toList();
    } catch (_) { return <String>[]; }
  }
  static Future<void> save(Iterable<String> urls) async {
    final values = urls.map((v) => v.trim())
      .where((v) => v.startsWith('https://') || v.startsWith('http://'))
      .toSet().toList();
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(values), flush: true);
  }
}

class KmStremioAddonClient {
  KmStremioAddonClient({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  Future<List<KmMediaStream>> findStreams({
    required Iterable<String> manifestUrls,
    required String mediaType,
    required String imdbId,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    if (mediaType != 'movie' && mediaType != 'series') return <KmMediaStream>[];
    final contentId = mediaType == 'movie'
      ? imdbId : '$imdbId:${seasonNumber ?? 1}:${episodeNumber ?? 1}';
    final results = <KmMediaStream>[];
    for (final rawUrl in manifestUrls.toSet()) {
      try {
        final manifestUri = Uri.parse(rawUrl.trim());
        if (manifestUri.scheme != 'https' && manifestUri.scheme != 'http') continue;
        final manifestResponse = await _client.get(manifestUri,
          headers: const {'Accept': 'application/json'}).timeout(const Duration(seconds: 12));
        if (manifestResponse.statusCode != 200) continue;
        final manifest = jsonDecode(manifestResponse.body);
        if (manifest is! Map) continue;
        final resources = manifest['resources'];
        final hasStream = resources is List && resources.any((r) =>
          r == 'stream' || (r is Map && r['name'] == 'stream'));
        final types = manifest['types'];
        if (!hasStream || types is! List || !types.contains(mediaType)) continue;
        var baseUri = manifestUri;
        if (baseUri.path.endsWith('/manifest.json')) {
          baseUri = baseUri.replace(path: baseUri.path.substring(
            0, baseUri.path.length - 'manifest.json'.length));
        } else if (!baseUri.path.endsWith('/')) {
          baseUri = baseUri.replace(path: '${baseUri.path}/');
        }
        final endpoint = baseUri.resolve('stream/$mediaType/$contentId.json');
        final response = await _client.get(endpoint,
          headers: const {'Accept': 'application/json'}).timeout(const Duration(seconds: 18));
        if (response.statusCode != 200) continue;
        final decoded = jsonDecode(response.body);
        if (decoded is! Map || decoded['streams'] is! List) continue;
        final addonName = (manifest['name'] ?? manifest['id'] ?? manifestUri.host).toString();
        final addonIdentity = '${manifest['id'] ?? ''} $addonName ${manifestUri.host}'.toLowerCase();
        if (addonIdentity.contains('torrentio')) continue;
        for (final raw in decoded['streams'] as List) {
          if (raw is! Map) continue;
          final stream = Map<String, dynamic>.from(raw);
          if (stream.containsKey('infoHash') || stream.containsKey('ytId') ||
              stream.containsKey('externalUrl')) continue;
          final url = (stream['url'] ?? '').toString().trim();
          final uri = Uri.tryParse(url);
          if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') ||
              url.toLowerCase().startsWith('magnet:') ||
              RegExp(r'\.torrent(?:$|[?#])', caseSensitive: false).hasMatch(url)) continue;
          final label = '${stream['name'] ?? ''} ${stream['title'] ?? ''}'.trim();
          if (KmNuvioRules.isCamRelease(label)) continue;
          final quality = KmNuvioRules.qualityFrom(label);
          final headers = <String, String>{};
          final behavior = stream['behaviorHints'];
          final rawHeaders = behavior is Map ? behavior['proxyHeaders'] : stream['headers'];
          if (rawHeaders is Map) {
            for (final entry in rawHeaders.entries) {
              final key = entry.key.toString().trim();
              final value = entry.value.toString().trim();
              if (key.isNotEmpty && value.isNotEmpty) headers[key] = value;
            }
          }
          results.add(KmMediaStream(
            name: addonName, title: label.isEmpty ? addonName : label, url: url,
            quality: quality == 'Desconhecida' ? 'Auto' : quality,
            qualityHeight: KmNuvioRules.heightFrom(quality, label),
            addon: addonName, requestHeaders: headers,
          ));
        }
      } catch (_) {
        // Keep checking the other configured addons.
      }
    }
    final unique = <String, KmMediaStream>{};
    for (final stream in results) { unique.putIfAbsent(stream.url!, () => stream); }
    final sorted = unique.values.toList();
    sorted.sort((a, b) {
      int rank(KmMediaStream s) {
        if (s.qualityHeight == 1080) return 0;
        if (s.qualityHeight == 720) return 1;
        if (s.quality == 'Auto') return 2;
        if (s.qualityHeight != null) return 3;
        return 4;
      }
      return rank(a).compareTo(rank(b));
    });
    return sorted;
  }
  void dispose() => _client.close();
}
