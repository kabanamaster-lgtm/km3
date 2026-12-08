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
    this.torrentUri,
    this.infoHash,
    this.fileIndex,
    this.seedCount,
    this.originalAudio = false,
  });

  final String name;
  final String title;
  final String? url;
  final String quality;
  final int? qualityHeight;
  final String addon;
  final List<KmMediaSubtitle> subtitles;
  final Map<String, String> requestHeaders;
  final String? torrentUri;
  final String? infoHash;
  final int? fileIndex;
  final int? seedCount;
  final bool originalAudio;

  bool get isTorrent => torrentUri?.isNotEmpty == true;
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

  bool get isPortuguese => language.toLowerCase().contains('portugu') ||
      const {'por', 'pt', 'pt-pt', 'pt-br', 'pob'}.contains(lang?.toLowerCase());
  bool get isBrazilianPortuguese {
    final value = '${language.toLowerCase()} ${lang ?? ''}'.toLowerCase();
    return value.contains('brazil') || value.contains('brasil') ||
        value.contains('pt-br') || value.contains('pob');
  }

  bool get isEuropeanPortuguese {
    if (isBrazilianPortuguese) return false;
    final value = '${language.toLowerCase()} ${lang ?? ''}'.toLowerCase();
    return value.contains('portugal') || value.contains('pt-pt') ||
        lang?.toLowerCase() == 'pt-pt';
  }
}

class KmMediaRules {
  static final RegExp _cam = RegExp(
    r'\b(cam|ts|hdcam|camrip|cam[- .]?rip|hd[- .]?cam|telesync|telecine|xbet|workprint)\b',
    caseSensitive: false,
  );

  static bool isCamRelease(String value) => _cam.hasMatch(value);

  static String qualityFrom(String value) {
    final text = value.toLowerCase();
    if (RegExp(r'\b(4320p|8k)\b').hasMatch(text)) return '8K';
    if (RegExp(r'\b(2160p|4k|uhd)\b').hasMatch(text)) return '4K';
    if (RegExp(r'\b(1440p|2k|qhd)\b').hasMatch(text)) return '1440p';
    if (RegExp(r'\b1080[pi]?\b').hasMatch(text)) return '1080p';
    if (RegExp(r'\b720[pi]?\b').hasMatch(text)) return '720p';
    if (RegExp(r'\b(576[pi]?|480[pi]?)\b').hasMatch(text)) return 'SD';
    if (text.contains('auto') || text.contains('adaptive') || text.contains('hls')) return 'Auto';
    return 'Desconhecida';
  }

  static int? seedCountFrom(dynamic rawValue, String label) {
    if (rawValue is num) return rawValue.toInt().clamp(0, 10000000).toInt();
    final raw = rawValue?.toString().trim() ?? '';
    final direct = int.tryParse(raw.replaceAll(',', ''));
    if (direct != null) return direct.clamp(0, 10000000).toInt();
    final match = RegExp(
      r'(?:👤|🌱|\bseed(?:ers?)?\b)\s*[:=]?\s*(\d{1,8})',
      caseSensitive: false,
    ).firstMatch(label);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static int compareStreamsForPlayback(KmMediaStream a, KmMediaStream b) {
    // Preserve original audio and quality, then prefer direct HTTP playback
    // because it normally starts faster than waiting for torrent metadata and
    // the initial piece window. Swarm health ranks torrent candidates below.
    final original = (b.originalAudio ? 1 : 0).compareTo(a.originalAudio ? 1 : 0);
    if (original != 0) return original;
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
    final quality = qualityRank(a).compareTo(qualityRank(b));
    if (quality != 0) return quality;
    final direct = (a.isDirectHttp ? 0 : 1).compareTo(b.isDirectHttp ? 0 : 1);
    if (direct != 0) return direct;
    final seeds = (b.seedCount ?? -1).compareTo(a.seedCount ?? -1);
    if (seeds != 0) return seeds;
    return 0;
  }

  static int? heightFrom(String quality, String value) {
    final text = '$quality $value'.toLowerCase();
    if (RegExp(r'\b(4320p|8k)\b').hasMatch(text)) return 4320;
    if (RegExp(r'\b(2160p|4k|uhd)\b').hasMatch(text)) return 2160;
    if (RegExp(r'\b(1440p|2k|qhd)\b').hasMatch(text)) return 1440;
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
          : s.isPortuguese && !s.isBrazilianPortuguese
              ? 1
              : s.isBrazilianPortuguese
                  ? 2
                  : 3;
      return rank(a).compareTo(rank(b));
    });
    return result;
  }
}
