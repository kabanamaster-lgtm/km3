import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/streaming_addons.dart';

void main() {
  group('KM streaming release rules', () {
    test('rejects CAM and equivalent cinema recordings', () {
      for (final release in [
        'Movie 2026 CAM 1080p',
        'Movie.HDCAM.x264',
        'Movie.CAMRip',
        'Movie.TS',
        'Movie TeleSync',
        'Movie HD-CAM',
      ]) {
        expect(KmStreamingRules.isCamRelease(release), isTrue,
            reason: release);
      }
    });

    test('does not reject normal digital releases', () {
      for (final release in [
        'Movie 1080p WEB-DL',
        'Movie BluRay 720p',
        'Movie WEBRip 1080p',
      ]) {
        expect(KmStreamingRules.isCamRelease(release), isFalse,
            reason: release);
      }
    });

    test('recognizes quality and identifies 4K above the app limit', () {
      expect(KmStreamingRules.qualityFrom('WEB-DL 1080p'), '1080p');
      expect(KmStreamingRules.heightFrom('4K', '2160p'), 2160);
      expect(KmStreamingRules.heightFrom('1080p', 'WEB-DL'), 1080);
    });

    test('prioritizes Portuguese from Portugal before Brazil', () {
      const ptPt = KmAddonSubtitle(
        id: 'ptpt', url: 'https://example.com/ptpt.vtt',
        language: 'Portuguese (Portugal)', lang: 'pt-pt',
      );
      const ptBr = KmAddonSubtitle(
        id: 'ptbr', url: 'https://example.com/ptbr.srt',
        language: 'Portuguese (Brazil)', lang: 'pt-br',
      );
      const english = KmAddonSubtitle(
        id: 'en', url: 'https://example.com/en.srt',
        language: 'English', lang: 'eng',
      );
      final sorted = KmStreamingRules.prioritizePortuguese(
        [english, ptBr, ptPt],
      );
      expect(sorted.map((s) => s.id), ['ptpt', 'ptbr', 'en']);
    });
  });
}
