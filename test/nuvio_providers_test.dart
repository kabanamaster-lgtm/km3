import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:km_app/stremio_addons.dart';
import 'package:km_app/nuvio_providers.dart';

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
    test('keeps all direct streams and prioritizes 1080p before 720p', () async {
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

      expect(result.map((stream) => stream.quality), ['1080p', '720p']);
      expect(result.map((stream) => stream.url), [
        'https://media.example/1080.m3u8',
        'https://media.example/720.m3u8',
      ]);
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

    test('accepts Torrentio direct debrid URLs and ignores magnet-only results', () async {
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
              'infoHash': '123456abcdef',
              'fileIdx': 0,
            },
            {
              'name': 'Torrentio',
              'title': 'Magnet only 1080p',
              'url': 'magnet:?xt=urn:btih:abcdef123456',
            },
          ],
        },
      );
      final client = KmStremioAddonClient(client: fake);
      final result = await client.findStreams(
        manifestUrls: ['https://addons.example/manifest.json'],
        mediaType: 'movie',
        imdbId: 'tt1234567',
      );

      expect(result, hasLength(1));
      expect(result.single.url, 'https://debrid.example/video-1080.mp4');
      expect(result.single.qualityHeight, 1080);
      expect(fake.requests, hasLength(2));
      client.dispose();
    });
  });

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
