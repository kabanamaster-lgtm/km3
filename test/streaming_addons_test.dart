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

    test('does not classify Brazilian Portuguese as European Portuguese', () {
      const ptBr = KmAddonSubtitle(
        id: 'ptbr',
        url: 'https://example.com/ptbr.srt',
        language: 'Portuguese (Brazil)',
        lang: 'pob',
      );
      expect(ptBr.isBrazilianPortuguese, isTrue);
      expect(ptBr.isEuropeanPortuguese, isFalse);
    });

    test('builds a magnet URI from a Torrentio info hash and trackers', () {
      const torrent = KmAddonStream(
        name: 'Torrentio',
        title: 'Film 1080p WEB-DL',
        url: null,
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Torrentio',
        infoHash: '0123456789abcdef0123456789abcdef01234567',
        sources: ['tracker:udp://tracker.example:80/announce'],
      );
      expect(torrent.needsTorrentEngine, isTrue);
      expect(torrent.torrentUri, contains('xt=urn:btih:0123456789abcdef0123456789abcdef01234567'));
      expect(torrent.torrentUri, contains('tr=udp'));
    });

    test('recognizes direct HTTP and magnet sources separately', () {
      const direct = KmAddonStream(
        name: 'Direct',
        title: '1080p WEB-DL',
        url: 'https://example.com/movie.m3u8',
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Test',
      );
      const magnet = KmAddonStream(
        name: 'Torrent',
        title: '1080p WEB-DL',
        url: 'magnet:?xt=urn:btih:abcdef',
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Test',
      );
      expect(direct.isDirectHttp, isTrue);
      expect(direct.needsTorrentEngine, isFalse);
      expect(magnet.isDirectHttp, isFalse);
      expect(magnet.needsTorrentEngine, isTrue);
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
