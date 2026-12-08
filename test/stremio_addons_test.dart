import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:km_app/stremio_addons.dart';
import 'package:km_app/km_media_stream.dart';

class _FakeAddonClient extends http.BaseClient {
  _FakeAddonClient({required this.manifest, required this.streams});

  final Map<String, dynamic> manifest;
  final Map<String, dynamic> streams;
  final List<Uri> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request.url);
    final body = request.url.path.endsWith('/manifest.json')
        ? manifest
        : streams;
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
}

void main() {
  group('KM Stremio addon protocol', () {
    test('loads OpenSubtitles Portuguese subtitles and prioritizes Portugal', () async {
      final fake = _FakeAddonClient(
        manifest: {
          'id': 'community.opensubtitles',
          'name': 'OpenSubtitles',
          'types': ['movie', 'series'],
          'resources': ['subtitles'],
        },
        streams: {
          'subtitles': [
            {
              'id': 'ptbr',
              'url': 'https://subs.example/movie-ptbr.srt',
              'lang': 'pob',
              'langName': 'Portuguese (Brazil)',
              'mimeType': 'application/x-subrip',
            },
            {
              'id': 'ptpt',
              'url': 'https://subs.example/movie-ptpt.srt',
              'lang': 'pt-pt',
              'langName': 'Portuguese (Portugal)',
              'mimeType': 'application/x-subrip',
            },
            {
              'id': 'en',
              'url': 'https://subs.example/movie-en.srt',
              'lang': 'eng',
              'langName': 'English',
            },
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      final result = await client.findPortugueseSubtitles(
        imdbId: 'tt1234567',
        mediaType: 'movie',
      );

      expect(result.map((subtitle) => subtitle.id), ['ptpt', 'ptbr']);
      expect(result.first.isEuropeanPortuguese, isTrue);
      expect(fake.requests.last.path, '/subtitles/movie/tt1234567.json');
      client.dispose();
    });

    test('ships HDHUB before Torrentio as built-in addons', () {
      expect(KmStremioAddonSettings.hdhubManifest,
          startsWith('https://hdhub.thevolecitor.qzz.io/'));
      expect(KmStremioAddonSettings.torrentioManifest,
          'https://torrentio.strem.fun/manifest.json');
    });
    test('excludes UHD streams and orders supported direct qualities', () async {
      final fake = _FakeAddonClient(
        manifest: {
          'id': 'example.legal.addon',
          'name': 'Legal catalogue',
          'types': ['movie', 'series'],
          'resources': ['stream'],
        },
        streams: {
          'streams': [
            {'name': '720p WEB-DL', 'url': 'https://media.example/720.m3u8'},
            {'name': '1080p WEB-DL', 'url': 'https://media.example/1080.m3u8'},
            {'name': '1440p WEB-DL', 'url': 'https://media.example/1440.m3u8'},
            {'name': '4320p 8K WEB-DL', 'url': 'https://media.example/4320.m3u8'},
            {'name': '2160p 4K WEB-DL', 'url': 'https://media.example/2160.m3u8'},
            {'name': 'CAM 1080p', 'url': 'https://media.example/cam.mp4'},
            {'infoHash': 'abc123', 'name': '1080p torrent'},
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      final result = await client.findStreams(
        manifestUrls: ['https://addons.example/manifest.json'],
        mediaType: 'movie',
        imdbId: 'tt1234567',
      );

      expect(result.map((stream) => stream.quality), ['1440p', '1080p', '720p']);
      expect(result.map((stream) => stream.url), [
        'https://media.example/1440.m3u8',
        'https://media.example/1080.m3u8',
        'https://media.example/720.m3u8',
      ]);
      client.dispose();
    });

    test('ranks torrentio streams by seeders and original audio language', () async {
      final fake = _FakeAddonClient(
        manifest: {
          'id': 'com.torrentio.stremio',
          'name': 'Torrentio',
          'types': ['movie'],
          'resources': ['stream'],
        },
        streams: {
          'streams': [
            {
              'name': 'Torrentio',
              'title': '1080p WEB-DL',
              'infoHash': '1111111111111111111111111111111111111111',
              'fileIdx': 0,
              'seeders': 350,
              'audioLanguage': 'English',
            },
            {
              'name': 'Torrentio',
              'title': '1080p WEB-DL',
              'infoHash': '2222222222222222222222222222222222222222',
              'fileIdx': 0,
              'seeders': 40,
              'audioLanguage': 'French',
            },
            {
              'name': 'Torrentio',
              'title': '1080p WEB-DL',
              'infoHash': '3333333333333333333333333333333333333333',
              'fileIdx': 0,
              'seeders': 120,
              'audioLanguage': 'English',
            },
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      final result = await client.findStreams(
        manifestUrls: ['https://addons.example/manifest.json'],
        mediaType: 'movie',
        imdbId: 'tt1234567',
        preferredAudioLanguage: 'en',
      );
      expect(result.map((s) => s.seedCount), [350, 120, 40]);
      expect(result.map((s) => s.originalAudio), [true, true, false]);
      client.dispose();
    });

    test('uses the exact season and episode and preserves addon token', () async {
      final fake = _FakeAddonClient(
        manifest: {
          'id': 'example.series.addon',
          'name': 'Series catalogue',
          'types': ['series'],
          'resources': [{'name': 'stream'}],
        },
        streams: {
          'streams': [
            {'name': '1080p', 'url': 'https://media.example/episode.m3u8'},
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      await client.findStreams(
        manifestUrls: ['https://addons.example/manifest.json?token=private'],
        mediaType: 'series',
        imdbId: 'tt7654321',
        seasonNumber: 2,
        episodeNumber: 3,
      );

      final streamRequest = fake.requests.last;
      expect(streamRequest.path, '/stream/series/tt7654321:2:3.json');
      expect(streamRequest.queryParameters['token'], 'private');
      client.dispose();
    });

    test('accepts direct, infoHash and magnet Torrentio sources', () async {
      final fake = _FakeAddonClient(
        manifest: {
          'id': 'com.torrentio.stremio',
          'name': 'Torrentio',
          'types': ['movie', 'series'],
          'resources': ['stream'],
        },
        streams: {
          'streams': [
            {
              'name': 'Torrentio',
              'title': '1080p WEB-DL',
              'infoHash': 'abcdef123456',
              'url': 'https://debrid.example/video-1080.mp4',
            },
            {
              'name': 'Torrentio',
              'title': '720p WEB-DL',
              'infoHash': '1234567890abcdef1234567890abcdef12345678',
              'fileIdx': 0,
            },
            {
              'name': 'Torrentio',
              'title': 'Magnet only 1080p',
              'url': 'magnet:?xt=urn:btih:abcdef1234567890abcdef1234567890abcdef12',
            },
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      final result = await client.findStreams(
        manifestUrls: ['https://addons.example/torrentio-sources/manifest.json'],
        mediaType: 'movie',
        imdbId: 'tt1234567',
      );

      expect(result, hasLength(3));
      expect(result.any((stream) =>
          stream.url == 'https://debrid.example/video-1080.mp4'), isTrue);
      expect(result.any((stream) =>
          stream.isTorrent && stream.fileIndex == 0 &&
          stream.infoHash == '1234567890abcdef1234567890abcdef12345678'), isTrue);
      expect(result.any((stream) =>
          stream.isTorrent && stream.torrentUri!.startsWith('magnet:')), isTrue);
      expect(fake.requests, hasLength(2));
      client.dispose();
    });
  });

  group('KM media stream rules', () {
    test('rejects CAM and equivalent cinema recordings', () {
      for (final release in [
        'Movie 2026 CAM 1080p',
        'Movie.HDCAM.x264',
        'Movie.CAMRip',
        'Movie.TS',
        'Movie TeleSync',
        'Movie HD-CAM',
      ]) {
        expect(KmMediaRules.isCamRelease(release), isTrue,
            reason: release);
      }
    });

    test('does not reject normal digital releases', () {
      for (final release in [
        'Movie 1080p WEB-DL',
        'Movie BluRay 720p',
        'Movie WEBRip 1080p',
      ]) {
        expect(KmMediaRules.isCamRelease(release), isFalse,
            reason: release);
      }
    });

    test('extracts seed counts and ranks original audio and stronger swarms first', () {
      expect(KmMediaRules.seedCountFrom(125, ''), 125);
      expect(KmMediaRules.seedCountFrom(null, 'Torrentio 👤 87'), 87);
      const originalLowSeeds = KmMediaStream(
        name: 'Torrentio', title: '1080p WEB-DL', url: null,
        torrentUri: 'magnet:?xt=urn:btih:aaa', quality: '1080p',
        qualityHeight: 1080, addon: 'Torrentio', seedCount: 12,
        originalAudio: true,
      );
      const dubbedHighSeeds = KmMediaStream(
        name: 'Torrentio', title: '4K DUB', url: null,
        torrentUri: 'magnet:?xt=urn:btih:bbb', quality: '4K',
        qualityHeight: 2160, addon: 'Torrentio', seedCount: 250,
      );
      const originalHighSeeds = KmMediaStream(
        name: 'Torrentio', title: '4K Original Audio', url: null,
        torrentUri: 'magnet:?xt=urn:btih:ccc', quality: '4K',
        qualityHeight: 2160, addon: 'Torrentio', seedCount: 250,
        originalAudio: true,
      );
      final ordered = [dubbedHighSeeds, originalLowSeeds, originalHighSeeds]
        ..sort(KmMediaRules.compareStreamsForPlayback);
      expect(ordered, [originalHighSeeds, originalLowSeeds, dubbedHighSeeds]);
    });

    test('prefers quality before torrent seed count when original audio matches', () {
      const highQualityDirect = KmMediaStream(
        name: 'MediaFusion', title: '1080p WEB-DL', url: 'https://media.example/movie.m3u8',
        quality: '1080p', qualityHeight: 1080, addon: 'MediaFusion',
        originalAudio: true,
      );
      const lowerQualityTorrent = KmMediaStream(
        name: 'Torrentio', title: '720p WEB-DL', url: null,
        torrentUri: 'magnet:?xt=urn:btih:quality-test',
        quality: '720p', qualityHeight: 720, addon: 'Torrentio',
        seedCount: 900, originalAudio: true,
      );
      const equalQualityTorrent = KmMediaStream(
        name: 'HDHUB', title: '1080p WEB-DL', url: null,
        torrentUri: 'magnet:?xt=urn:btih:seed-test',
        quality: '1080p', qualityHeight: 1080, addon: 'HDHUB',
        seedCount: 20, originalAudio: true,
      );
      final ordered = [lowerQualityTorrent, equalQualityTorrent, highQualityDirect]
        ..sort(KmMediaRules.compareStreamsForPlayback);
      expect(ordered, [equalQualityTorrent, highQualityDirect, lowerQualityTorrent]);
    });

    test('recognizes 8K, 4K, 1440p, 1080p and 720p quality', () {
      expect(KmMediaRules.qualityFrom('WEB-DL 8K 4320p'), '8K');
      expect(KmMediaRules.qualityFrom('WEB-DL 4K 2160p'), '4K');
      expect(KmMediaRules.qualityFrom('WEB-DL 1440p'), '1440p');
      expect(KmMediaRules.qualityFrom('WEB-DL 1080p'), '1080p');
      expect(KmMediaRules.qualityFrom('WEB-DL 720p'), '720p');
      expect(KmMediaRules.heightFrom('8K', '4320p'), 4320);
      expect(KmMediaRules.heightFrom('4K', '2160p'), 2160);
      expect(KmMediaRules.heightFrom('1440p', 'QHD'), 1440);
      expect(KmMediaRules.heightFrom('1080p', 'WEB-DL'), 1080);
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

    test('distinguishes direct HTTP(S) and torrent streams', () {
      const direct = KmMediaStream(
        name: 'Direct',
        title: '1080p WEB-DL',
        url: 'https://example.com/movie.m3u8',
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Stremio',
      );
      const magnet = KmMediaStream(
        name: 'Magnet',
        title: '1080p WEB-DL',
        url: null,
        torrentUri: 'magnet:?xt=urn:btih:abcdef',
        fileIndex: 0,
        quality: '1080p',
        qualityHeight: 1080,
        addon: 'Stremio',
      );
      expect(direct.isDirectHttp, isTrue);
      expect(direct.isTorrent, isFalse);
      expect(magnet.isDirectHttp, isFalse);
      expect(magnet.isTorrent, isTrue);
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
      final sorted = KmMediaRules.prioritizePortuguese(
        [english, ptBr, ptPt],
      );
      expect(sorted.map((s) => s.id), ['ptpt', 'ptbr', 'en']);
    });
  });
}
