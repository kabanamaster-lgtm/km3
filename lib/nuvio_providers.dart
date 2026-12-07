import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

class KmMediaStream {
  const KmMediaStream({
    required this.name,
    required this.title,
    required this.url,
    required this.quality,
    required this.qualityHeight,
    required this.addon,
    this.subtitles = const [],
    this.requestHeaders = const {},
  });

  final String name;
  final String title;
  final String? url;
  final String quality;
  final int? qualityHeight;
  final String addon;
  final List<KmMediaSubtitle> subtitles;
  final Map<String, String> requestHeaders;

  bool get isDirectHttp =>
      (url ?? '').startsWith('https://') || (url ?? '').startsWith('http://');
}

class KmMediaSubtitle {
  const KmMediaSubtitle({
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
    return value.contains('brazil') || value.contains('brasil') ||
        value.contains('pt-br') || value.contains('pob');
  }

  bool get isEuropeanPortuguese {
    if (isBrazilianPortuguese) return false;
    final value = '${language.toLowerCase()} ${lang ?? ''}'.toLowerCase();
    return value.contains('portugal') || value.contains('pt-pt') ||
        lang?.toLowerCase() == 'por' || lang?.toLowerCase() == 'pt';
  }
}

class KmNuvioRules {
  static final RegExp _cam = RegExp(
    r'\b(cam|ts|hdcam|camrip|cam[- .]?rip|hd[- .]?cam|telesync|telecine|xbet|workprint)\b',
    caseSensitive: false,
  );

  static bool isCamRelease(String value) => _cam.hasMatch(value);

  static String qualityFrom(String value) {
    final text = value.toLowerCase();
    if (RegExp(r'\b(2160p|4k|uhd)\b').hasMatch(text)) return '4K';
    if (RegExp(r'\b1080[pi]?\b').hasMatch(text)) return '1080p';
    if (RegExp(r'\b720[pi]?\b').hasMatch(text)) return '720p';
    if (RegExp(r'\b(576[pi]?|480[pi]?)\b').hasMatch(text)) return 'SD';
    if (text.contains('auto') || text.contains('adaptive') || text.contains('hls')) return 'Auto';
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

  static List<KmMediaSubtitle> prioritizePortuguese(
    Iterable<KmMediaSubtitle> subtitles,
  ) {
    final result = subtitles.toList();
    result.sort((a, b) {
      int rank(KmMediaSubtitle s) => s.isEuropeanPortuguese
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


class KmNuvioRepositoryEntry {
  const KmNuvioRepositoryEntry({required this.url, required this.enabled});
  final String url;
  final bool enabled;
}

/// User-managed Nuvio JavaScript provider repositories. Defaults are preserved
/// on first launch; custom repositories are stored separately on this device.
class KmNuvioRepositorySettings {
  static const List<String> defaultUrls = [
    'https://raw.githubusercontent.com/yoruix/nuvio-providers/refs/heads/main/manifest.json',
    'https://raw.githubusercontent.com/jaredhowland/d3adlyrocket-all-in-one-nuvio/refs/heads/main/manifest.json',
    'https://raw.githubusercontent.com/michat88/nuvio-providers/refs/heads/main/manifest.json',
    'https://raw.githubusercontent.com/D3adlyRocket/Nuvio-TV/refs/heads/main/manifest.json',
    'https://raw.githubusercontent.com/ptmy53/nuvio-plugins/main/manifest.json',
  ];

  static Future<File> _file() async {
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/km_cache/nuvio_repositories.json');
  }

  static bool _isHttpUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  static Future<List<KmNuvioRepositoryEntry>> loadEntries() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return defaultUrls
            .map((url) => KmNuvioRepositoryEntry(url: url, enabled: true))
            .toList();
      }
      final decoded = jsonDecode(await file.readAsString());
      final raw = decoded is Map && decoded['repositories'] is List
          ? decoded['repositories'] as List
          : decoded is List
              ? decoded
              : const <dynamic>[];
      final seen = <String>{};
      return raw.map((value) {
        final map = value is Map ? value : <String, dynamic>{'url': value};
        final url = (map['url'] ?? '').toString().trim();
        if (!_isHttpUrl(url) || !seen.add(url)) return null;
        return KmNuvioRepositoryEntry(
          url: url,
          enabled: map['enabled'] != false,
        );
      }).whereType<KmNuvioRepositoryEntry>().toList();
    } catch (_) {
      return defaultUrls
          .map((url) => KmNuvioRepositoryEntry(url: url, enabled: true))
          .toList();
    }
  }

  static Future<List<String>> loadEnabledUrls() async =>
      (await loadEntries())
          .where((entry) => entry.enabled)
          .map((entry) => entry.url)
          .toList();

  static Future<void> saveEntries(Iterable<KmNuvioRepositoryEntry> values) async {
    final seen = <String>{};
    final entries = values.where((entry) =>
        _isHttpUrl(entry.url) && seen.add(entry.url.trim())).toList();
    final file = await _file();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({
      'repositories': entries.map((entry) => {
        'url': entry.url.trim(),
        'enabled': entry.enabled,
      }).toList(),
    }), flush: true);
  }

  static Future<String> inspectManifest(String rawUrl) async {
    final url = rawUrl.trim();
    final uri = Uri.tryParse(url);
    if (!_isHttpUrl(url) || uri == null) {
      throw Exception('Introduz um URL HTTP ou HTTPS válido, sem credenciais.');
    }
    final response = await http.get(
      uri,
      headers: const {'Accept': 'application/json'},
    ).timeout(const Duration(seconds: 12));
    if (response.statusCode != HttpStatus.ok) {
      throw Exception('O repositório respondeu HTTP ${response.statusCode}.');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map || decoded['scrapers'] is! List) {
      throw Exception('Este manifesto não tem o formato de repositório Nuvio (scrapers).');
    }
    final compatible = (decoded['scrapers'] as List).whereType<Map>().any((scraper) {
      final types = (scraper['supportedTypes'] as List? ?? const [])
          .map((value) => value.toString().toLowerCase()).toSet();
      return scraper['enabled'] != false &&
          (types.contains('movie') || types.contains('tv') || types.contains('series')) &&
          (scraper['filename'] ?? '').toString().trim().isNotEmpty;
    });
    if (!compatible) {
      throw Exception('O repositório não contém fornecedores ativos para filmes ou séries.');
    }
    final name = (decoded['name'] ?? uri.host).toString().trim();
    return name.isEmpty ? uri.host : name;
  }
}

class _KmNuvioProvider {
  const _KmNuvioProvider({
    required this.id,
    required this.name,
    required this.scriptUrl,
    required this.repository,
  });

  final String id;
  final String name;
  final Uri scriptUrl;
  final String repository;
}

/// Runs Nuvio JavaScript scrapers in an isolated WebView context. Network
/// requests are bridged through Dart's HTTP client to avoid browser CORS
/// restrictions. Only direct HTTP(S) sources are passed to playback.
class KmNuvioProviderRegistry {
  KmNuvioProviderRegistry({http.Client? client})
      : _client = client ?? http.Client() {
    _controller = WebViewController();
    _ready = _initialize();
  }

  static const List<String> _preferredProviders = [
    'vidlink', 'vidnest', 'vixsrc', 'dahmermovies', 'yflix', 'netmirror',
    'moviesmod', 'moviebox', 'streamflix', 'cinevibe', 'animekai',
    '4khdhub', 'uhdmovies', 'animepahe', 'hdhub4u', 'moviesdrive',
    'vidnest-anime', 'vidrock', 'xprime', 'allwish', 'allanime',
    'anthology_plus', 'vidmody', 'cinemacity', 'csnuvio-watch2movies',
  ];

  final http.Client _client;
  late final WebViewController _controller;
  late final Future<void> _ready;
  final Map<int, Completer<Map<String, dynamic>>> _resultWaiters = {};
  final Map<String, String> _scriptCache = {};
  int _nextCallId = 0;
  bool _disposed = false;
  // Retains provider failures so the detail screen can explain why playback
  // did not produce a directly playable HTTP(S) source.
  final List<String> lastDiagnostics = <String>[];

  Widget get hostWidget => SizedBox(
        width: 1,
        height: 1,
        child: WebViewWidget(controller: _controller),
      );

  static const String _bootstrap = r'''
<!doctype html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head>
<body><script>
(function () {
  var pending = Object.create(null);
  var sequence = 0;
  window.fetch = function (input, init) {
    init = init || {};
    var url = typeof input === 'string' ? input : (input && input.url) || '';
    var method = String(init.method || (input && input.method) || 'GET').toUpperCase();
    var headers = {};
    var sourceHeaders = init.headers || (input && input.headers);
    if (sourceHeaders && typeof sourceHeaders.forEach === 'function') {
      sourceHeaders.forEach(function (value, key) { headers[key] = value; });
    } else if (Array.isArray(sourceHeaders)) {
      sourceHeaders.forEach(function (pair) { if (pair && pair.length > 1) headers[pair[0]] = pair[1]; });
    } else if (sourceHeaders && typeof sourceHeaders === 'object') {
      Object.keys(sourceHeaders).forEach(function (key) { headers[key] = String(sourceHeaders[key]); });
    }
    var body = init.body == null ? null : (typeof init.body === 'string' ? init.body : String(init.body));
    var id = String(++sequence);
    return new Promise(function (resolve, reject) {
      pending[id] = { resolve: resolve, reject: reject };
      try {
        KMBridge.postMessage(JSON.stringify({
          id: id, url: String(url), method: method, headers: headers, body: body
        }));
      } catch (error) {
        delete pending[id];
        reject(error);
      }
    });
  };

  window.__kmResolveFetch = function (id, encodedPayload) {
    var waiter = pending[String(id)];
    if (!waiter) return;
    delete pending[String(id)];
    try {
      var payloadBytes = Uint8Array.from(atob(encodedPayload), function (c) { return c.charCodeAt(0); });
      var payload = JSON.parse(new TextDecoder().decode(payloadBytes));
      var binary = atob(payload.bodyB64 || '');
      var bytes = new Uint8Array(binary.length);
      for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      var text = new TextDecoder().decode(bytes);
      var headerMap = payload.headers || {};
      var responseHeaders = {
        get: function (name) { return headerMap[String(name).toLowerCase()] || null; },
        has: function (name) { return Object.prototype.hasOwnProperty.call(headerMap, String(name).toLowerCase()); },
        forEach: function (callback) {
          Object.keys(headerMap).forEach(function (name) { callback(headerMap[name], name); });
        },
        entries: function () { return Object.entries(headerMap)[Symbol.iterator](); }
      };
      var response = {
        ok: payload.status >= 200 && payload.status < 300,
        status: payload.status || 0,
        statusText: payload.statusText || '',
        url: payload.url || '',
        headers: responseHeaders,
        text: function () { return Promise.resolve(text); },
        json: function () { return Promise.resolve(JSON.parse(text)); },
        arrayBuffer: function () { return Promise.resolve(bytes.buffer); },
        blob: function () { return Promise.resolve(new Blob([bytes])); },
        clone: function () { return response; }
      };
      waiter.resolve(response);
    } catch (error) {
      waiter.reject(error);
    }
  };

  window.__kmRejectFetch = function (id, message) {
    var waiter = pending[String(id)];
    if (!waiter) return;
    delete pending[String(id)];
    waiter.reject(new Error(String(message || 'Network request failed')));
  };

  window.process = window.process || { env: {} };
  window.process.env = window.process.env || {};
  window.global = window;
  if (!window.Buffer) {
    var BufferShim = function (value, encoding) { return BufferShim.from(value, encoding); };
    BufferShim.from = function (value, encoding) {
      var bytes;
      if (typeof value === 'string') {
        var mode = String(encoding || 'utf8').toLowerCase();
        if (mode === 'base64') {
          var decoded = atob(value.replace(/\s/g, ''));
          bytes = new Uint8Array(decoded.length);
          for (var i = 0; i < decoded.length; i++) bytes[i] = decoded.charCodeAt(i);
        } else if (mode === 'hex') {
          var hex = value.replace(/\s/g, '');
          bytes = new Uint8Array(Math.floor(hex.length / 2));
          for (var h = 0; h < bytes.length; h++) bytes[h] = parseInt(hex.substr(h * 2, 2), 16) || 0;
        } else if (mode === 'latin1' || mode === 'binary') {
          bytes = new Uint8Array(value.length);
          for (var b = 0; b < value.length; b++) bytes[b] = value.charCodeAt(b) & 255;
        } else {
          bytes = new TextEncoder().encode(value);
        }
      } else if (value instanceof ArrayBuffer) {
        bytes = new Uint8Array(value.slice(0));
      } else if (ArrayBuffer.isView(value)) {
        bytes = new Uint8Array(value.buffer.slice(value.byteOffset, value.byteOffset + value.byteLength));
      } else if (Array.isArray(value)) {
        bytes = new Uint8Array(value);
      } else {
        throw new TypeError('Unsupported Buffer input');
      }
      var output = new Uint8Array(bytes);
      output.toString = function (format) {
        var kind = String(format || 'utf8').toLowerCase();
        if (kind === 'base64') {
          var binary = '';
          for (var x = 0; x < output.length; x++) binary += String.fromCharCode(output[x]);
          return btoa(binary);
        }
        if (kind === 'hex') {
          return Array.from(output).map(function (n) { return n.toString(16).padStart(2, '0'); }).join('');
        }
        if (kind === 'latin1' || kind === 'binary') {
          return Array.from(output).map(function (n) { return String.fromCharCode(n); }).join('');
        }
        return new TextDecoder().decode(output);
      };
      output.equals = function (other) {
        var compare = BufferShim.from(other);
        if (compare.length !== output.length) return false;
        for (var y = 0; y < output.length; y++) if (compare[y] !== output[y]) return false;
        return true;
      };
      return output;
    };
    BufferShim.alloc = function (size, fill) {
      var output = new Uint8Array(Math.max(0, Number(size) || 0));
      if (fill !== undefined) output.fill(typeof fill === 'number' ? fill : BufferShim.from(fill)[0] || 0);
      return BufferShim.from(output);
    };
    BufferShim.concat = function (list, totalLength) {
      var parts = list.map(function (item) { return BufferShim.from(item); });
      var size = totalLength == null ? parts.reduce(function (sum, part) { return sum + part.length; }, 0) : totalLength;
      var output = new Uint8Array(size);
      var offset = 0;
      parts.forEach(function (part) {
        var length = Math.min(part.length, Math.max(0, size - offset));
        output.set(part.subarray(0, length), offset);
        offset += length;
      });
      return BufferShim.from(output);
    };
    BufferShim.byteLength = function (value) { return new TextEncoder().encode(String(value)).length; };
    BufferShim.isBuffer = function (value) { return value instanceof Uint8Array; };
    window.Buffer = BufferShim;
  }

  window.__kmRunProvider = function (callId, source64, tmdbId, mediaType, season, episode) {
    try {
      var sourceBytes = Uint8Array.from(atob(source64), function (c) { return c.charCodeAt(0); });
      var source = new TextDecoder().decode(sourceBytes);
      var module = { exports: {} };
      var exports = module.exports;
      var global = window;
      (function (module, exports, global, process, Buffer) { eval(source); })(
        module, exports, global, window.process, window.Buffer
      );
      var exported = module.exports || {};
      var getStreams = exported.getStreams ||
        (exported.default && exported.default.getStreams) ||
        (typeof exported.default === 'function' ? exported.default : null) ||
        window.getStreams ||
        (window.VidlinkScraperModule && window.VidlinkScraperModule.getStreams) ||
        (window.CinevibeScraperModule && window.CinevibeScraperModule.getStreams);
      if (typeof getStreams !== 'function') {
        var moduleName = Object.keys(window).find(function (key) {
          return /ScraperModule$/.test(key) && window[key] && typeof window[key].getStreams === 'function';
        });
        if (moduleName) getStreams = window[moduleName].getStreams;
      }
      if (typeof getStreams !== 'function') throw new Error('Provider does not export getStreams');
      Promise.resolve().then(function () {
        return getStreams(String(tmdbId), mediaType, season, episode);
      }).then(function (streams) {
        KMResult.postMessage(JSON.stringify({
          id: callId, ok: true, streams: Array.isArray(streams) ? streams : []
        }));
      }).catch(function (error) {
        KMResult.postMessage(JSON.stringify({
          id: callId, ok: false, error: String(error && error.message || error), streams: []
        }));
      });
    } catch (error) {
      KMResult.postMessage(JSON.stringify({
        id: callId, ok: false, error: String(error && error.message || error), streams: []
      }));
    }
  };
})();
</script></body></html>
''';

  Future<void> _initialize() async {
    await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await _controller.addJavaScriptChannel(
      'KMBridge',
      onMessageReceived: (message) => unawaited(_handleFetch(message.message)),
    );
    await _controller.addJavaScriptChannel(
      'KMResult',
      onMessageReceived: (message) => _handleProviderResult(message.message),
    );
    await _controller.setNavigationDelegate(NavigationDelegate(
      onNavigationRequest: (_) => NavigationDecision.prevent,
    ));
    await _controller.loadHtmlString(_bootstrap, baseUrl: 'https://km.local/');
  }

  Future<void> _handleFetch(String raw) async {
    if (_disposed) return;
    String? requestId;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      requestId = data['id']?.toString();
      final uri = Uri.tryParse((data['url'] ?? '').toString());
      if (requestId == null || uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http')) {
        throw Exception('Provider request URL is invalid');
      }
      final method = (data['method'] ?? 'GET').toString().toUpperCase();
      final request = http.Request(method, uri);
      final rawHeaders = data['headers'];
      if (rawHeaders is Map) {
        for (final entry in rawHeaders.entries) {
          final key = entry.key.toString().trim();
          final value = entry.value.toString().trim();
          if (key.isEmpty || value.isEmpty ||
              const {'host', 'content-length', 'connection', 'accept-encoding'}.contains(key.toLowerCase())) {
            continue;
          }
          request.headers[key] = value;
        }
      }
      final body = data['body'];
      if (body is String && body.isNotEmpty && method != 'GET' && method != 'HEAD') {
        request.body = body;
      }
      final response = await _client.send(request).timeout(const Duration(seconds: 18));
      final bytes = await response.stream.toBytes().timeout(const Duration(seconds: 18));
      if (bytes.length > 12 * 1024 * 1024) {
        throw Exception('Provider response is too large');
      }
      final headers = <String, String>{};
      response.headers.forEach((key, value) => headers[key.toLowerCase()] = value);
      final payload = <String, dynamic>{
        'status': response.statusCode,
        'statusText': response.reasonPhrase ?? '',
        'url': uri.toString(),
        'headers': headers,
        'bodyB64': base64Encode(bytes),
      };
      final encoded = base64Encode(utf8.encode(jsonEncode(payload)));
      await _controller.runJavaScript(
        "window.__kmResolveFetch(${jsonEncode(requestId)}, ${jsonEncode(encoded)});",
      );
    } catch (error) {
      if (requestId != null && !_disposed) {
        try {
          await _controller.runJavaScript(
            "window.__kmRejectFetch(${jsonEncode(requestId)}, ${jsonEncode(error.toString())});",
          );
        } catch (_) {}
      }
    }
  }

  void _handleProviderResult(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final id = (data['id'] as num?)?.toInt();
      final waiter = id == null ? null : _resultWaiters.remove(id);
      if (waiter == null || waiter.isCompleted) return;
      waiter.complete(data);
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _execute(
    String source,
    String tmdbId,
    String mediaType,
    int? season,
    int? episode,
  ) async {
    await _ready;
    if (_disposed) throw Exception('Provider runtime is closed');
    final id = ++_nextCallId;
    final waiter = Completer<Map<String, dynamic>>();
    _resultWaiters[id] = waiter;
    final args = jsonEncode([
      id,
      base64Encode(utf8.encode(source)),
      tmdbId,
      mediaType,
      season,
      episode,
    ]);
    try {
      await _controller.runJavaScript('window.__kmRunProvider.apply(window, $args);');
      return await waiter.future.timeout(const Duration(seconds: 16));
    } finally {
      _resultWaiters.remove(id);
    }
  }

  Future<List<_KmNuvioProvider>> _loadProviders(String mediaType) async {
    final manifestUrls = await KmNuvioRepositorySettings.loadEnabledUrls();
    final manifests = await Future.wait(manifestUrls.map((url) async {
      try {
        final response = await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
        if (response.statusCode != 200) {
          lastDiagnostics.add('Repositório ${Uri.parse(url).host}: HTTP ${response.statusCode}.');
          return null;
        }
        final data = jsonDecode(response.body);
        if (data is! Map) return null;
        return MapEntry(url, Map<String, dynamic>.from(data));
      } catch (error) {
        lastDiagnostics.add('Manifesto Nuvio: ${error.toString()}');
        return null;
      }
    }));

    int priority(String id) {
      final index = _preferredProviders.indexOf(id);
      return index < 0 ? 999 : index;
    }

    final providers = <_KmNuvioProvider>[];
    final seen = <String>{};
    for (final entry in manifests.whereType<MapEntry<String, Map<String, dynamic>>>()) {
      final base = Uri.parse(entry.key);
      final repository = base.pathSegments.length >= 2
          ? '${base.pathSegments[0]}/${base.pathSegments[1]}'
          : 'Nuvio';
      final scrapers = entry.value['scrapers'];
      if (scrapers is! List) continue;

      final candidates = <_KmNuvioProvider>[];
      for (final raw in scrapers.whereType<Map>()) {
        final enabled = raw['enabled'] != false;
        final id = (raw['id'] ?? '').toString().trim();
        final filename = (raw['filename'] ?? '').toString().trim();
        final types = (raw['supportedTypes'] as List? ?? const [])
            .map((value) => value.toString().toLowerCase()).toSet();
        final languages = (raw['contentLanguage'] as List? ?? const [])
            .map((value) => value.toString().toLowerCase()).toSet();
        final isNewCommunityRepo = repository == 'ptmy53/nuvio-plugins';
        final languageMatches = !isNewCommunityRepo || languages.isEmpty ||
            languages.any((language) => const {'en', 'pt', 'es'}.contains(language));
        if (!enabled || id.isEmpty || filename.isEmpty ||
            !types.contains(mediaType) || !languageMatches) {
          continue;
        }
        candidates.add(_KmNuvioProvider(
          id: id,
          name: (raw['name'] ?? id).toString(),
          scriptUrl: base.resolve(filename),
          repository: repository,
        ));
      }

      candidates.sort((a, b) {
        final byPriority = priority(a.id).compareTo(priority(b.id));
        return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
      });
      for (final provider in candidates.take(4)) {
        if (seen.add('${provider.repository}:${provider.id}')) {
          providers.add(provider);
        }
      }
    }

    providers.sort((a, b) {
      final byPriority = priority(a.id).compareTo(priority(b.id));
      return byPriority != 0 ? byPriority : a.repository.compareTo(b.repository);
    });
    return providers.take(16).toList();
  }

  Future<String?> _loadScript(_KmNuvioProvider provider) async {
    final key = provider.scriptUrl.toString();
    final cached = _scriptCache[key];
    if (cached != null) return cached;
    final response = await _client.get(provider.scriptUrl).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      lastDiagnostics.add('${provider.name}: script HTTP ${response.statusCode}.');
      return null;
    }
    final source = response.body;
    if (RegExp(r'\brequire\s*\(').hasMatch(source)) {
      lastDiagnostics.add('${provider.name}: este plugin depende de módulos Node.js que o executor atual não disponibiliza.');
      return null;
    }
    _scriptCache[key] = source;
    return source;
  }

  Future<List<KmMediaStream>> findStreams({
    required int tmdbId,
    required String mediaType,
    int? seasonNumber,
    int? episodeNumber,
  }) async {
    lastDiagnostics.clear();
    // Nuvio provider manifests use "tv" for episodic content. Stremio keeps
    // its separate "series" protocol value in KmStremioAddonClient.
    final providerMediaType = mediaType == 'series' ? 'tv' : mediaType;
    if (providerMediaType != 'movie' && providerMediaType != 'tv') {
      throw Exception('Tipo de conteúdo Nuvio não suportado.');
    }
    final providers = await _loadProviders(providerMediaType);
    if (providers.isEmpty) {
      if (lastDiagnostics.isEmpty) {
        lastDiagnostics.add('Nenhum fornecedor Nuvio ativo suporta este tipo de conteúdo.');
      }
      throw Exception(lastDiagnostics.take(3).join(' · '));
    }
    final results = <KmMediaStream>[];
    for (var offset = 0; offset < providers.length; offset += 4) {
      final batch = providers.skip(offset).take(4).toList();
      final batchResults = await Future.wait(batch.map((provider) async {
        try {
          final source = await _loadScript(provider);
          if (source == null) return <KmMediaStream>[];
          final payload = await _execute(
            source,
            tmdbId.toString(),
            providerMediaType,
            seasonNumber,
            episodeNumber,
          );
          if (payload['ok'] != true) {
            final reason = (payload['error'] ?? 'Erro ao executar o fornecedor').toString();
            lastDiagnostics.add('${provider.name}: $reason');
            return <KmMediaStream>[];
          }
          final rawStreams = payload['streams'];
          if (rawStreams is! List) {
            lastDiagnostics.add('${provider.name}: resposta sem lista de streams.');
            return <KmMediaStream>[];
          }
          return rawStreams.whereType<Map>().map((raw) {
            final stream = Map<String, dynamic>.from(raw);
            final url = (stream['url'] ?? '').toString().trim();
            if (!(url.startsWith('https://') || url.startsWith('http://')) ||
                url.toLowerCase().startsWith('magnet:') ||
                KmNuvioRules.isCamRelease(
                  '${stream['name'] ?? ''} ${stream['title'] ?? ''} ${stream['quality'] ?? ''}',
                )) {
              return null;
            }
            final qualityText = '${stream['quality'] ?? ''} ${stream['title'] ?? ''} ${stream['name'] ?? ''}';
            final quality = KmNuvioRules.qualityFrom(qualityText);
            final headers = <String, String>{};
            final rawHeaders = stream['headers'] ?? stream['requestHeaders'];
            if (rawHeaders is Map) {
              for (final entry in rawHeaders.entries) {
                final key = entry.key.toString().trim();
                final value = entry.value.toString().trim();
                if (key.isNotEmpty && value.isNotEmpty) headers[key] = value;
              }
            }
            final subtitles = <KmMediaSubtitle>[];
            final rawSubtitles = stream['subtitles'];
            if (rawSubtitles is List) {
              for (final rawSubtitle in rawSubtitles) {
                if (rawSubtitle is String && rawSubtitle.startsWith('http')) {
                  subtitles.add(KmMediaSubtitle(
                    id: rawSubtitle,
                    url: rawSubtitle,
                    language: 'Legenda',
                  ));
                } else if (rawSubtitle is Map) {
                  final subtitle = Map<String, dynamic>.from(rawSubtitle);
                  final subtitleUrl = (subtitle['url'] ?? subtitle['file'] ?? '').toString();
                  if (subtitleUrl.startsWith('http')) {
                    final lang = (subtitle['lang'] ?? subtitle['language'] ?? subtitle['label'] ?? 'Legenda').toString();
                    subtitles.add(KmMediaSubtitle(
                      id: (subtitle['id'] ?? subtitleUrl).toString(),
                      url: subtitleUrl,
                      language: lang,
                      lang: subtitle['lang']?.toString(),
                      format: subtitle['format']?.toString(),
                    ));
                  }
                }
              }
            }
            return KmMediaStream(
              name: (stream['name'] ?? provider.name).toString(),
              title: (stream['title'] ?? provider.name).toString(),
              url: url,
              quality: quality == 'Desconhecida' ? 'Auto' : quality,
              qualityHeight: KmNuvioRules.heightFrom(quality, qualityText),
              addon: provider.name,
              subtitles: subtitles,
              requestHeaders: headers,
            );
          }).whereType<KmMediaStream>().toList();
        } catch (error) {
          lastDiagnostics.add('${provider.name}: ${error.toString()}');
          return <KmMediaStream>[];
        }
      }));
      for (final batchResult in batchResults) {
        results.addAll(batchResult);
      }
    }

    final unique = <String, KmMediaStream>{};
    for (final stream in results) {
      final key = '${stream.url}|${stream.requestHeaders['Referer'] ?? ''}';
      unique.putIfAbsent(key, () => stream);
    }
    final sorted = unique.values.toList();
    if (sorted.isEmpty && lastDiagnostics.isEmpty) {
      lastDiagnostics.add('Os fornecedores responderam, mas não devolveram ligações HTTP/HTTPS diretas compatíveis.');
    }
    sorted.sort((a, b) {
      int rank(KmMediaStream stream) {
        if (stream.qualityHeight == 1080) return 0;
        if (stream.qualityHeight == 720) return 1;
        if (stream.quality == 'Auto') return 2;
        if (stream.qualityHeight != null) return 3;
        return 4;
      }
      final quality = rank(a).compareTo(rank(b));
      if (quality != 0) return quality;
      return a.addon.compareTo(b.addon);
    });
    if (sorted.isEmpty) {
      throw Exception(lastDiagnostics.isEmpty ? 'Os plugins Nuvio não devolveram fontes diretas compatíveis para este título.' : lastDiagnostics.take(3).join(' · '));
    }
    return sorted;
  }

  void dispose() {
    _disposed = true;
    _client.close();
    for (final waiter in _resultWaiters.values) {
      if (!waiter.isCompleted) waiter.completeError(Exception('Provider runtime closed'));
    }
    _resultWaiters.clear();
  }
}
