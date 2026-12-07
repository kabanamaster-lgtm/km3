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
