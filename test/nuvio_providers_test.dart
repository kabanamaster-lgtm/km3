import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/nuvio_providers.dart';

void main() {
  group('KM direct streaming rules', () {
    test('rejects CAM and equivalent cinema recordings', () {
      for (final release in [
        'Movie 2026 CAM 1080p',
        'Movie.HDCAM.x264',
        'Movie.CAMRip',
        'Movie.TS',
        'Movie TeleSync',
        'Movie HD-CAM',
      ]) {
        expect(KmNuvioRules.isCamRelease(release), isTrue,
            reason: release);
      }
    });

    test('does not reject normal digital releases', () {
      for (final release in [
        'Movie 1080p WEB-DL',
        'Movie BluRay 720p',
        'Movie WEBRip 1080p',
      ]) {
        expect(KmNuvioRules.isCamRelease(release), isFalse,
            reason: release);
      }
    });

    test('recognizes 1080p and 4K quality', () {
      expect(KmNuvioRules.qualityFrom('WEB-DL 1080p'), '1080p');
      expect(KmNuvioRules.heightFrom('4K', '2160p'), 2160);
      expect(KmNuvioRules.heightFrom('1080p', 'WEB-DL'), 1080);
    });

    test('does not classify Brazilian Portuguese as European Portuguese', () {
      const ptBr = KmMediaSubtitle(
        id: 'ptbr',
        url: 'https://example.com/ptbr.srt',
        language: 'Portuguese (Brazil)',
        lang: 'pob',
      );
      expect(ptBr.isBrazilianPortuguese, isTrue);
      expect(ptBr.isEuropeanPortuguese, isFalse);
    });

    test('accepts only direct HTTP(S) sources and rejects magnet links', () {
      const direct = KmMediaStream(
        name: 'Direct',
        title: '1080p WEB-DL',
        url: 'https://example.com/movie.m3u8',
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Nuvio',
      );
      const magnet = KmMediaStream(
        name: 'Magnet',
        title: '1080p WEB-DL',
        url: 'magnet:?xt=urn:btih:abcdef',
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Nuvio',
      );
      expect(direct.isDirectHttp, isTrue);
      expect(magnet.isDirectHttp, isFalse);
    });

    test('prioritizes Portuguese from Portugal before Brazil', () {
      const ptPt = KmMediaSubtitle(
        id: 'ptpt', url: 'https://example.com/ptpt.vtt',
        language: 'Portuguese (Portugal)', lang: 'pt-pt',
      );
      const ptBr = KmMediaSubtitle(
        id: 'ptbr', url: 'https://example.com/ptbr.srt',
        language: 'Portuguese (Brazil)', lang: 'pt-br',
      );
      const english = KmMediaSubtitle(
        id: 'en', url: 'https://example.com/en.srt',
        language: 'English', lang: 'eng',
      );
      final sorted = KmNuvioRules.prioritizePortuguese(
        [english, ptBr, ptPt],
      );
      expect(sorted.map((s) => s.id), ['ptpt', 'ptbr', 'en']);
    });
  });
}
