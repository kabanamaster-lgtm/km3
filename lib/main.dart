import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:xml/xml.dart';

const Color kBluePrimary = Color(0xFFE50935);
const Color kBlueSoft = Color(0xFFFF526B);
const Color kBlueDeep = Color(0xFF760018);
const Color kAmoledBlack = Color(0xFF000000);
const Color kCardDark = Color(0xFF101010);
const Color kGlassPill = Color(0xCC171014);
const String kSubscribeUrl =
    'https://www.youtube.com/@kmmusichits?sub_confirmation=1';

enum KMCollectionType { playlist, artist, album }

class _LyricLine {
 final String text;
 final double timeSeconds;
 const _LyricLine(this.text,this.timeSeconds);
}

class KMTrack {
  final String title;
  final String artist;
  final String coverUrl;
  final bool isShort;
  final String category;
  String? youtubeVideoId;

  KMTrack({
    required this.title,
    required this.artist,
    required this.coverUrl,
    required this.isShort,
    this.category = 'Chart',
    this.youtubeVideoId,
  });

  String get favKey =>
      '${title.toLowerCase().trim()}__${artist.toLowerCase().trim()}';

  Map<String, dynamic> toJson() => {
        'title': title,
        'artist': artist,
        'coverUrl': coverUrl,
        'isShort': isShort,
        'category': category,
        'youtubeVideoId': youtubeVideoId,
      };

  factory KMTrack.fromJson(Map j) => KMTrack(
        title: (j['title'] ?? '').toString(),
        artist: (j['artist'] ?? '').toString(),
        coverUrl: (j['coverUrl'] ?? '').toString(),
        isShort: j['isShort'] == true,
        category: (j['category'] ?? 'Chart').toString(),
        youtubeVideoId: j['youtubeVideoId']?.toString(),
      );
}

class KMCollectionItem {
  final String id;
  final String title;
  final String subtitle;
  final String coverUrl;
  final KMCollectionType type;
  final String? tracklistUrl;

  KMCollectionItem({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.coverUrl,
    required this.type,
    this.tracklistUrl,
  });

  String get favKey =>
      '${type.name}__${id.trim()}__${title.toLowerCase().trim()}';

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'coverUrl': coverUrl,
        'type': type.name,
        'tracklistUrl': tracklistUrl,
      };

  factory KMCollectionItem.fromJson(Map j) {
    final raw = (j['type'] ?? 'playlist').toString();
    final t = KMCollectionType.values.firstWhere(
      (x) => x.name == raw,
      orElse: () => KMCollectionType.playlist,
    );
    return KMCollectionItem(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      coverUrl: (j['coverUrl'] ?? '').toString(),
      type: t,
      tracklistUrl: j['tracklistUrl']?.toString(),
    );
  }
}

class KMTopicBlock {
  final String id;
  final String name;
  final List<KMTrack> tracks;
  final List<KMCollectionItem> collections;

  KMTopicBlock({
    required this.id,
    required this.name,
    required this.tracks,
    required this.collections,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'tracks': tracks.map((e) => e.toJson()).toList(),
        'collections': collections.map((e) => e.toJson()).toList(),
      };

  factory KMTopicBlock.fromJson(Map j) => KMTopicBlock(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '').toString(),
        tracks: ((j['tracks'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTrack.fromJson(e))
            .toList(),
        collections: ((j['collections'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList(),
      );
}

class _Cache {
  static Map<String, dynamic> _mem = {};
  static Future<void> _ioQueue = Future.value();

  Future<File?> _file() async {
    try {
      final root = await getApplicationSupportDirectory();
      final d = Directory('${root.path}/km_cache');
      if (!await d.exists()) await d.create(recursive: true);
      return File('${d.path}/store.json');
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> read() async {
    if (_mem.isNotEmpty) {
      return Map<String, dynamic>.from(_mem);
    }
    try {
      final f = await _file();
      if (f != null && await f.exists()) {
        final txt = await f.readAsString();
        if (txt.trim().isNotEmpty) {
          final dec = json.decode(txt);
          if (dec is Map) {
            _mem = Map<String, dynamic>.from(dec);
            return Map<String, dynamic>.from(_mem);
          }
        }
      }
    } catch (_) {}
    return Map<String, dynamic>.from(_mem);
  }

  Future<void> write(Map<String, dynamic> patch) {
    _mem.addAll(patch);
    final snapshot = Map<String, dynamic>.from(_mem);
    _ioQueue = _ioQueue.then((_) async {
      try {
        final f = await _file();
        if (f != null) {
          await f.writeAsString(json.encode(snapshot), flush: true);
        }
      } catch (_) {}
    });
    return _ioQueue;
  }
}

List<Color> _mediaPalette(String seed) {
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7fffffff;
  }
  final hue = (hash % 360).toDouble();
  final primary = HSLColor.fromAHSL(1, hue, 0.66, 0.54).toColor();
  final deep = HSLColor.fromAHSL(1, (hue + 18) % 360, 0.72, 0.22).toColor();
  final shadow = HSLColor.fromAHSL(1, hue, 0.62, 0.105).toColor();
  return [primary, deep, shadow];
}

List<Color> _bluePalette(String seed) {
  // Identidade KM: preto profundo com variações discretas de vermelho.
  const list = [
    [Color(0xFFE50935), Color(0xFF690018), Color(0xFF090306)],
    [Color(0xFFFF334F), Color(0xFF8A1028), Color(0xFF080204)],
    [Color(0xFFB90D2B), Color(0xFF4A0718), Color(0xFF050203)],
    [Color(0xFFFF526B), Color(0xFF5C0018), Color(0xFF080304)],
  ];
  if (seed.trim().isEmpty) return list.first;
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return list[h % list.length];
}

class _AudioWaveBars extends StatelessWidget {
  final Animation<double> anim;
  final bool playing;
  final int bars;
  final double height;

  const _AudioWaveBars({
    required this.anim,
    required this.playing,
    this.bars = 5,
    this.height = 18,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: anim,
      builder: (_, __) {
        final phase = anim.value * 2 * math.pi * 3;
        return SizedBox(
          height: height,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(bars, (i) {
              final factor = playing
                  ? (0.32 + 0.68 * ((math.sin(phase + i * 0.9) + 1) / 2))
                  : 0.25;
              return Container(
                width: 3,
                height: (height * factor).clamp(4.0, height),
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [kBlueDeep, kBluePrimary, kBlueSoft],
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),
        );
      },
    );
  }
}

Widget _logoBadge({double size = 42}) {
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: kAmoledBlack,
      border: Border.all(color: kBlueSoft.withOpacity(0.75), width: 1.5),
      boxShadow: [
        BoxShadow(
          color: kBluePrimary.withOpacity(0.35),
          blurRadius: 12,
        ),
      ],
    ),
    child: Center(
      child: ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          colors: [Colors.white, Color(0xFFD9F3FF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(bounds),
        child: Text(
          'KM',
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.38,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.5,
            shadows: [
              Shadow(
                color: kBluePrimary.withOpacity(0.85),
                blurRadius: 8,
                offset: Offset.zero,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _AmoledBlueBg extends StatelessWidget {
  final List<Color> colors;
  final Animation<double> anim;
  final Widget child;
  const _AmoledBlueBg(
      {required this.colors, required this.anim, required this.child});

  @override
  Widget build(BuildContext context) {
    final c1 = colors.isNotEmpty ? colors[0] : kBluePrimary;
    final c2 = colors.length > 1 ? colors[1] : kBlueDeep;
    final c3 = colors.length > 2 ? colors[2] : const Color(0xFF041326);
    return AnimatedBuilder(
      animation: anim,
      builder: (_, __) {
        final a = anim.value * 2 * math.pi;
        return Container(
          color: kAmoledBlack,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 950),
                  curve: Curves.easeInOutCubic,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        c1.withOpacity(0.34),
                        c2.withOpacity(0.24),
                        c3.withOpacity(0.82),
                        kAmoledBlack,
                      ],
                      stops: const [0.0, 0.30, 0.68, 1.0],
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: Align(
                    alignment: Alignment(
                        0.45 * math.cos(a), -0.55 + 0.25 * math.sin(a)),
                    child: Container(
                      width: 500,
                      height: 500,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                            colors: [c1.withOpacity(0.24), Colors.transparent]),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: Align(
                    alignment: Alignment(
                        -0.45 * math.sin(a * 0.8), 0.25 * math.cos(a * 0.8)),
                    child: Container(
                      width: 520,
                      height: 520,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                            colors: [c2.withOpacity(0.26), Colors.transparent]),
                      ),
                    ),
                  ),
                ),
              ),
              child,
            ],
          ),
        );
      },
    );
  }
}

class _VideoGlowPainter extends CustomPainter {
  final Animation<double> animation;
  final Color accent;

  _VideoGlowPainter({required this.animation, required this.accent})
      : super(repaint: animation);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Offset.zero & size;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
        rect.deflate(2.5),
        const Radius.circular(17),
      ));
    final shader = SweepGradient(
      transform: GradientRotation(animation.value * math.pi * 2),
      colors: [
        Colors.transparent,
        accent.withOpacity(0.08),
        Colors.white.withOpacity(0.92),
        accent.withOpacity(0.72),
        Colors.transparent,
      ],
      stops: const [0.0, 0.34, 0.43, 0.52, 1.0],
    ).createShader(rect);

    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..shader = shader
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);
    canvas.drawPath(path, glow);

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..shader = shader;
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(covariant _VideoGlowPainter oldDelegate) =>
      oldDelegate.animation != animation || oldDelegate.accent != accent;
}

class _CardBtn extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final bool active;
  final double radius;
  final bool autofocus;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;

  const _CardBtn({
    required this.child,
    required this.onTap,
    this.active = false,
    this.radius = 16,
    this.autofocus = false,
    this.onFocusChange,
    this.focusNode,
  });

  @override
  State<_CardBtn> createState() => _CardBtnState();
}

class _CardBtnState extends State<_CardBtn> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      onFocusChange: (f) {
        setState(() => _focus = f);
        widget.onFocusChange?.call(f);
        if (f && mounted) {
          Scrollable.ensureVisible(context,
              duration: const Duration(milliseconds: 140), alignment: 0.35);
        }
      },
      canRequestFocus: true,
      skipTraversal: false,
      onKeyEvent: (_, ev) {
        // Android TV remotes report OK differently across manufacturers.
        if (ev is KeyDownEvent &&
            (ev.logicalKey == LogicalKeyboardKey.select ||
                ev.logicalKey == LogicalKeyboardKey.enter ||
                ev.logicalKey == LogicalKeyboardKey.numpadEnter ||
                ev.logicalKey == LogicalKeyboardKey.gameButtonA ||
                ev.logicalKey == LogicalKeyboardKey.space)) {
          widget.onTap();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            border: Border.all(
              color: _focus
                  ? kBlueSoft.withOpacity(0.85)
                  : (widget.active
                      ? kBluePrimary
                      : kBlueSoft.withOpacity(0.2)),
              width: _focus ? 1.8 : (widget.active ? 1.8 : 1.0),
            ),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

Widget _heart(bool fav, VoidCallback onTap, {double size = 20}) => _CardBtn(
      radius: 20,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
            color: kAmoledBlack.withOpacity(0.65), shape: BoxShape.circle),
        child: Icon(
          fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          size: size,
          color: fav ? kBluePrimary : Colors.white70,
        ),
      ),
    );

Widget _tvExitBtn(VoidCallback onTap) => _CardBtn(
      radius: 22,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: kCardDark,
          borderRadius: BorderRadius.circular(22),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.power_settings_new_rounded,
                color: kBlueSoft, size: 16),
            SizedBox(width: 5),
            Text('Sair',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const KMApp());
}

class KMApp extends StatelessWidget {
  const KMApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KM',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: kAmoledBlack,
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          secondary: kBluePrimary,
          surface: kCardDark,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  static const _ytKey = String.fromEnvironment('YT_KEY');
  static const MethodChannel _newPipeChannel = MethodChannel('km.newpipe/extractor');
  static const MethodChannel _playerEventsChannel = MethodChannel('km.player/events');
  static const _batch = 8;
  // LRCLIB fornece letras sincronizadas sem chave de API.

  // Charts carregados dos endpoints oficiais /chart da API pública Deezer.
  // O ID 174 identifica Portugal na API do Deezer.

  // Aba Início: playlists do YouTube Music por pesquisa
  static const _homeSections = [
    {'id': 'new', 'name': 'Novos Lançamentos', 'q': 'new releases US United States'},
    {'id': 'pop', 'name': 'Êxitos Pop', 'q': 'US pop hits United States'},
    {'id': '80s', 'name': 'Anos 80', 'q': '80s hits US United States'},
    {'id': '90s', 'name': 'Anos 90', 'q': '90s hits US United States'},
  ];

  final yt.YoutubeExplode _yt = yt.YoutubeExplode();
  final _cache = _Cache();
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _searchAlbumResultFocus = FocusNode(debugLabel: 'Primeiro álbum da pesquisa');
  final _searchTrackResultFocus = FocusNode(debugLabel: 'Primeira música da pesquisa');
  final _favAlbumFocus = FocusNode(debugLabel: 'Primeiro álbum favorito');
  final _videoFocusNode = FocusNode(debugLabel: 'Vídeo do player');
  final _playerControlsFocusNode = FocusNode(debugLabel: 'Controlos do vídeo');
  final _scrollCtrl = ScrollController();
  bool _focusSearchResultsWhenReady = false;
  int _searchRequestId = 0;
  late final AnimationController _anim;
  Timer? _searchTimer;
  Timer? _spotlightTimer;
  final PageController _spotlightController = PageController();
  final Map<String, String> _idCache = {};
  // Vídeo oficial resolvido separadamente para que a pesquisa nunca atrase o áudio.
  final Map<String, String> _officialVideoIdCache = {};
  final Map<String, String> _streamCache = {};
  final Map<String, DateTime> _streamCacheAt = {};
  final Map<String, Future<String?>> _streamResolveJobs = {};
  final List<KMTrack> _heardTracks = [];
  final List<String> _searchHistory = [];
  final List<_LyricLine> _syncedLyrics = [];
  Timer? _lyricsTicker;
  Timer? _bufferingRecoveryTimer;
  bool _bufferRecoveryUsed = false;
  bool _bufferRecoveryRunning = false;
  bool _lyricsEnabled = false;
  bool _lyricsLoading = false;
  String? _lyricsError;
  int _activeLyricIndex = -1;

  List<KMTrack> _allShorts = [];
  List<KMTrack> _shorts = [];
  List<KMTrack> _trendingTracks = [];
  List<KMTrack> _portugalTracks = [];
  List<KMTrack> _worldTracks = [];
  List<KMCollectionItem> _portugalArtists = [];
  List<KMCollectionItem> _worldArtists = [];
  List<KMCollectionItem> _portugalAlbums = [];
  List<KMCollectionItem> _worldAlbums = [];
  List<KMCollectionItem> _portugalPlaylists = [];
  List<KMCollectionItem> _worldPlaylists = [];
  List<KMCollectionItem> _newReleaseAlbums = [];
  List<KMCollectionItem> _featuredPlaylists = [];
  List<KMCollectionItem> _featuredArtists = [];
  List<KMCollectionItem> _featuredAlbums = [];
  KMCollectionItem? _spotlightPlaylist;
  List<KMTrack> _spotlightTracks = [];
  List<KMTopicBlock> _blocks = [];
  List<KMTopicBlock> _homeBlocks = [];
  List<KMTopicBlock> _explorePlaylistSections = [];
  List<KMCollectionItem> _homeAlbums = [];
  List<KMTrack> _newReleaseVideos = [];
  List<KMTrack> _searchTracks = [];
  List<KMCollectionItem> _searchAlbums = [];
  String _paletteCoverUrl = '';
  List<Color>? _coverPalette;

  final List<KMTrack> _favTracks = [];
  final List<KMCollectionItem> _favAlbums = [];

  List<KMTrack> _queue = [];
  KMCollectionItem? _activeCollection;
  int _qIdx = -1;
  String _qTitle = '';
  int _playSeq = 0;
  final ScrollController _relatedTracksScroll = ScrollController();
  bool _queueShuffled = false;
  List<KMTrack>? _originalQueue;

  bool _loading = true;
  bool _refreshing = false;
  bool _homeLoading = false;
  bool _loadingMore = false;
  bool _searching = false;
  bool _loadingPlayer = false;
  bool _advancingOnEnd = false;
  bool _nextPrefetchNearEndTriggered = false;
  bool _relatedQueuePreparing = false;
  bool _relatedQueuePrepared = false;
  bool _dragging = false;
  bool _minimized = false;
  bool _playerControlsVisible = false;
  Timer? _playerControlsHideTimer;
  bool _miniPlayerControlsVisible = true;
  Timer? _miniPlayerControlsHideTimer;
  bool _backArmed = false;
  bool _musicWasPlayingBeforeTv = false;
  bool _musicSessionBeforeTv = false;
  bool _musicVideoBeforeTv = false;
  int _musicPositionBeforeTvMs = 0;
  Timer? _backResetTimer;
  double _dragMs = 0;
  int _tab = 0;

  VideoPlayerController? _vc; // Legacy player retained for TV channels and Shorts.
  Timer? _nativeStateTimer;
  DateTime? _nativeBufferingSince;
  bool _nativeBufferRecoveryUsed = false;
  bool _nativeBufferRecoveryRunning = false;
  bool _nativeReady = false, _nativePlaying = false, _nativeBuffering = false;
  double _nativePositionMs = 0, _nativeDurationMs = 0;
  final Map<String, Map<String, dynamic>> _nativeStreamCache = {};
  final Map<String, Map<String, dynamic>> _nativeAudioCache = {};
  Map<String, dynamic>? _currentAudioStream;
  bool _musicVideoMode = false;
  bool _musicVideoFullscreen = false;
  double _musicVideoAspectRatio = 16 / 9;
  WebViewController? _youtubeEmbedController;
  String? _youtubeEmbedVideoId;
  List<String> _youtubeEmbedCandidates = [];
  int _youtubeEmbedCandidateIndex = 0;
  bool _youtubeEmbedReady = false;
  bool _youtubeEmbedPlaying = false;
  bool _youtubeEmbedBuffering = false;
  double _youtubeEmbedPositionMs = 0;
  double _youtubeEmbedDurationMs = 0;
  KMTrack? _cur;
  final GlobalKey<_KMTvScreenState> _tvScreenKey = GlobalKey<_KMTvScreenState>();

  @override
  void initState() {
    super.initState();
    _playerEventsChannel.setMethodCallHandler((call) async {
      if (call.method == 'interaction' && mounted && _cur != null) {
        _revealPlayerControls(focusPlay: call.arguments?.toString() == 'key');
      }
    });
    _anim = AnimationController(
        vsync: this, duration: const Duration(seconds: 12))
      ..repeat();
    _scrollCtrl.addListener(_onScroll);
    _spotlightTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || !_spotlightController.hasClients ||
          _spotlightTracks.length < 2 || _tab != 0 || _cur != null) return;
      final next = (_spotlightPage + 1) % _spotlightTracks.length;
      _spotlightController.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    });
    _boot();
    Future.delayed(const Duration(seconds: 6), () {
      if (mounted) unawaited(_checkForUpdatesOnStartup());
    });
  }

  String _decodeHtmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }

  String _cleanShortTitle(String rawTitle, String fallbackArtist, int index) {
    final t = _decodeHtmlEntities(rawTitle).trim();
    final looksLikeId = RegExp(r'^[A-Za-z0-9_-]{10,12}$').hasMatch(t);
    if (t.isEmpty || looksLikeId) {
      return '$fallbackArtist · Short #${index + 1}';
    }
    return t;
  }

  String _cleanVideoTitle(String rawTitle) {
    return _decodeHtmlEntities(rawTitle).trim();
  }

  String _splitArtistFromTitle(String rawTitle, String fallbackAuthor) {
    final clean = _cleanVideoTitle(rawTitle);
    for (final sep in [' - ', ' – ', ' — ', ' | ']) {
      final idx = clean.indexOf(sep);
      if (idx > 0 && idx < clean.length - 1) {
        final left = clean.substring(0, idx).trim();
        if (left.isNotEmpty) return left;
      }
    }
    final author = _decodeHtmlEntities(fallbackAuthor).trim();
    return author.isNotEmpty ? author : 'YouTube';
  }

  Future<void> _boot() async {
    final s = await _cache.read();
    final hasCachedData = s.isNotEmpty;
    if (hasCachedData && mounted) {
      setState(() {
        _favTracks
          ..clear()
          ..addAll(((s['favTracks'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMTrack.fromJson(e)));
        _favAlbums
          ..clear()
          ..addAll(((s['favAlbums'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMCollectionItem.fromJson(e)));
        _searchHistory
          ..clear()
          ..addAll(((s['searchHistory'] as List?) ?? []).map((e) => e.toString()).where((e) => e.trim().isNotEmpty).take(12));
        _heardTracks
          ..clear()
          ..addAll(((s['heardTracks'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMTrack.fromJson(e)));
        if (s['idCache'] is Map) {
          for (final entry in (s['idCache'] as Map).entries) {
            final k = entry.key?.toString() ?? '';
            final v = entry.value?.toString() ?? '';
            if (k.isNotEmpty && v.isNotEmpty) _idCache[k] = v;
          }
        }
        // Não reutilizar URLs antigas: podem expirar. Os IDs dos vídeos são
        // mantidos para evitar voltar a pesquisar o mesmo tema no YouTube.
        _streamCache.clear();
        _streamCacheAt.clear();
        final sh = ((s['shorts'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTrack.fromJson(e))
            .toList();
        if (sh.isNotEmpty) {
          _allShorts = sh;
          _shorts = sh.sublist(0, sh.length < _batch ? sh.length : _batch);
        }
        _featuredPlaylists = ((s['playlists'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList();
        _featuredArtists = ((s['artists'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList();
        _featuredAlbums = ((s['chartAlbums'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList();
        _portugalTracks = ((s['portugalTrending'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTrack.fromJson(e))
            .toList();
        _trendingTracks = ((s['trending'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTrack.fromJson(e))
            .toList();
        _worldTracks = ((s['worldTracks'] as List?) ?? [])
            .whereType<Map>().map((e) => KMTrack.fromJson(e)).toList();
        _portugalArtists = ((s['portugalArtists'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _worldArtists = ((s['worldArtists'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _portugalAlbums = ((s['portugalAlbums'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _worldAlbums = ((s['worldAlbums'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _portugalPlaylists = ((s['portugalPlaylists'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _worldPlaylists = ((s['worldPlaylists'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _newReleaseAlbums = ((s['newReleaseAlbums'] as List?) ?? [])
            .whereType<Map>().map((e) => KMCollectionItem.fromJson(e)).toList();
        _blocks = ((s['blocks'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTopicBlock.fromJson(e))
            .toList();
        _homeBlocks = ((s['homeBlocks'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMTopicBlock.fromJson(e))
            .toList();
        _homeAlbums = ((s['homeAlbums'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList();
        _loading = false;
      });
    }
    if (mounted) setState(() => _loading = false);
    // Não bloquear o primeiro ecrã à espera das APIs; usar cache se existir
    // e atualizar os conteúdos assim que as respostas chegarem.
    unawaited(_loadAll(showSpin: false));
  }

  Future<void> _loadAll({bool showSpin = false}) async {
    if (showSpin && mounted) setState(() => _loading = true);
    try {
      // Pedidos independentes em paralelo: reduzir o tempo do primeiro arranque.
      await Future.wait([
        _fetchCharts(save: false).timeout(
          const Duration(seconds: 25), onTimeout: () {}),
        _loadSpotlightPlaylist(),
      ]);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
      });
      await _saveCatalog();
    } catch (_) {
      if (mounted) setState(() { _loading = false; _refreshing = false; });
    }
  }

  Future<void> _loadSpotlightPlaylist() async {
    try {
      final data = await _deezerGet('playlist/3155776842');
      if (data == null || !mounted) return;
      final creator = (data['creator'] as Map?) ?? const {};
      final playlist = KMCollectionItem(
        id: '3155776842',
        title: '${data['title'] ?? 'Playlist em destaque'}',
        subtitle: '${creator['name'] ?? 'Deezer'}',
        coverUrl: '${data['picture_xl'] ?? data['picture_big'] ?? data['picture_medium'] ?? ''}',
        type: KMCollectionType.playlist,
        tracklistUrl: 'https://api.deezer.com/playlist/3155776842/tracks',
      );
      final tracks = await _fetchDeezerCollectionTracks(playlist, limit: 10);
      if (!mounted) return;
      final readyTracks = tracks.take(10).toList();
      setState(() {
        _spotlightPlaylist = playlist;
        _spotlightTracks = readyTracks;
      });
      // Não procurar vídeos antes de o utilizador escolher uma faixa.
    } catch (_) {}
  }

  Future<void> _fetchHome() async {
    if (_homeLoading) return;
    if (mounted) setState(() => _homeLoading = true);
    // Mixes dinâmicos fornecidos pelo utilizador. Os IDs RDCLAK são playlists
    // geradas pelo YouTube Music e podem atualizar o conteúdo automaticamente.
    const mixes = [
      {'id': 'RDCLAK5uy_k5n4srrEB1wgvIjPNTXS9G1ufE9WQxhnA', 'name': 'Seleção YouTube Music 1'},
      {'id': 'RDCLAK5uy_lMzHW51iFg1Kx0d_2EHpzbOgCrwtu8cgI', 'name': 'Seleção YouTube Music 2'},
      {'id': 'RDCLAK5uy_nhWPsiJmKTuV7R_p1N3I9Xzs82i4GHTpY', 'name': 'Seleção YouTube Music 3'},
      {'id': 'RDCLAK5uy_mdwsZFtQhJyGQPuQA612VoRPXp-OJfzx8', 'name': 'Seleção YouTube Music 4'},
    ];
    try {
      final results = await Future.wait([
        ...mixes.map((mix) async {
          var tracks = await _fetchYtPlaylistTracks(
            mix['id']!, mix['name']!, limit: 18);
          if (tracks.isEmpty) {
            tracks = await _searchYtMusicTracks(
              '${mix['name']} new music mix', limit: 12);
          }
          return KMTopicBlock(
            id: mix['id']!, name: mix['name']!,
            tracks: tracks, collections: [
              KMCollectionItem(
                id: mix['id']!, title: mix['name']!,
                subtitle: 'YouTube Music · mix atualizado',
                coverUrl: tracks.isNotEmpty ? tracks.first.coverUrl : '',
                type: KMCollectionType.playlist,
              ),
            ],
          );
        }),
        _searchYtMusicTracks('new releases music videos official 2026', limit: 18),
        _searchYtMusicCollections(
          'top US albums United States', KMCollectionType.album, limit: 12),
      ]);
      if (!mounted) return;
      final blocks = results.take(4).whereType<KMTopicBlock>()
          .where((b) => b.tracks.isNotEmpty).toList();
      final videos = results[4] as List<KMTrack>;
      final albums = results[5] as List<KMCollectionItem>;
      setState(() {
        if (blocks.isNotEmpty) _homeBlocks = blocks;
        if (videos.isNotEmpty) _newReleaseVideos = videos;
        if (albums.isNotEmpty) _homeAlbums = albums;
        _homeLoading = false;
      });
      await _saveCatalog();
    } catch (_) {
      if (mounted) setState(() => _homeLoading = false);
    }
  }

  // A KM só aceita vídeos musicais até 10 minutos. Resultados sem duração
  // confirmada também ficam de fora para evitar vídeos longos.
  bool _isAllowedMusicVideoDuration(Duration? duration) =>
      duration != null && duration.inSeconds <= 600;

  Future<List<KMTrack>> _fetchYtPlaylistTracks(
    String playlistId,
    String category, {
    int limit = 12,
  }) async {
    final cleanId = playlistId.trim();
    if (cleanId.isEmpty) return [];

    if (_ytKey.trim().isNotEmpty) {
      try {
        final pr = await http
            .get(Uri.parse(
                'https://www.googleapis.com/youtube/v3/playlistItems?part=snippet&playlistId=$cleanId&maxResults=$limit&key=${_ytKey.trim()}'))
            .timeout(const Duration(seconds: 5));
        if (pr.statusCode == 200) {
          final items = (json.decode(pr.body)['items'] as List?) ?? [];
          final list = <KMTrack>[];
          for (final it in items) {
            final sn = (it['snippet'] as Map?) ?? {};
            final vid = sn['resourceId']?['videoId']?.toString().trim() ?? '';
            final rawTitle = '${sn['title'] ?? ''}'.trim();
            if (vid.length != 11 ||
                rawTitle.isEmpty ||
                rawTitle.toLowerCase() == 'private video' ||
                rawTitle.toLowerCase() == 'deleted video') {
              continue;
            }
            try {
              final details = await _yt.videos.get(vid)
                  .timeout(const Duration(seconds: 4));
              if (!_isAllowedMusicVideoDuration(details.duration)) continue;
            } catch (_) {
              continue;
            }
            final owner =
                '${sn['videoOwnerChannelTitle'] ?? sn['channelTitle'] ?? 'YouTube Music'}'
                    .trim();
            final thumbs = (sn['thumbnails'] as Map?) ?? {};
            final cover =
                '${thumbs['high']?['url'] ?? thumbs['medium']?['url'] ?? thumbs['default']?['url'] ?? 'https://i.ytimg.com/vi/$vid/hqdefault.jpg'}';
            list.add(KMTrack(
              title: _cleanVideoTitle(rawTitle),
              artist: _splitArtistFromTitle(rawTitle, owner),
              coverUrl: cover,
              isShort: false,
              category: category,
              youtubeVideoId: vid,
            ));
          }
          if (list.isNotEmpty) return list;
        }
      } catch (_) {}
    }

    try {
      final list = <KMTrack>[];
      await for (final v in _yt.playlists
          .getVideos(cleanId)
          .timeout(const Duration(seconds: 6), onTimeout: (s) => s.close())) {
        final vid = v.id.value.trim();
        final rawTitle = v.title.trim();
        if (!_isAllowedMusicVideoDuration(v.duration)) continue;
        if (vid.length != 11 || rawTitle.isEmpty ||
            RegExp(r'\b(lyrics?|lyric video|karaoke|reaction|fan.?made|cover|nightcore|slowed|reverb|sped up|live concert)\b', caseSensitive: false).hasMatch(rawTitle)) continue;
        final cover = v.thumbnails.highResUrl.isNotEmpty
            ? v.thumbnails.highResUrl
            : (v.thumbnails.mediumResUrl.isNotEmpty
                ? v.thumbnails.mediumResUrl
                : 'https://i.ytimg.com/vi/$vid/hqdefault.jpg');
        list.add(KMTrack(
          title: _cleanVideoTitle(rawTitle),
          artist: _splitArtistFromTitle(rawTitle, v.author),
          coverUrl: cover,
          isShort: false,
          category: category,
          youtubeVideoId: vid,
        ));
        if (list.length >= limit) break;
      }
      return list;
    } catch (_) {
      return [];
    }
  }

  Future<List<KMCollectionItem>> _searchYtMusicCollections(
    String query,
    KMCollectionType type, {
    int limit = 6,
  }) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return [];

    // Consulta direta ao YouTube Music (music.youtube.com) para obter playlists, artistas ou álbuns
    try {
      final suffix = type == KMCollectionType.artist
          ? 'artist'
          : (type == KMCollectionType.album ? 'album' : 'playlist');
      final res = await http
          .post(
            Uri.parse('https://music.youtube.com/youtubei/v1/search?prettyPrint=false'),
            headers: const {
              'Content-Type': 'application/json',
              'User-Agent':
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
              'Origin': 'https://music.youtube.com',
              'Referer': 'https://music.youtube.com/',
            },
            body: json.encode({
              'context': {
                'client': {
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20240101.01.00',
                  'hl': 'pt',
                  'gl': 'PT',
                }
              },
              'query': '$cleanQuery $suffix',
            }),
          )
          .timeout(const Duration(seconds: 5));

      if (res.statusCode == 200) {
        final decoded = json.decode(res.body);
        final out = <KMCollectionItem>[];
        final seenIds = <String>{};

        void walk(dynamic node) {
          if (out.length >= limit) return;
          if (node is Map) {
            final flexCols = node['flexColumns'];
            final navEndpoint = node['navigationEndpoint'];
            final browseEndpoint =
                navEndpoint is Map ? navEndpoint['browseEndpoint'] : null;
            final browseId = browseEndpoint is Map
                ? (browseEndpoint['browseId']?.toString().trim() ?? '')
                : '';

            if (flexCols is List && flexCols.isNotEmpty && browseId.isNotEmpty) {
              String title = '';
              String subtitle = '';
              final firstCol = flexCols[0];
              final firstRenderer = firstCol is Map ? firstCol['musicResponsiveListItemRenderer'] : null;
              final firstFlex = firstRenderer is Map ? firstRenderer['flexColumnOne'] : null;
              final firstText = firstFlex is Map ? firstFlex['text'] : null;
              final firstRun = firstText is Map ? firstText['runs'] : null;
              if (firstRun is List && firstRun.isNotEmpty) {
                title = firstRun.map((r) => r is Map ? '${r['text'] ?? ''}' : '').join().trim();
              }
              if (flexCols.length > 1 && flexCols[1] is Map) {
                final secondRenderer = flexCols[1]['musicResponsiveListItemRenderer'];
                final secondFlex = secondRenderer is Map ? secondRenderer['flexColumnTwo'] : null;
                final secondText = secondFlex is Map ? secondFlex['text'] : null;
                final subRun = secondText is Map ? secondText['runs'] : null;
                if (subRun is List && subRun.isNotEmpty) {
                  subtitle = subRun.map((r) => r is Map ? '${r['text'] ?? ''}' : '').join().trim();
                }
              }
              String cover = '';
              final thumbnail = node['thumbnail'];
              final musicThumbnail = thumbnail is Map ? thumbnail['musicThumbnailRenderer'] : null;
              final thumbnailData = musicThumbnail is Map ? musicThumbnail['thumbnail'] : null;
              final thumbRoot = thumbnailData is Map ? thumbnailData['thumbnails'] : null;
              if (thumbRoot is List && thumbRoot.isNotEmpty) {
                final lastThumb = thumbRoot.last;
                if (lastThumb is Map) {
                  cover = lastThumb['url']?.toString().trim() ?? '';
                }
              }

              final normalizedId =
                  browseId.startsWith('VL') ? browseId.substring(2) : browseId;
              if (title.isNotEmpty &&
                  normalizedId.isNotEmpty &&
                  seenIds.add(normalizedId)) {
                out.add(KMCollectionItem(
                  id: normalizedId,
                  title: _cleanVideoTitle(title),
                  subtitle: subtitle.isNotEmpty
                      ? _cleanVideoTitle(subtitle)
                      : 'YouTube Music',
                  coverUrl: cover,
                  type: type,
                ));
              }
            }

            for (final v in node.values) {
              walk(v);
            }
          } else if (node is List) {
            for (final item in node) {
              walk(item);
            }
          }
        }

        walk(decoded);
        if (out.isNotEmpty) return out;
      }
    } catch (_) {}

    final suffix = type == KMCollectionType.artist
        ? 'artist'
        : (type == KMCollectionType.album ? 'album' : 'playlist');

    // Fallback rápido via YoutubeExplode playlists
    try {
      final res = await _yt.search
          .search('$cleanQuery $suffix', filter: yt.TypeFilters.playlist)
          .timeout(const Duration(seconds: 5));
      final out = <KMCollectionItem>[];
      for (final item in res) {
        if (item is yt.SearchPlaylist) {
          final pid = item.id.value.trim();
          final title = _cleanVideoTitle(item.title);
          if (pid.isEmpty || title.isEmpty) continue;
          final cover = item.thumbnails.highResUrl.isNotEmpty
              ? item.thumbnails.highResUrl
              : (item.thumbnails.mediumResUrl.isNotEmpty
                  ? item.thumbnails.mediumResUrl
                  : item.thumbnails.lowResUrl);
          out.add(KMCollectionItem(
            id: pid,
            title: title,
            subtitle: item.author.trim().isNotEmpty
                ? item.author.trim()
                : 'YouTube Music',
            coverUrl: cover,
            type: type,
          ));
          if (out.length >= limit) break;
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<List<KMTrack>> _searchYtMusicTracks(
    String query, {
    int limit = 12,
  }) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return [];
    try {
      final res = await _yt.search
          .search(cleanQuery)
          .timeout(const Duration(seconds: 5));
      final out = <KMTrack>[];
      for (final v in res) {
        final vid = v.id.value.trim();
        final rawTitle = v.title.trim();
        if (!_isAllowedMusicVideoDuration(v.duration)) continue;
        if (vid.length != 11 || rawTitle.isEmpty ||
            RegExp(r'\b(lyrics?|lyric video|karaoke|reaction|fan.?made|cover|nightcore|slowed|reverb|sped up|live concert)\b',
                caseSensitive: false).hasMatch(rawTitle)) continue;
        final cover = v.thumbnails.highResUrl.isNotEmpty
            ? v.thumbnails.highResUrl
            : (v.thumbnails.mediumResUrl.isNotEmpty
                ? v.thumbnails.mediumResUrl
                : 'https://i.ytimg.com/vi/$vid/hqdefault.jpg');
        out.add(KMTrack(
          title: _cleanVideoTitle(rawTitle),
          artist: _splitArtistFromTitle(rawTitle, v.author),
          coverUrl: cover,
          isShort: false,
          category: 'YouTube Music',
          youtubeVideoId: vid,
        ));
        if (out.length >= limit) break;
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  Future<Map<String, dynamic>?> _deezerGet(
    String path, {Map<String, String>? query}) async {
    try {
      final uri = Uri.https('api.deezer.com', '/$path', query);
      final response = await http.get(uri, headers: const {
        'Accept': 'application/json',
        'User-Agent': 'KM Music/1.0',
      }).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return null;
      final decoded = json.decode(response.body);
      if (decoded is Map<String, dynamic> && decoded['error'] == null) {
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  List<KMTrack> _mapDeezerTracks(List rows, String category) {
    final out = <KMTrack>[];
    for (final raw in rows) {
      if (raw is! Map || raw['readable'] == false) continue;
      final artist = (raw['artist'] as Map?) ?? const {};
      final album = (raw['album'] as Map?) ?? const {};
      final title = '${raw['title'] ?? ''}'.trim();
      if (title.isEmpty) continue;
      out.add(KMTrack(
        title: title,
        artist: '${artist['name'] ?? 'Deezer'}',
        coverUrl: '${album['cover_xl'] ?? album['cover_big'] ?? album['cover_medium'] ?? ''}',
        isShort: false,
        category: category,
      ));
    }
    return out;
  }

  List<KMCollectionItem> _mapDeezerCollections(List rows, KMCollectionType type) {
    final out = <KMCollectionItem>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}';
      final title = '${raw['title'] ?? raw['name'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) continue;
      final artist = (raw['artist'] as Map?) ?? const {};
      final user = (raw['user'] as Map?) ?? const {};
      final cover = '${raw['picture_xl'] ?? raw['picture_big'] ?? raw['picture_medium'] ?? raw['cover_xl'] ?? raw['cover_big'] ?? raw['cover_medium'] ?? raw['cover'] ?? ''}';
      final subtitle = type == KMCollectionType.artist
          ? '${raw['nb_fan'] ?? ''} fãs'
          : type == KMCollectionType.album
              ? '${artist['name'] ?? ''}'
              : '${user['name'] ?? 'Deezer'}';
      final tracklist = type == KMCollectionType.artist
          ? 'https://api.deezer.com/artist/$id/top'
          : type == KMCollectionType.album
              ? 'https://api.deezer.com/album/$id/tracks'
              : '${raw['tracklist'] ?? 'https://api.deezer.com/playlist/$id/tracks'}';
      out.add(KMCollectionItem(
        id: id, title: title, subtitle: subtitle, coverUrl: cover,
        type: type, tracklistUrl: tracklist,
      ));
    }
    return out;
  }

  Future<List<KMCollectionItem>> _searchDeezerAlbums(
      String query, {int limit = 12}) async {
    final data = await _deezerGet('search/album',
        query: {'q': query, 'limit': '$limit'});
    return _mapDeezerCollections(
        (data?['data'] as List?) ?? const [], KMCollectionType.album);
  }

  Future<List<KMCollectionItem>> _searchDeezerPlaylists(
    String query, {int limit = 8}) async {
    final data = await _deezerGet('search/playlist',
        query: {'q': query, 'limit': '$limit'});
    final rows = (data?['data'] as List?) ?? const [];
    final out = <KMCollectionItem>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}';
      final title = '${raw['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) continue;
      final creator = (raw['user'] as Map?) ?? const {};
      final cover = '${raw['picture_xl'] ?? raw['picture_big'] ?? raw['picture_medium'] ?? ''}';
      final tracklist = '${raw['tracklist'] ?? 'https://api.deezer.com/playlist/$id/tracks'}';
      out.add(KMCollectionItem(
        id: id,
        title: title,
        subtitle: '${creator['name'] ?? 'Deezer'}',
        coverUrl: cover,
        type: KMCollectionType.playlist,
        tracklistUrl: tracklist,
      ));
    }
    return out;
  }

  Future<List<KMTrack>> _fetchDeezerCollectionTracks(
    KMCollectionItem item, {int limit = 40}) async {
    final path = item.type == KMCollectionType.artist
        ? 'artist/${item.id}/top'
        : item.type == KMCollectionType.album
            ? 'album/${item.id}/tracks'
            : 'playlist/${item.id}/tracks';
    final data = await _deezerGet(path, query: {'limit': '$limit'});
    final sourceTracks = _mapDeezerTracks(
        (data?['data'] as List?) ?? const [], item.title);
    // A resposta /album/{id}/tracks nem sempre inclui o objeto album
    // em cada faixa; usar a capa da coleção como fallback.
    final tracks = sourceTracks.map((track) => KMTrack(
      title: track.title,
      artist: track.artist,
      coverUrl: track.coverUrl.isNotEmpty ? track.coverUrl : item.coverUrl,
      isShort: track.isShort,
      category: track.category,
      youtubeVideoId: track.youtubeVideoId,
    )).toList();
    // A pesquisa do YouTube começa apenas quando o utilizador escolhe uma faixa.
    return tracks;
  }

  Future<void> _fetchExplorePlaylists() async {
    try {
      final genreData = await _deezerGet('genre');
      final genres = ((genreData?['data'] as List?) ?? const [])
          .whereType<Map>()
          .where((g) => '${g['id'] ?? ''}' != '0')
          .take(18).toList();
      final genreResults = await Future.wait(genres.map((genre) async {
        final id = '${genre['id'] ?? ''}';
        final name = '${genre['name'] ?? 'Música'}'.trim();
        if (id.isEmpty) return <KMTopicBlock>[];
        final responses = await Future.wait([
          _deezerGet('genre/$id/playlists', query: {'limit': '30'}),
          _deezerGet('genre/$id/artists', query: {'limit': '20'}),
          _deezerGet('genre/$id/albums', query: {'limit': '20'}),
        ]);
        final playlists = _mapDeezerCollections(
          (responses[0]?['data'] as List?) ?? const [], KMCollectionType.playlist);
        final artists = _mapDeezerCollections(
          (responses[1]?['data'] as List?) ?? const [], KMCollectionType.artist);
        final albums = _mapDeezerCollections(
          (responses[2]?['data'] as List?) ?? const [], KMCollectionType.album);
        return <KMTopicBlock>[
          if (playlists.isNotEmpty) KMTopicBlock(
            id: 'genre-playlists-$id', name: 'Playlists · $name',
            tracks: const [], collections: playlists),
          if (artists.isNotEmpty) KMTopicBlock(
            id: 'genre-artists-$id', name: 'Artistas · $name',
            tracks: const [], collections: artists),
          if (albums.isNotEmpty) KMTopicBlock(
            id: 'genre-albums-$id', name: 'Álbuns · $name',
            tracks: const [], collections: albums),
        ];
      }));
      final seen = <String>{};
      final sections = <KMTopicBlock>[];
      for (final block in genreResults.expand((x) => x)) {
        final unique = block.collections.where((item) =>
          seen.add('${block.id.split('-').take(2).join('-')}-${item.type.name}-${item.id}')).toList();
        if (unique.isNotEmpty) sections.add(KMTopicBlock(
          id: block.id, name: block.name, tracks: const [], collections: unique));
      }
      if (mounted) setState(() => _explorePlaylistSections = sections);
      await _saveCatalog();
    } catch (_) {}
  }

  Future<void> _fetchCharts({bool save = true}) async {
    if (_refreshing) return;
    if (mounted) setState(() => _refreshing = true);
    try {
      // Deezer: 84 = Portugal; 0 = chart global.
      final responses = await Future.wait([
        _deezerGet('chart/84/tracks', query: {'limit': '50'}),
        _deezerGet('chart/84/albums', query: {'limit': '30'}),
        _deezerGet('chart/84/artists', query: {'limit': '30'}),
        _deezerGet('chart/84/playlists', query: {'limit': '30'}),
        _deezerGet('chart/0/tracks', query: {'limit': '50'}),
        _deezerGet('chart/0/albums', query: {'limit': '30'}),
        _deezerGet('chart/0/artists', query: {'limit': '30'}),
        _deezerGet('chart/0/playlists', query: {'limit': '30'}),
        _deezerGet('editorial/0/releases', query: {'limit': '30'}),
      ]);
      final ptTracks = _mapDeezerTracks(
        (responses[0]?['data'] as List?) ?? const [], 'Top Portugal');
      final ptAlbums = _mapDeezerCollections(
        (responses[1]?['data'] as List?) ?? const [], KMCollectionType.album);
      final ptArtists = _mapDeezerCollections(
        (responses[2]?['data'] as List?) ?? const [], KMCollectionType.artist);
      final ptPlaylists = _mapDeezerCollections(
        (responses[3]?['data'] as List?) ?? const [], KMCollectionType.playlist);
      final worldTracks = _mapDeezerTracks(
        (responses[4]?['data'] as List?) ?? const [], 'Top mundial');
      final worldAlbums = _mapDeezerCollections(
        (responses[5]?['data'] as List?) ?? const [], KMCollectionType.album);
      final worldArtists = _mapDeezerCollections(
        (responses[6]?['data'] as List?) ?? const [], KMCollectionType.artist);
      final worldPlaylists = _mapDeezerCollections(
        (responses[7]?['data'] as List?) ?? const [], KMCollectionType.playlist);
      final releases = _mapDeezerCollections(
        (responses[8]?['data'] as List?) ?? const [], KMCollectionType.album);
      if (mounted) {
        setState(() {
          if (ptTracks.isNotEmpty) _portugalTracks = ptTracks;
          if (ptAlbums.isNotEmpty) _portugalAlbums = ptAlbums;
          if (ptArtists.isNotEmpty) _portugalArtists = ptArtists;
          if (ptPlaylists.isNotEmpty) _portugalPlaylists = ptPlaylists;
          if (worldTracks.isNotEmpty) _worldTracks = worldTracks;
          if (worldAlbums.isNotEmpty) _worldAlbums = worldAlbums;
          if (worldArtists.isNotEmpty) _worldArtists = worldArtists;
          if (worldPlaylists.isNotEmpty) _worldPlaylists = worldPlaylists;
          if (releases.isNotEmpty) _newReleaseAlbums = releases;
          // Mantém aliases usados por outras partes da app.
          if (worldTracks.isNotEmpty) _trendingTracks = worldTracks;
          if (worldAlbums.isNotEmpty) _featuredAlbums = worldAlbums;
          if (worldArtists.isNotEmpty) _featuredArtists = worldArtists;
          if (worldPlaylists.isNotEmpty) _featuredPlaylists = worldPlaylists;
          _portugalTracks = ptTracks.isNotEmpty ? ptTracks : _portugalTracks;
          _blocks = [
            if (ptTracks.isNotEmpty) KMTopicBlock(
              id: 'deezer-portugal', name: 'Top Portugal',
              tracks: ptTracks, collections: const []),
            if (worldTracks.isNotEmpty) KMTopicBlock(
              id: 'deezer-world', name: 'Top mundial',
              tracks: worldTracks, collections: const []),
          ];
          _refreshing = false;
        });
      }
      unawaited(_fetchExplorePlaylists());
      if (save) await _saveCatalog();
    } catch (_) {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _saveCatalog() => _cache.write({
        'shorts': _allShorts.map((e) => e.toJson()).toList(),
        'playlists': _featuredPlaylists.map((e) => e.toJson()).toList(),
        'artists': _featuredArtists.map((e) => e.toJson()).toList(),
        'chartAlbums': _featuredAlbums.map((e) => e.toJson()).toList(),
        'portugalTrending': _portugalTracks.map((e) => e.toJson()).toList(),
        'trending': _trendingTracks.map((e) => e.toJson()).toList(),
        'worldTracks': _worldTracks.map((e) => e.toJson()).toList(),
        'portugalArtists': _portugalArtists.map((e) => e.toJson()).toList(),
        'worldArtists': _worldArtists.map((e) => e.toJson()).toList(),
        'portugalAlbums': _portugalAlbums.map((e) => e.toJson()).toList(),
        'worldAlbums': _worldAlbums.map((e) => e.toJson()).toList(),
        'portugalPlaylists': _portugalPlaylists.map((e) => e.toJson()).toList(),
        'worldPlaylists': _worldPlaylists.map((e) => e.toJson()).toList(),
        'newReleaseAlbums': _newReleaseAlbums.map((e) => e.toJson()).toList(),
        'blocks': _blocks.map((e) => e.toJson()).toList(),
        'homeBlocks': _homeBlocks.map((e) => e.toJson()).toList(),
        'homeAlbums': _homeAlbums.map((e) => e.toJson()).toList(),
      });

  Future<void> _saveFavs() => _cache.write({
        'favTracks': _favTracks.map((e) => e.toJson()).toList(),
        'favAlbums': _favAlbums.map((e) => e.toJson()).toList(),
      });

  Future<void> _savePlaybackCache() => _cache.write({
        'idCache': _idCache,
        'heardTracks': _heardTracks.take(40).map((e) => e.toJson()).toList(),
      });

  Future<void> _saveSearchHistory() => _cache.write({'searchHistory': List<String>.from(_searchHistory)});

  void _rememberSearch(String value) {
    final query = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (query.isEmpty) return;
    _searchHistory.removeWhere((e) => e.toLowerCase() == query.toLowerCase());
    _searchHistory.insert(0, query);
    if (_searchHistory.length > 12) _searchHistory.removeRange(12, _searchHistory.length);
    unawaited(_saveSearchHistory());
    if (mounted) setState(() {});
  }

  int _compareAppVersions(String a, String b) {
    final aa = RegExp(r'\d+').allMatches(a).map((m) => int.parse(m.group(0)!)).toList();
    final bb = RegExp(r'\d+').allMatches(b).map((m) => int.parse(m.group(0)!)).toList();
    for (var i = 0; i < 3; i++) {
      final av = i < aa.length ? aa[i] : 0;
      final bv = i < bb.length ? bb[i] : 0;
      if (av != bv) return av.compareTo(bv);
    }
    return 0;
  }

  Future<void> _checkForUpdatesOnStartup() async {
    try {
      final saved = await _cache.read();
      final lastCheck = int.tryParse((saved['lastUpdateCheck'] ?? '0').toString()) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastCheck < const Duration(hours: 24).inMilliseconds) return;

      final response = await http.get(
        Uri.parse('https://api.github.com/repos/tunetapsmusic-glitch/KM-Releases/releases/latest'),
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'KM-Android-App',
        },
      ).timeout(const Duration(seconds: 12));
      await _cache.write({'lastUpdateCheck': now});
      if (response.statusCode != 200) return;

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final tag = (data['tag_name'] ?? '').toString();
      final latest = tag.replaceFirst(RegExp(r'^v'), '');
      final info = await PackageInfo.fromPlatform();
      if (latest.isEmpty || _compareAppVersions(latest, info.version) <= 0 || !mounted) return;

      final releaseUrl = (data['html_url'] ??
          'https://github.com/tunetapsmusic-glitch/KM-Releases/releases/latest').toString();
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF111111),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('Atualização KM disponível',
              style: TextStyle(color: Colors.white)),
          content: Text(
            'A versão $latest já está disponível. Podes atualizar agora ou continuar a usar esta versão e instalar mais tarde nas Definições.',
            style: const TextStyle(color: Colors.white70, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Mais tarde', style: TextStyle(color: Colors.white60)),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                launchUrl(Uri.parse(releaseUrl), mode: LaunchMode.externalApplication);
              },
              child: const Text('Ver atualização', style: TextStyle(color: kBlueSoft)),
            ),
          ],
        ),
      );
    } catch (_) {
      // A verificação é silenciosa quando não há rede ou o servidor está indisponível.
    }
  }

  Future<void> _showSettingsDialog() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    var checking = false;
    var updateAvailable = false;
    var status = 'Verifica se existe uma versão mais recente da KM.';
    String? releaseUrl;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF111111),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: kBluePrimary.withOpacity(0.35)),
          ),
          title: const Row(
            children: [
              Icon(Icons.tune_rounded, color: kBlueSoft),
              SizedBox(width: 10),
              Text('Definições KM', style: TextStyle(color: Colors.white)),
            ],
          ),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Versão instalada', style: TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 4),
                Text('${info.version} (${info.buildNumber})',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                const SizedBox(height: 18),
                const Text('Atualizações', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                const SizedBox(height: 7),
                Text(status, style: const TextStyle(color: Colors.white70, height: 1.4)),
                const SizedBox(height: 8),
                const Text(
                  'Quando existir uma nova versão, podes abrir a página oficial da KM e instalar o APK. O Android poderá pedir confirmação para instalar a atualização.',
                  style: TextStyle(color: Colors.white38, fontSize: 11, height: 1.4),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: checking ? null : () async {
                setDialogState(() {
                  checking = true;
                  updateAvailable = false;
                  releaseUrl = null;
                  status = 'A procurar uma nova versão...';
                });
                try {
                  final response = await http.get(
                    Uri.parse('https://api.github.com/repos/tunetapsmusic-glitch/KM-Releases/releases/latest'),
                    headers: const {
                      'Accept': 'application/vnd.github+json',
                      'User-Agent': 'KM-Android-App',
                    },
                  ).timeout(const Duration(seconds: 12));
                  if (response.statusCode == 404) {
                    status = 'Ainda não foi publicada uma versão estável. Volta a verificar mais tarde.';
                  } else if (response.statusCode == 200) {
                    final data = jsonDecode(response.body) as Map<String, dynamic>;
                    final tag = (data['tag_name'] ?? '').toString();
                    final latest = tag.replaceFirst(RegExp(r'^v'), '');
                    releaseUrl = (data['html_url'] ?? 'https://github.com/tunetapsmusic-glitch/KM-Releases/releases/latest').toString();
                    updateAvailable = latest.isNotEmpty && _compareAppVersions(latest, info.version) > 0;
                    status = updateAvailable
                        ? 'Está disponível a versão $latest.'
                        : latest.isEmpty
                            ? 'Não foi possível identificar a versão publicada.'
                            : 'Já tens a versão mais recente ($latest).';
                  } else {
                    status = 'Não foi possível verificar agora. Tenta novamente mais tarde.';
                  }
                } catch (_) {
                  status = 'Sem ligação ao servidor de atualizações. Verifica a Internet e tenta novamente.';
                } finally {
                  setDialogState(() => checking = false);
                }
              },
              child: checking
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: kBluePrimary))
                  : const Text('Procurar atualizações', style: TextStyle(color: kBlueSoft)),
            ),
            if (releaseUrl != null)
              TextButton(
                onPressed: () { launchUrl(Uri.parse(releaseUrl!), mode: LaunchMode.externalApplication); },
                child: Text(updateAvailable ? 'Ver atualização' : 'Abrir Releases', style: const TextStyle(color: Colors.white)),
              ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Fechar', style: TextStyle(color: Colors.white54)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _loadSyncedLyrics(KMTrack track) async {
    _lyricsTicker?.cancel();
    // Shorts não recebem letras sincronizadas no player.
    if (track.isShort) {
      if (mounted) {
        setState(() {
          _lyricsEnabled = false;
          _lyricsLoading = false;
          _lyricsError = null;
          _syncedLyrics.clear();
          _activeLyricIndex = -1;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _lyricsLoading = true;
        _lyricsError = null;
        _syncedLyrics.clear();
        _activeLyricIndex = -1;
      });
    }
    try {
      // Usar a duração do vídeo efetivamente reproduzido, não a duração
      // genérica da faixa no Deezer. Isto ajuda a escolher a edição certa.
      var videoDurationSeconds = 0;
      var videoId = track.youtubeVideoId;
      if (videoId == null || videoId.isEmpty) {
        await _resolveStreamUrl(track);
        videoId = track.youtubeVideoId;
      }
      if (videoId != null && videoId.isNotEmpty) {
        try {
          final video = await _yt.videos.get(videoId)
              .timeout(const Duration(seconds: 8));
          videoDurationSeconds = video.duration?.inSeconds ?? 0;
        } catch (_) {}
      }

      final query = <String, String>{
        'artist_name': track.artist,
        'track_name': track.title,
        if (videoDurationSeconds > 0)
          'duration': videoDurationSeconds.toString(),
      };
      final response = await http.get(
        Uri.https('lrclib.net', '/api/get', query),
        headers: const {
          'Accept': 'application/json',
          'User-Agent': 'KM Music/1.0 (Android)',
        },
      ).timeout(const Duration(seconds: 10));

      Map<String, dynamic>? lyricData;
      if (response.statusCode == 200) {
        final decoded = json.decode(response.body);
        if (decoded is Map<String, dynamic>) lyricData = decoded;
      } else if (response.statusCode == 404) {
        final searchQuery = <String, String>{
          'artist_name': track.artist,
          'track_name': track.title,
        };
        final searchResponse = await http.get(
          Uri.https('lrclib.net', '/api/search', searchQuery),
          headers: const {
            'Accept': 'application/json',
            'User-Agent': 'KM Music/1.0 (Android)',
          },
        ).timeout(const Duration(seconds: 10));
        if (searchResponse.statusCode == 200) {
          final results = json.decode(searchResponse.body);
          if (results is List) {
            final candidates = results.whereType<Map>().where((candidate) =>
              (candidate['syncedLyrics'] ?? '').toString().trim().isNotEmpty
            ).toList();
            int durationDistance(Map candidate) {
              final candidateDuration = (candidate['duration'] as num?)?.toDouble();
              if (candidateDuration == null || videoDurationSeconds <= 0) {
                return 999999;
              }
              return (candidateDuration - videoDurationSeconds).abs().round();
            }
            candidates.sort((a, b) {
              final aDistance = durationDistance(a);
              final bDistance = durationDistance(b);
              if (aDistance != bDistance) return aDistance.compareTo(bDistance);
              final aScore =
                  ((a['trackName'] ?? '').toString().toLowerCase().trim() == track.title.toLowerCase().trim() ? 2 : 0) +
                  ((a['artistName'] ?? '').toString().toLowerCase().trim() == track.artist.toLowerCase().trim() ? 2 : 0);
              final bScore =
                  ((b['trackName'] ?? '').toString().toLowerCase().trim() == track.title.toLowerCase().trim() ? 2 : 0) +
                  ((b['artistName'] ?? '').toString().toLowerCase().trim() == track.artist.toLowerCase().trim() ? 2 : 0);
              return bScore.compareTo(aScore);
            });
            for (final candidate in candidates) {
              // Não apresentar uma letra sincronizada com outra edição/
              // versão quando a duração do vídeo é claramente diferente.
              final distance = durationDistance(candidate);
              if (videoDurationSeconds > 0 && distance > 12) continue;
              lyricData = Map<String, dynamic>.from(candidate);
              break;
            }
          }
        }
      } else {
        throw Exception('LRCLIB indisponível (${response.statusCode}).');
      }

      if (lyricData == null) {
        throw Exception('Não encontrei uma letra sincronizada compatível com este vídeo.');
      }

      // Fail closed: só mostrar letras quando a versão e a duração do vídeo
      // correspondem de forma muito próxima à faixa catalogada.
      String normaliseMatch(String value) => value
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (videoDurationSeconds <= 0) {
        throw Exception('Não foi possível confirmar a duração do vídeo.');
      }
      final lyricTitle = (lyricData['trackName'] ?? '').toString();
      final lyricArtist = (lyricData['artistName'] ?? '').toString();
      if (normaliseMatch(lyricTitle) != normaliseMatch(track.title) ||
          normaliseMatch(lyricArtist) != normaliseMatch(track.artist)) {
        throw Exception('A letra não corresponde exatamente à música reproduzida.');
      }
      final lyricDuration = (lyricData['duration'] as num?)?.toDouble();
      if (lyricDuration == null ||
          (lyricDuration - videoDurationSeconds).abs() > 3) {
        throw Exception('A sincronização desta versão não é suficientemente fiável.');
      }

      final lrc = (lyricData['syncedLyrics'] ?? '').toString().trim();
      if (lrc.isEmpty) {
        throw Exception('Não foi encontrada letra sincronizada para esta música.');
      }

      final lines = <_LyricLine>[];
      final stampPattern = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');
      for (final rawLine in lrc.split(RegExp(r'\r?\n'))) {
        final stamps = stampPattern.allMatches(rawLine).toList();
        if (stamps.isEmpty) continue;
        final lineText = rawLine.replaceAll(stampPattern, '').trim();
        if (lineText.isEmpty) continue;
        for (final stamp in stamps) {
          final minutes = int.tryParse(stamp.group(1) ?? '') ?? 0;
          final seconds = int.tryParse(stamp.group(2) ?? '') ?? 0;
          final fraction = (stamp.group(3) ?? '').padRight(3, '0');
          final millis = fraction.isEmpty ? 0 : (int.tryParse(fraction) ?? 0);
          lines.add(_LyricLine(
            lineText,
            minutes * 60 + seconds + millis / 1000.0,
          ));
        }
      }
      if (lines.isEmpty) {
        throw Exception('A letra encontrada não tem tempos de sincronização válidos.');
      }
      lines.sort((a, b) => a.timeSeconds.compareTo(b.timeSeconds));
      if (!mounted || _cur?.favKey != track.favKey) return;
      setState(() {
        _syncedLyrics..clear()..addAll(lines);
        _lyricsLoading = false;
        _lyricsError = null;
      });
      _startLyricsTicker();
    } catch (e) {
      if (!mounted || _cur?.favKey != track.favKey) return;
      setState(() {
        // Manter a opção ligada por defeito, mas não mostrar letras sem
        // correspondência sincronizada e validada. O utilizador pode desligar
        // a apresentação no botão Letra.
        _lyricsLoading = false;
        _lyricsError = null;
        _syncedLyrics.clear();
        _activeLyricIndex = -1;
      });
    }
  }

  void _startLyricsTicker() {
    _lyricsTicker?.cancel();
    _lyricsTicker = Timer.periodic(const Duration(milliseconds: 180), (_) {
      if (!mounted || !_lyricsEnabled || _syncedLyrics.isEmpty) return;
      final seconds = _cur?.isShort == true
          ? _youtubeEmbedPositionMs / 1000.0
          : _nativePositionMs / 1000.0;
      var index = -1;
      for (var i = 0; i < _syncedLyrics.length; i++) {
        if (_syncedLyrics[i].timeSeconds <= seconds + 0.08) {
          index = i;
        } else {
          break;
        }
      }
      if (index != _activeLyricIndex) setState(() => _activeLyricIndex = index);
    });
  }

  void _schedulePlayerControlsHide() {
    _playerControlsHideTimer?.cancel();
    _playerControlsHideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_playerControlsVisible) return;
      setState(() => _playerControlsVisible = false);
    });
  }

  void _revealPlayerControls({bool focusPlay = false}) {
    if (!mounted) return;
    if (!_playerControlsVisible) setState(() => _playerControlsVisible = true);
    _schedulePlayerControlsHide();
    if (focusPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _playerControlsVisible) _playerControlsFocusNode.requestFocus();
      });
    }
  }

  void _scheduleMiniPlayerControlsHide() {
    _miniPlayerControlsHideTimer?.cancel();
    _miniPlayerControlsHideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_minimized || !_miniPlayerControlsVisible) return;
      setState(() => _miniPlayerControlsVisible = false);
    });
  }

  void _minimizePlayer() {
    if (!mounted) return;
    setState(() { _minimized = true; _miniPlayerControlsVisible = true; });
    _scheduleMiniPlayerControlsHide();
  }

  void _maximizePlayer() {
    _miniPlayerControlsHideTimer?.cancel();
    if (!mounted) return;
    setState(() { _minimized = false; _miniPlayerControlsVisible = true; });
  }

  void _toggleLyrics() {
    if (_cur?.isShort == true) return;
    final next = !_lyricsEnabled;
    _playerControlsHideTimer?.cancel();
    setState(() {
      _lyricsEnabled = next;
      _playerControlsVisible = false;
    });
    if (!next) { _lyricsTicker?.cancel(); return; }
    final track = _cur;
    if (track != null) unawaited(_loadSyncedLyrics(track));
  }

  void _recordHeardTrack(KMTrack t) {
    _heardTracks.removeWhere((x) => x.favKey == t.favKey);
    _heardTracks.insert(0, t);
    if (_heardTracks.length > 40) {
      _heardTracks.removeRange(40, _heardTracks.length);
    }
    unawaited(_savePlaybackCache());
  }

  List<KMTrack> _personalSearchSuggestions() {
    final result = <KMTrack>[];
    final seen = <String>{};
    for (final track in [..._heardTracks, ..._favTracks]) {
      final key = track.favKey;
      if (key.isNotEmpty && seen.add(key)) result.add(track);
      if (result.length >= 8) break;
    }
    return result;
  }

  void _openArtistSearch(KMTrack track) {
    final artist = track.artist.trim();
    if (artist.isEmpty) return;
    setState(() {
      _tab = 1;
      _minimized = _cur != null;
      _miniPlayerControlsVisible = true;
      _searchCtrl.text = artist;
      _searching = true;
      _searchTracks = [];
      _searchAlbums = [];
    });
    if (_cur != null) _scheduleMiniPlayerControlsHide();
    _onSearch(artist);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tab == 1) _searchFocus.requestFocus();
    });
  }

  Widget _trackMoreMenu(KMTrack track) => PopupMenuButton<String>(
        tooltip: 'Mais opções',
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.more_horiz_rounded,
            color: Colors.white70, size: 23),
        color: const Color(0xFF202020),
        onSelected: (value) {
          if (value == 'favorite') {
            _toggleFavTrack(track);
          } else if (value == 'artist') {
            _openArtistSearch(track);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem<String>(
            value: 'favorite',
            child: Row(children: [
              Icon(_isFavTrack(track)
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
                color: Colors.white, size: 19),
              const SizedBox(width: 10),
              Text(_isFavTrack(track)
                  ? 'Remover dos favoritos'
                  : 'Adicionar aos favoritos',
                style: const TextStyle(color: Colors.white)),
            ]),
          ),
          const PopupMenuItem<String>(
            value: 'artist',
            child: Row(children: [
              Icon(Icons.person_search_rounded,
                  color: Colors.white, size: 19),
              SizedBox(width: 10),
              Text('Ir para o artista',
                  style: TextStyle(color: Colors.white)),
            ]),
          ),
        ],
      );

  bool _isFavTrack(KMTrack t) => _favTracks.any((x) => x.favKey == t.favKey);

  void _toggleFavTrack(KMTrack t) {
    setState(() {
      final i = _favTracks.indexWhere((x) => x.favKey == t.favKey);
      if (i >= 0) {
        _favTracks.removeAt(i);
      } else {
        _favTracks.insert(0, t);
      }
    });
    _saveFavs();
  }

  bool _isFavAlbum(KMCollectionItem a) =>
      _favAlbums.any((x) => x.favKey == a.favKey);

  void _toggleFavAlbum(KMCollectionItem a) {
    setState(() {
      final i = _favAlbums.indexWhere((x) => x.favKey == a.favKey);
      if (i >= 0) {
        _favAlbums.removeAt(i);
      } else {
        _favAlbums.insert(0, a);
      }
    });
    _saveFavs();
  }

  void _onScroll() {
    if (_tab != 0 || !_scrollCtrl.hasClients || _loadingMore) return;
    if (_scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 240 &&
        _shorts.length < _allShorts.length) {
      setState(() {
        _loadingMore = true;
        final next = (_shorts.length + _batch).clamp(0, _allShorts.length);
        _shorts = _allShorts.sublist(0, next);
        _loadingMore = false;
      });
    }
  }

  Future<void> _pauseMusicForTv() async {
    // The TV and music players share one native ExoPlayer. Save the exact
    // music position before TV replaces its media item.
    _musicSessionBeforeTv = _cur != null;
    _musicWasPlayingBeforeTv = _nativePlaying || _youtubeEmbedPlaying;
    _musicVideoBeforeTv = _musicVideoMode;
    if (_youtubeEmbedController != null) {
      _musicPositionBeforeTvMs = _youtubeEmbedPositionMs.round();
    }
    if (_nativeReady && _cur != null) {
      try {
        final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
        _musicPositionBeforeTvMs =
            (state?['positionMs'] as num?)?.toInt() ?? _nativePositionMs.round();
        final shouldResume = state?['playWhenReady'] ?? state?['playing'];
        if (shouldResume is bool) {
          _musicWasPlayingBeforeTv = shouldResume;
        }
      } catch (_) {
        _musicPositionBeforeTvMs = _nativePositionMs.round();
      }
    }
    if (_nativePlaying) {
      await _newPipeChannel.invokeMethod('pauseNative').catchError((_) {});
      _nativePlaying = false;
    }
    if (_youtubeEmbedPlaying) {
      await (_youtubeEmbedController?.runJavaScript('player.pauseVideo();') ??
          Future<void>.value()).catchError((_) {});
      _youtubeEmbedPlaying = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _syncPlaybackForTab(int idx, int previousTab) async {
    if (idx == 3) {
      await _pauseMusicForTv();
      await _tvScreenKey.currentState?.activateForTab();
      return;
    }
    if (previousTab == 3) {
      await _tvScreenKey.currentState?.deactivateForTab();
      if (_musicSessionBeforeTv && _cur != null) {
        final track = _cur!;
        final seq = _playSeq;
        final wasPlaying = _musicWasPlayingBeforeTv;
        final restoreVideo = _musicVideoBeforeTv;
        _musicSessionBeforeTv = false;
        _musicWasPlayingBeforeTv = false;
        if (_youtubeEmbedController != null && _youtubeEmbedVideoId != null) {
          final resumeSeconds = _musicPositionBeforeTvMs / 1000.0;
          await _youtubeEmbedController!.runJavaScript(
            'player.seekTo($resumeSeconds, true);').catchError((_) {});
          if (wasPlaying) {
            await _youtubeEmbedController!.runJavaScript('player.playVideo();').catchError((_) {});
          }
          if (mounted) setState(() {
            _youtubeEmbedPositionMs = _musicPositionBeforeTvMs.toDouble();
            _youtubeEmbedPlaying = wasPlaying;
          });
        } else if ((track.youtubeVideoId ?? '').isNotEmpty) {
          _musicVideoMode = false;
          final restored = await _startAudioOnly(track.youtubeVideoId!, seq,
              startPositionMs: _musicPositionBeforeTvMs,
              playWhenReady: wasPlaying);
          if (restored && mounted && seq == _playSeq) {
            if (restoreVideo) {
              await _toggleMusicVideo();
            } else if (!wasPlaying) {
              setState(() => _nativePlaying = false);
            }
          }
        }
      }
    }
  }

  void _selectTab(int idx) {
    if (idx < 0 || idx > 3) return;
    final previousTab = _tab;
    setState(() {
      _tab = idx;
      if (_cur != null) {
        _minimized = true;
        _miniPlayerControlsVisible = true;
      }
    });
    if (_cur != null) _scheduleMiniPlayerControlsHide();
    unawaited(_syncPlaybackForTab(idx, previousTab));
    if (idx == 1 && MediaQuery.of(context).size.width > 700) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == 1) _searchFocus.requestFocus();
      });
    }
    if (idx == 2 && _favAlbums.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == 2) _favAlbumFocus.requestFocus();
      });
    }
  }

  void _armBackExit() {
    _backArmed = true;
    _backResetTimer?.cancel();
    _backResetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _backArmed = false);
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Prime novamente para sair da KM'),
      duration: Duration(seconds: 2),
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<bool> _handleSystemBack() async {
    if (_cur != null && !_minimized) {
      setState(() {
        _minimized = true;
        _tab = 0;
        _playerControlsVisible = false;
        _miniPlayerControlsVisible = true;
      });
      _scheduleMiniPlayerControlsHide();
      _armBackExit();
      return false;
    }
    if (_tab != 0) {
      final previousTab = _tab;
      setState(() => _tab = 0);
      unawaited(_syncPlaybackForTab(0, previousTab));
      _armBackExit();
      return false;
    }
    if (!_backArmed) {
      _armBackExit();
      return false;
    }
    _backArmed = false;
    _backResetTimer?.cancel();
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF151015),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: BorderSide(color: kBluePrimary.withOpacity(0.55))),
        title: const Text('Sair da KM?', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        content: const Text('Queres mesmo fechar a aplicação?', style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Continuar a ouvir', style: TextStyle(color: Colors.white70))),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), style: FilledButton.styleFrom(backgroundColor: kBluePrimary), child: const Text('Sair', style: TextStyle(color: Colors.white))),
        ],
      ),
    );
    if (leave == true) await SystemNavigator.pop();
    return false;
  }

  Future<String> _fetchShortTitleFromWatch(String videoId) async {
    try {
      final res = await http
          .get(
            Uri.parse('https://www.youtube.com/watch?v=$videoId'),
            headers: const {'Accept-Language': 'pt-PT,pt;q=0.9,en;q=0.8'},
          )
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final ogMatch = RegExp(
          r'''<meta\s+property=["']og:title["']\s+content=["']([^"']+)["']''',
          caseSensitive: false,
        ).firstMatch(res.body);
        if (ogMatch != null) {
          final cand = _decodeHtmlEntities(ogMatch.group(1) ?? '').trim();
          if (cand.isNotEmpty && cand.toLowerCase() != 'youtube') {
            return cand;
          }
        }
        final titleMatch = RegExp(
          r'<title>([^<]+)</title>',
          caseSensitive: false,
        ).firstMatch(res.body);
        if (titleMatch != null) {
          var cand = _decodeHtmlEntities(titleMatch.group(1) ?? '').trim();
          cand = cand.replaceAll(
              RegExp(r'\s*-\s*YouTube$', caseSensitive: false), '');
          if (cand.isNotEmpty && cand.toLowerCase() != 'youtube') {
            return cand;
          }
        }
      }
    } catch (_) {}
    return '';
  }

  Future<List<KMTrack>> _fetchShorts() async {
    final out = <KMTrack>[];
    if (_ytKey.trim().isNotEmpty) {
      try {
        final r = await http
            .get(Uri.parse(
                'https://www.googleapis.com/youtube/v3/channels?part=contentDetails,snippet&forHandle=kmmusichits&key=${_ytKey.trim()}'))
            .timeout(const Duration(seconds: 5));
        if (r.statusCode == 200) {
          final items = json.decode(r.body)['items'] as List? ?? [];
          if (items.isNotEmpty) {
            final up = items.first['contentDetails']?['relatedPlaylists']
                    ?['uploads']
                ?.toString();
            if (up != null && up.isNotEmpty) {
              String? pageToken;
              final seenIds = <String>{};
              // Duas páginas de 50 dão até 100 Shorts recentes sem exceder
              // o limite máximo da YouTube Data API por pedido.
              for (var page = 0; page < 2; page++) {
                final tokenParam = pageToken == null ? '' : '&pageToken=$pageToken';
                final pr = await http
                    .get(Uri.parse(
                        'https://www.googleapis.com/youtube/v3/playlistItems?part=snippet&playlistId=$up&maxResults=50$tokenParam&key=${_ytKey.trim()}'))
                    .timeout(const Duration(seconds: 8));
                if (pr.statusCode != 200) break;
                final body = json.decode(pr.body) as Map<String, dynamic>;
                for (final it in (body['items'] as List? ?? [])) {
                  final sn = it['snippet'] ?? {};
                  final vid = sn['resourceId']?['videoId']?.toString() ?? '';
                  if (vid.length == 11 && seenIds.add(vid)) {
                    const artist = 'Kabana Master Music';
                    out.add(KMTrack(
                      title: _cleanShortTitle('${sn['title'] ?? ''}', artist, out.length),
                      artist: artist,
                      coverUrl: '${sn['thumbnails']?['high']?['url'] ?? 'https://i.ytimg.com/vi/$vid/hqdefault.jpg'}',
                      isShort: true,
                      category: 'Shorts',
                      youtubeVideoId: vid,
                    ));
                  }
                }
                pageToken = body['nextPageToken']?.toString();
                if (pageToken == null || pageToken.isEmpty) break;
              }
            }
          }
        }
      } catch (_) {}
    }

    if (out.isEmpty) {
      try {
        final ch = await _yt.channels
            .getByHandle('@kmmusichits')
            .timeout(const Duration(seconds: 5));
        var n = 0;
        await for (final v in _yt.channels.getUploads(ch.id)) {
          n++;
          if ((v.duration?.inSeconds ?? 0) <= 180) {
            out.add(KMTrack(
              title: _cleanShortTitle(v.title, ch.title, out.length),
              artist: ch.title,
              coverUrl: v.thumbnails.highResUrl,
              isShort: true,
              category: 'Shorts',
              youtubeVideoId: v.id.value,
            ));
          }
          if (n >= 100) break;
        }
      } catch (_) {}
    }

    if (out.isEmpty) {
      final seen = <String>{};
      final ids = <String>[];
      try {
        final r = await http
            .get(
              Uri.parse('https://www.youtube.com/@kmmusichits/shorts'),
              headers: const {'Accept-Language': 'pt-PT,pt;q=0.9'},
            )
            .timeout(const Duration(seconds: 5));
        if (r.statusCode == 200) {
          for (final m
              in RegExp(r'/shorts/([A-Za-z0-9_-]{11})').allMatches(r.body)) {
            final id = m.group(1) ?? '';
            if (id.length == 11 && seen.add(id)) {
              ids.add(id);
              if (ids.length >= 80) break;
            }
          }
        }
      } catch (_) {}

      const artist = 'Kabana Master Music';
      final titles = await Future.wait(ids.map((id) async {
        try {
          final meta = await _yt.videos
              .get(id)
              .timeout(const Duration(seconds: 3));
          if (meta.title.trim().isNotEmpty) return meta.title.trim();
        } catch (_) {}
        return _fetchShortTitleFromWatch(id);
      }));

      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        out.add(KMTrack(
          title: _cleanShortTitle(titles[i], artist, out.length),
          artist: artist,
          coverUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
          isShort: true,
          category: 'Shorts',
          youtubeVideoId: id,
        ));
      }
    }
    return out;
  }

  Future<void> _openCollection(KMCollectionItem item) async {
    var tracks = <KMTrack>[];
    try {
      // As playlists da aba Charts vêm do Deezer; carregar a tracklist real.
      if (item.tracklistUrl != null &&
          item.tracklistUrl!.contains('api.deezer.com')) {
        tracks = await _fetchDeezerCollectionTracks(item, limit: 40);
      } else if (item.id.trim().isNotEmpty && !item.id.startsWith('MPREb')) {
        tracks = await _fetchYtPlaylistTracks(item.id, item.title, limit: 20);
      }
      if (tracks.isEmpty) {
        final sub = item.subtitle
            .replaceAll(
                RegExp(r'(Álbum|Album|Single|EP|Playlist)\s*[•·]\s*',
                    caseSensitive: false),
                '')
            .replaceAll(RegExp(r'\s*[•·]\s*\d{4}$'), '')
            .trim();
        tracks = await _searchYtMusicTracks('${item.title} $sub', limit: 15);
      }
    } catch (_) {}
    if (tracks.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Não foi possível carregar as músicas desta playlist. Tenta novamente.'),
        ));
      }
      return;
    }
    await _playAt(tracks, 0, title: item.title, collection: item);
  }

  List<KMTrack> _catalogTracksPool() {
    final out = <KMTrack>[];
    final seen = <String>{};
    for (final t in [
      ..._trendingTracks,
      ..._heardTracks,
      for (final b in _blocks) ...b.tracks,
    ]) {
      final key = (t.youtubeVideoId ?? t.favKey).trim();
      if (key.isNotEmpty && seen.add(key)) {
        out.add(t);
      }
    }
    return out;
  }

  List<KMCollectionItem> _catalogCollectionsPool() {
    final out = <KMCollectionItem>[];
    final seen = <String>{};
    for (final c in [
      ..._featuredPlaylists,
      ..._featuredArtists,
      ..._homeAlbums,
      for (final b in _blocks) ...b.collections,
      for (final b in _homeBlocks) ...b.collections,
    ]) {
      final key = c.favKey.trim();
      if (key.isNotEmpty && seen.add(key)) {
        out.add(c);
      }
    }
    return out;
  }

  void _focusSearchResult() {
    if (!mounted || !_focusSearchResultsWhenReady) return;
    _focusSearchResultsWhenReady = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tab != 1) return;
      if (_searchAlbums.isNotEmpty) {
        _searchAlbumResultFocus.requestFocus();
      } else if (_searchTracks.isNotEmpty) {
        _searchTrackResultFocus.requestFocus();
      } else {
        _searchFocus.requestFocus();
      }
    });
  }

  void _onSearch(String q) {
    _searchTimer?.cancel();
    final requestId = ++_searchRequestId;
    _searchTimer = Timer(const Duration(milliseconds: 240), () async {
      final clean = q.trim();
      if (clean.isEmpty) {
        if (mounted) {
          setState(() {
            _searchTracks = [];
            _searchAlbums = [];
            _searching = false;
          });
          _focusSearchResult();
        }
        return;
      }

      // Correspondência imediata com as faixas e coleções já carregadas nos Charts
      final lower = clean.toLowerCase();
      final localTracks = _catalogTracksPool()
          .where((t) =>
              t.title.toLowerCase().contains(lower) ||
              t.artist.toLowerCase().contains(lower) ||
              t.category.toLowerCase().contains(lower))
          .toList();
      final localCollections = _catalogCollectionsPool()
          .where((c) =>
              c.type == KMCollectionType.album &&
              (c.title.toLowerCase().contains(lower) ||
                  c.subtitle.toLowerCase().contains(lower)))
          .toList();

      if (mounted) {
        setState(() {
          _searchTracks = localTracks;
          _searchAlbums = localCollections;
          _searching = true;
        });
      }

      try {
        final res = await Future.wait([
          _searchYtMusicTracks('$clean official audio', limit: 14),
          _searchYtMusicTracks('$clean official music video', limit: 14),
          _searchYtMusicCollections(clean, KMCollectionType.album, limit: 12),
          _searchDeezerAlbums(clean, limit: 12),
        ]);
        if (!mounted || requestId != _searchRequestId) return;

        final mergedTracks = <KMTrack>[];
        final seenTracks = <String>{};
        for (final t in [...localTracks, ...(res[0] as List<KMTrack>), ...(res[1] as List<KMTrack>)]) {
          final key = (t.youtubeVideoId ?? t.favKey).trim();
          if (key.isNotEmpty && seenTracks.add(key)) {
            mergedTracks.add(t);
          }
        }

        final mergedCollections = <KMCollectionItem>[];
        final seenCols = <String>{};
        for (final c in [
          ...localCollections,
          ...(res[2] as List<KMCollectionItem>),
          ...(res[3] as List<KMCollectionItem>),
        ]) {
          final key = c.favKey.trim();
          if (key.isNotEmpty && seenCols.add(key)) {
            mergedCollections.add(c);
          }
        }

        setState(() {
          _searchTracks = mergedTracks;
          _searchAlbums = mergedCollections;
          _searching = false;
        });
        _focusSearchResult();
      } catch (_) {
        if (mounted && requestId == _searchRequestId) {
          setState(() => _searching = false);
          _focusSearchResult();
        }
      }
    });
  }

  String _cleanQuery(String input) {
    return input
        .replaceAll(
            RegExp(r'\((official.*?|audio|video|lyrics|hd|4k|remaster.*?)\)',
                caseSensitive: false),
            '')
        .replaceAll(
            RegExp(r'\[(official.*?|audio|video|lyrics|hd|4k)\]',
                caseSensitive: false),
            '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  String _normaliseVideoText(String value) {
    return _cleanQuery(value)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  int _scoreVideoCandidate(KMTrack track, yt.Video video) {
    if (video.isLive || !_isAllowedMusicVideoDuration(video.duration)) return -1000;
    final rawTitle = video.title.toLowerCase();
    final rawAuthor = video.author.toLowerCase();
    final wantedTitle = _normaliseVideoText(track.title);
    final wantedArtist = _normaliseVideoText(track.artist);
    final candidateTitle = _normaliseVideoText(video.title);
    final candidateAuthor = _normaliseVideoText(video.author);
    if (wantedTitle.isEmpty || candidateTitle.isEmpty) return -1000;

    // Nunca selecionar vídeos de letras, lyric channels, covers ou uploads de fãs.
    if (RegExp(r'\b(audio only|visualizer|reaction|fan.?made|fan edit|cover|karaoke|nightcore|slowed|reverb|sped up|live|concert|compilation|tutorial)\b')
        .hasMatch(rawTitle) ||
        RegExp(r'\b(fan.?made|fan edit|cover|karaoke|nightcore|slowed|reverb|sped up|reaction)\b')
            .hasMatch(rawAuthor)) return -1000;

    final titleWords = wantedTitle.split(' ').where((w) => w.length > 1).toSet();
    final candidateWords = candidateTitle.split(' ').where((w) => w.length > 1).toSet();
    final titleRatio = titleWords.isEmpty ? 0.0 :
        titleWords.intersection(candidateWords).length / titleWords.length;
    final titleExact = candidateTitle == wantedTitle ||
        candidateTitle.startsWith('$wantedTitle ') ||
        candidateTitle.contains(wantedTitle);
    final artistWords = wantedArtist.split(' ').where((w) => w.length > 1).toSet();
    final artistInTitle = artistWords.isNotEmpty &&
        artistWords.every((w) => candidateWords.contains(w));
    final artistInChannel = wantedArtist.isNotEmpty &&
        (candidateAuthor == wantedArtist ||
         candidateAuthor.contains(wantedArtist) ||
         artistWords.isNotEmpty && artistWords.every((w) => candidateAuthor.contains(w)));
    final vevoChannel = rawAuthor.contains('vevo') &&
        (artistInChannel || artistWords.any((w) => candidateAuthor.contains(w)));
    final artistOfficialChannel = artistInChannel &&
        (candidateAuthor == wantedArtist ||
         rawAuthor.contains('official') ||
         rawAuthor.contains('vevo'));
    final officialChannelEvidence = artistOfficialChannel || vevoChannel;
    if (!titleExact && titleRatio < 0.66) return -1000;
    if (!officialChannelEvidence && !artistInTitle) return -1000;
    if (!artistInTitle && !artistInChannel &&
        !candidateTitle.contains(wantedArtist)) return -1000;

    final officialVideo = RegExp(r'official music video|official video|music video|video oficial|videoclip oficial').hasMatch(rawTitle);
    final officialAudio = RegExp(r'official audio|audio oficial').hasMatch(rawTitle);
    final officialLyrics = RegExp(r'official lyrics|official lyric video|letra oficial').hasMatch(rawTitle);
    // Pontuar o videoclipe oficial acima de qualquer outro tipo de publicação.
    var score = titleExact ? 75 : (titleRatio * 58).round();
    if (artistInTitle) score += 22;
    if (artistInChannel) score += 35;
    if (vevoChannel) score += 24;
    if (officialVideo) score += 55;
    if (officialAudio) score += 45;
    if (officialLyrics) score += 35;
    if (!officialChannelEvidence && artistInTitle) score -= 18;
    if (rawTitle.contains('4k') || rawTitle.contains('hd')) score += 2;
    return score;
  }

  Future<String?> _findMatchingVideoId(KMTrack track) async {
    final ids = await _findMatchingVideoIds(track);
    return ids.isEmpty ? null : ids.first;
  }

  Future<List<String>> _findMatchingVideoIdsWithNewPipe(
      KMTrack track, {bool broadSearch = true}) async {
    final artist = _cleanQuery(track.artist);
    final title = _cleanQuery(track.title);
    if (artist.isEmpty || title.isEmpty) return <String>[];

    final queries = track.isShort
        ? ['$artist $title official short', '$artist $title short']
        : [
            // Audio is the first target; video and lyrics are fallbacks.
            '$artist $title official audio',
            '$artist $title official music video',
            if (broadSearch) '$artist $title official lyrics',
            if (broadSearch) '$artist $title',
          ];
    final selectedQueries = broadSearch ? queries : queries.take(2).toList();

    Future<List<Map<String, dynamic>>> search(String query) async {
      try {
        final raw = await _newPipeChannel.invokeMethod<List<dynamic>>(
          'searchYouTube',
          {'query': query, 'limit': 14},
        ).timeout(const Duration(seconds: 5));
        return (raw ?? const <dynamic>[])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }

    // Search official-audio and official-video variants concurrently, with
    // a hard upper bound so one stalled endpoint cannot freeze playback.
    final resultSets = await Future.wait(selectedQueries.map(search))
        .timeout(const Duration(seconds: 6), onTimeout: () => <List<Map<String, dynamic>>>[]);
    final ranked = <String, MapEntry<int, int>>{};
    var order = 0;
    for (final results in resultSets) {
      for (final item in results) {
        final id = (item['id'] ?? '').toString().trim();
        final rawCandidateTitle = (item['title'] ?? '').toString();
        final candidateTitle = _cleanQuery(rawCandidateTitle);
        final uploader = _cleanQuery((item['uploader'] ?? '').toString());
        final durationSeconds = (item['durationSeconds'] as num?)?.toInt() ?? 0;
        if (RegExp(r'\b(live|concert|fan.?edit|fan.?made|cover|karaoke|nightcore|slowed|reverb|sped up|reaction|compilation|remix)\b', caseSensitive: false).hasMatch(rawCandidateTitle) ||
            RegExp(r'\b(fan.?made|fan.?edit|cover|karaoke|reaction)\b', caseSensitive: false).hasMatch(uploader)) {
          order++;
          continue;
        }
        if (durationSeconds <= 0 || durationSeconds > 600) { order++; continue; }
        if (id.isEmpty || candidateTitle.isEmpty) {
          order++;
          continue;
        }
        final titleMatches = candidateTitle.contains(title) ||
            title.contains(candidateTitle);
        final artistInTitle = candidateTitle.contains(artist);
        final artistInUploader = uploader.contains(artist);
        if (!titleMatches || (!artistInTitle && !artistInUploader)) {
          order++;
          continue;
        }
        var score = candidateTitle == title ? 85 : 65;
        if (artistInTitle) score += 22;
        if (artistInUploader) score += 35;
        if (RegExp(r'official audio|audio oficial').hasMatch(candidateTitle)) score += 60;
        if (RegExp(r'official music video|official video|music video|video oficial').hasMatch(candidateTitle)) score += 45;
        if (RegExp(r'official lyrics|official lyric video|letra oficial').hasMatch(candidateTitle)) score += 35;
        if (RegExp(r'podcast|interview|movie|film|trailer|reaction|cover|karaoke|live|concert|compilation').hasMatch(candidateTitle)) score -= 100;
        final previous = ranked[id];
        final adjusted = score + (previous == null ? 0 : 7);
        if (previous == null || adjusted > previous.key) {
          ranked[id] = MapEntry(adjusted, order);
        }
        order++;
      }
    }
    final candidates = ranked.entries.toList()
      ..sort((a, b) {
        final byScore = b.value.key.compareTo(a.value.key);
        return byScore != 0 ? byScore : a.value.value.compareTo(b.value.value);
      });
    return candidates.take(8).map((entry) => entry.key).toList();
  }

  String _officialVideoKey(KMTrack track) =>
      '${track.artist.toLowerCase().trim()}__${track.title.toLowerCase().trim()}';

  Future<String?> _findOfficialArtistVideoId(KMTrack track) async {
    final artist = _normaliseVideoText(track.artist);
    final title = _normaliseVideoText(track.title);
    if (artist.isEmpty || title.isEmpty) return null;
    final queries = [
      '${track.artist} ${track.title} official music video',
      '${track.artist} ${track.title} official video latest',
    ];
    Future<List<Map<String, dynamic>>> search(String query) async {
      try {
        final raw = await _newPipeChannel.invokeMethod<List<dynamic>>(
          'searchYouTube', {'query': query, 'limit': 20},
        ).timeout(const Duration(seconds: 10));
        return (raw ?? const <dynamic>[])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }

    final sets = await Future.wait(queries.map(search));
    final candidates = <String, int>{};
    for (final item in sets.expand((items) => items)) {
      final id = (item['id'] ?? '').toString().trim();
      final rawTitle = (item['title'] ?? '').toString();
      final rawUploader = (item['uploader'] ?? '').toString();
      final candidateTitle = _normaliseVideoText(rawTitle);
      final uploader = _normaliseVideoText(rawUploader);
      final duration = (item['durationSeconds'] as num?)?.toInt() ?? 0;
      if (id.length != 11 || duration <= 0 || duration > 600) continue;
      if (RegExp(r'\b(live|concert|fan.?edit|fan.?made|cover|karaoke|remix|nightcore|slowed|reverb|reaction|compilation|visualizer|audio only)\b',
          caseSensitive: false).hasMatch(rawTitle)) continue;
      final titleWords = title.split(' ').where((w) => w.length > 1).toSet();
      final candidateWords = candidateTitle.split(' ').where((w) => w.length > 1).toSet();
      if (titleWords.isEmpty ||
          titleWords.intersection(candidateWords).length / titleWords.length < 0.75) continue;
      final artistWords = artist.split(' ').where((w) => w.length > 1).toList();
      final artistOnChannel = artistWords.isNotEmpty &&
          artistWords.every((word) => uploader.contains(word));
      if (!artistOnChannel) continue;
      final officialVideoLabel = RegExp(
        r'official music video|official video|video oficial|videoclip oficial',
        caseSensitive: false,
      ).hasMatch(rawTitle);
      final officialChannelLabel = RegExp(r'\b(official|vevo)\b',
        caseSensitive: false).hasMatch(rawUploader);
      // Exigir o canal/página do próprio artista e uma publicação identificada como vídeo oficial.
      if (!officialVideoLabel && !officialChannelLabel && uploader != artist) continue;
      var score = 100;
      if (officialVideoLabel) score += 45;
      if (officialChannelLabel) score += 25;
      if (uploader == artist) score += 15;
      final previousScore = candidates[id] ?? 0;
      if (score > previousScore) candidates[id] = score;
    }
    if (candidates.isEmpty) return null;
    final ranked = candidates.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ranked.first.key;
  }


  Future<String?> _findFallbackMusicVideoId(KMTrack track) async {
    final artist = _normaliseVideoText(track.artist);
    final title = _normaliseVideoText(track.title);
    if (artist.isEmpty || title.isEmpty) return null;
    final queries = [
      '${track.artist} ${track.title} music video',
      '${track.artist} ${track.title} official video',
      '${track.artist} ${track.title} video',
    ];
    Future<List<Map<String, dynamic>>> search(String query) async {
      try {
        final raw = await _newPipeChannel.invokeMethod<List<dynamic>>(
          'searchYouTube', {'query': query, 'limit': 20},
        ).timeout(const Duration(seconds: 10));
        return (raw ?? const <dynamic>[])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }
    final resultSets = await Future.wait(queries.map(search));
    final titleWords = title.split(' ').where((word) => word.length > 1).toSet();
    final artistWords = artist.split(' ').where((word) => word.length > 1).toList();
    final ranked = <String, int>{};
    for (final item in resultSets.expand((items) => items)) {
      final id = (item['id'] ?? '').toString().trim();
      final rawTitle = (item['title'] ?? '').toString();
      final rawUploader = (item['uploader'] ?? '').toString();
      final candidateTitle = _normaliseVideoText(rawTitle);
      final uploader = _normaliseVideoText(rawUploader);
      final duration = (item['durationSeconds'] as num?)?.toInt() ?? 0;
      if (id.length != 11 || duration < 30 || duration > 600) continue;
      if (RegExp(
        r'\b(live|concert|fan.?edit|fan.?made|cover|karaoke|remix|nightcore|slowed|reverb|reaction|compilation|visualizer|official audio|audio only|lyrics?)\b',
        caseSensitive: false,
      ).hasMatch(rawTitle)) continue;
      final candidateWords = candidateTitle.split(' ').where((word) => word.length > 1).toSet();
      if (titleWords.isEmpty ||
          titleWords.intersection(candidateWords).length / titleWords.length < 0.65) continue;
      final artistMatches = artistWords.where(
        (word) => candidateTitle.contains(word) || uploader.contains(word),
      ).length;
      if (artistWords.isNotEmpty && artistMatches < artistWords.length) continue;
      var score = 50 + artistMatches * 8;
      if (RegExp(r'\b(official|vevo)\b', caseSensitive: false).hasMatch(rawUploader)) {
        score += 30;
      }
      if (RegExp(r'official music video|official video|music video|video oficial',
          caseSensitive: false).hasMatch(rawTitle)) score += 25;
      final previous = ranked[id] ?? 0;
      if (score > previous) ranked[id] = score;
    }
    if (ranked.isEmpty) return null;
    final ordered = ranked.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ordered.first.key;
  }

  Future<void> _prefetchOfficialArtistVideo(KMTrack track, int seq) async {
    final key = _officialVideoKey(track);
    if (_officialVideoIdCache.containsKey(key)) return;
    final id = await _findOfficialArtistVideoId(track);
    if (id != null && id.isNotEmpty && mounted && seq == _playSeq) {
      _officialVideoIdCache[key] = id;
    }
  }

  Future<List<String>> _findMatchingVideoIds(KMTrack track, {bool broadSearch = true}) async {
    // Start both providers together. A slow NewPipe response must not block
    // youtube_explode from finding a playable alternative (or vice versa).
    final newPipeFuture = _findMatchingVideoIdsWithNewPipe(
      track, broadSearch: broadSearch)
        .timeout(const Duration(seconds: 10), onTimeout: () => <String>[]);

    final youtubeFuture = () async {
      final artist = _cleanQuery(track.artist);
      final title = _cleanQuery(track.title);
      if (artist.isEmpty || title.isEmpty) return <String>[];

      Future<List<yt.Video>> searchQuery(String query) async {
        try {
          final results = await _yt.search.search(query)
              .timeout(const Duration(seconds: 9));
          return results.take(20).toList();
        } catch (_) {
          return <yt.Video>[];
        }
      }

      final allQueries = track.isShort
          ? ['$artist $title official short', '$artist $title short']
          : [
              '$artist $title official audio',
              '$artist $title official music video',
              if (broadSearch) '$artist $title official lyrics',
              if (broadSearch) '$artist $title',
            ];
      final queries = broadSearch ? allQueries : allQueries.take(2).toList();
      final resultSets = await Future.wait(queries.map(searchQuery));
      final ranked = <String, MapEntry<int, int>>{};
      var order = 0;
      for (final results in resultSets) {
        for (final video in results) {
          final id = video.id.value;
          final score = _scoreVideoCandidate(track, video);
          if (score > -500) {
            final previous = ranked[id];
            final adjusted = score + (previous == null ? 0 : 7);
            if (previous == null || adjusted > previous.key) {
              ranked[id] = MapEntry(adjusted, order);
            }
          }
          order++;
        }
      }
      final candidates = ranked.entries.toList()
        ..sort((a, b) {
          final byScore = b.value.key.compareTo(a.value.key);
          return byScore != 0 ? byScore : a.value.value.compareTo(b.value.value);
        });
      return candidates.take(8).map((entry) => entry.key).toList();
    }().timeout(const Duration(seconds: 10), onTimeout: () => <String>[]);

    final sources = await Future.wait<List<String>>([newPipeFuture, youtubeFuture]);
    final combined = <String>[];
    // Keep NewPipe's official-channel scoring first, then append independent
    // youtube_explode alternatives in case the first stream is unavailable.
    for (final id in [...sources[0], ...sources[1]]) {
      if (id.isNotEmpty && !combined.contains(id)) combined.add(id);
    }
    return combined.take(12).toList();
  }

  Future<String?> _resolveStreamUrl(KMTrack t,
      {bool forceRefresh = false,
      yt.VideoQuality maxQuality = yt.VideoQuality.high720}) async {
    if (forceRefresh) {
      return _resolveStreamUrlInternal(t,
          forceRefresh: true, maxQuality: maxQuality);
    }
    final key = '${t.youtubeVideoId ?? ''}__${t.title.toLowerCase().trim()}__${t.artist.toLowerCase().trim()}';
    final pending = _streamResolveJobs[key];
    if (pending != null) return pending;
    final job = _resolveStreamUrlInternal(t, maxQuality: maxQuality);
    _streamResolveJobs[key] = job;
    try {
      return await job;
    } finally {
      if (identical(_streamResolveJobs[key], job)) _streamResolveJobs.remove(key);
    }
  }

  Future<String?> _resolveYoutubeExplodeStreamUrl(
      String videoId, {
        yt.VideoQuality maxQuality = yt.VideoQuality.high720,
      }) async {
    final manifest = await _yt.videos.streamsClient.getManifest(videoId)
        .timeout(const Duration(seconds: 8));
    final muxed = manifest.muxed
        .where((stream) => stream.videoQuality.index <= maxQuality.index)
        .toList()
      ..sortByVideoQuality();
    final hlsStreams = manifest.streams
        .whereType<yt.HlsMuxedStreamInfo>()
        .where((stream) =>
            stream.videoQuality.index <= yt.VideoQuality.high720.index)
        .toList()
      ..sortByVideoQuality();
    final url = muxed.isNotEmpty
        ? muxed.first.url.toString()
        : (hlsStreams.isNotEmpty ? hlsStreams.first.url.toString() : '');
    return url.isEmpty ? null : url;
  }

  Future<String?> _resolveStreamUrlInternal(KMTrack t,
      {bool forceRefresh = false,
      yt.VideoQuality maxQuality = yt.VideoQuality.high720}) async {
    var vid = t.youtubeVideoId;
    final queryKey =
        '${t.title.toLowerCase().trim()}__${t.artist.toLowerCase().trim()}';
    if (forceRefresh && t.youtubeVideoId != null) {
      // Renova apenas o URL/manifesto: o ID do vídeo continua válido,
      // por isso não é necessário repetir a pesquisa no YouTube.
      _streamCache.remove(t.youtubeVideoId);
      _streamCacheAt.remove(t.youtubeVideoId);
    }
    if (vid == null || vid.isEmpty) vid = _idCache[queryKey];
    if (vid == null || vid.isEmpty) {
      vid = await _findMatchingVideoId(t)
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
      if (vid != null && vid.isNotEmpty) {
        _idCache[queryKey] = vid;
        t.youtubeVideoId = vid;
        unawaited(_savePlaybackCache());
      }
    }
    if (vid == null || vid.isEmpty) return null;
    t.youtubeVideoId = vid;

    final cachedUrl = forceRefresh ? null : _streamCache[vid];
    final cachedAt = _streamCacheAt[vid];
    if (cachedUrl != null && cachedUrl.isNotEmpty && cachedAt != null &&
        DateTime.now().difference(cachedAt) < const Duration(minutes: 30)) {
      return cachedUrl;
    }
    _streamCache.remove(vid);
    _streamCacheAt.remove(vid);

    // NewPipe Extractor é a primeira opção para obter uma stream reproduzível.
    // Para música/VOD preferimos um stream muxed direto (áudio + vídeo),
    // evitando manifests HLS de live que podem não servir para videoclipes.
    try {
      final maxHeight = maxQuality == yt.VideoQuality.medium480 ? 480 : 1080;
      final extracted = await _newPipeChannel.invokeMapMethod<String, dynamic>(
        'extractYouTubeStream',
        {
          'videoId': vid,
          'maxHeight': maxHeight,
          'preferHls': false,
        },
      ).timeout(const Duration(seconds: 12));
      final newPipeUrl = (extracted?['url'] ?? '').toString().trim();
      if (newPipeUrl.isNotEmpty &&
          (newPipeUrl.startsWith('https://') || newPipeUrl.startsWith('http://'))) {
        _streamCache[vid] = newPipeUrl;
        _streamCacheAt[vid] = DateTime.now();
        return newPipeUrl;
      }
    } catch (_) {
      // Se o extractor não responder ou não conseguir extrair, manter o
      // youtube_explode_dart atual como fallback de compatibilidade.
    }

    try {
      final url = await _resolveYoutubeExplodeStreamUrl(
        vid,
        maxQuality: maxQuality,
      );
      if (url == null || url.isEmpty) return null;
      _streamCache[vid] = url;
      _streamCacheAt[vid] = DateTime.now();
      return url;
    } catch (_) {
      _streamCache.remove(vid);
      _streamCacheAt.remove(vid);
      return null;
    }
  }


  void _startNativeStatePolling() {
    _nativeStateTimer?.cancel();
    _nativeStateTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (!mounted || _cur?.isShort == true) return;
      try {
        final s = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (s == null || !mounted) return;
        final ready = s['ready'] == true;
        final buffering = s['buffering'] == true;
        final wantsPlayback = s['playWhenReady'] == true;
        final positionMs = (s['positionMs'] as num?)?.toDouble() ?? 0;
        final durationMs = (s['durationMs'] as num?)?.toDouble() ?? 0;
        setState(() {
          _nativeReady = ready;
          _nativePlaying = s['playing'] == true;
          _nativeBuffering = buffering;
          _nativePositionMs = positionMs;
          _nativeDurationMs = (s['durationMs'] as num?)?.toDouble() ?? 0;
          if (ready) _loadingPlayer = false;
        });
        if (ready && durationMs > 0 &&
            durationMs - positionMs <= 30000 &&
            !_nextPrefetchNearEndTriggered) {
          _nextPrefetchNearEndTriggered = true;
          if (_qIdx >= 0 && _qIdx + 1 < _queue.length) {
            _prefetchNext(_queue, _qIdx);
          } else if (_queue.length == 1 && _cur != null &&
              !_relatedQueuePreparing && !_relatedQueuePrepared) {
            unawaited(_continueWithRelated(_cur!, _playSeq, startPlayback: false));
          }
        }
        if (!buffering || !wantsPlayback) {
          _nativeBufferingSince = null;
        } else {
          _nativeBufferingSince ??= DateTime.now();
          final stalledFor = DateTime.now().difference(_nativeBufferingSince!);
          if (stalledFor >= const Duration(seconds: 10) &&
              !_nativeBufferRecoveryUsed && !_nativeBufferRecoveryRunning) {
            final track = _cur;
            if (track != null && (track.youtubeVideoId ?? '').isNotEmpty) {
              _nativeBufferRecoveryUsed = true;
              _nativeBufferRecoveryRunning = true;
              unawaited(_recoverNativeBuffer(track, _playSeq, positionMs.round()));
            }
          }
        }
        if (s['ended'] == true && !_advancingOnEnd && _qIdx >= 0) {
          if (_qIdx + 1 < _queue.length) {
            _advancingOnEnd = true;
            final q = _queue; final next = _qIdx + 1; final title = _qTitle;
            scheduleMicrotask(() { if (mounted) _playAt(q, next, title: title); });
          } else if (_queue.length == 1 && _cur != null &&
              !_relatedQueuePreparing && !_relatedQueuePrepared) {
            _advancingOnEnd = true;
            final endedTrack = _cur!;
            final seq = _playSeq;
            scheduleMicrotask(() => _continueWithRelated(endedTrack, seq));
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _continueWithRelated(KMTrack track, int seq,
      {bool startPlayback = true}) async {
    if (!mounted || seq != _playSeq || _cur?.favKey != track.favKey ||
        _relatedQueuePreparing || _relatedQueuePrepared) return;
    _relatedQueuePreparing = true;
    try {
      final artist = track.artist.trim();
      final category = track.category.trim();
      final queries = <String>[
        if (artist.isNotEmpty) 'artist:"$artist"',
        if (artist.isNotEmpty && category.isNotEmpty) '$artist $category',
        if (artist.isNotEmpty) artist,
      ];
      final seen = <String>{track.favKey};
      final related = <KMTrack>[];
      for (final query in queries) {
        final data = await _deezerGet('search', query: {'q': query, 'limit': '30'});
        if (!mounted || seq != _playSeq) return;
        final matches = _mapDeezerTracks((data?['data'] as List?) ?? const [], 'Relacionadas · $artist');
        for (final item in matches) {
          if (seen.add(item.favKey)) related.add(item);
        }
        if (related.length >= 12) break;
      }
      if (!mounted || seq != _playSeq) return;
      final sameArtist = related.where((item) =>
        item.artist.toLowerCase().trim() == artist.toLowerCase()).toList();
      final otherRelated = related.where((item) =>
        item.artist.toLowerCase().trim() != artist.toLowerCase()).toList();
      final ordered = [...sameArtist, ...otherRelated].take(12).toList();
      if (ordered.isEmpty) {
        if (startPlayback) {
          _relatedQueuePrepared = true;
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Não foram encontradas músicas relacionadas para continuar.'),
            duration: Duration(seconds: 3),
          ));
        }
        // If the early prefetch found nothing, allow one fresh attempt at track end.
        return;
      }
      final nextQueue = <KMTrack>[track, ...ordered];
      setState(() {
        _queue = nextQueue;
        _relatedQueuePrepared = true;
      });
      _prefetchNext(nextQueue, 0);
      if (startPlayback) {
        await _playAt(nextQueue, 1, title: 'A seguir · $artist');
      } else {
        try {
          final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
          if (mounted && seq == _playSeq && state?['ended'] == true) {
            await _playAt(nextQueue, 1, title: 'A seguir · $artist');
          }
        } catch (_) {}
      }
    } catch (_) {
      if (startPlayback && mounted && seq == _playSeq) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Não foi possível preparar músicas relacionadas.'),
          duration: Duration(seconds: 3),
        ));
      }
    } finally {
      if (seq == _playSeq) _relatedQueuePreparing = false;
    }
  }

  Future<void> _recoverNativeBuffer(KMTrack track, int seq, int resumeAtMs) async {
    try {
      // A stream URL can expire mid-playback. Re-extract the same video and
      // resume near the previous position instead of leaving the player stuck.
      await _newPipeChannel.invokeMethod('stopNative');
      if (!mounted || seq != _playSeq) return;
      await _startAudioOnly(track.youtubeVideoId!, seq,
          startPositionMs: resumeAtMs);
    } catch (_) {
      // Keep the current queue and allow the user to retry manually.
    } finally {
      _nativeBufferRecoveryRunning = false;
      _nativeBufferingSince = null;
    }
  }

  Future<bool> _startAudioOnly(String videoId, int seq,
      {int startPositionMs = 0, bool playWhenReady = true}) async {
    final cached = _nativeAudioCache.remove(videoId);
    var audioUrl = (cached?['audioUrl'] ?? '').toString().trim();
    var audioMimeType = (cached?['audioMimeType'] ?? '').toString();
    var usedCachedUrl = audioUrl.startsWith('http');
    var newPipeSource = false;

    Future<bool> tryAudioUrl(String url, String mimeType) async {
      if (!url.startsWith('http') || !mounted || seq != _playSeq) return false;
      try {
        await _newPipeChannel.invokeMethod('playAudioNative', {
          'audioUrl': url,
          'audioMimeType': mimeType,
          'title': _cur?.title ?? 'KM Music',
          'artist': _cur?.artist ?? '',
          'startPositionMs': startPositionMs,
          'playWhenReady': playWhenReady,
        }).timeout(const Duration(seconds: 10));
        if (!mounted || seq != _playSeq) return false;
        return await _waitForNativeReady(seq);
      } catch (_) {
        return false;
      }
    }

    // A pre-fetched URL may have expired. If it fails, stop that source and
    // resolve a fresh URL for the same video before switching providers.
    if (usedCachedUrl && await tryAudioUrl(audioUrl, audioMimeType)) {
      _currentAudioStream = {'audioUrl': audioUrl, 'audioMimeType': audioMimeType};
      _musicVideoMode = false;
      _startNativeStatePolling();
      return true;
    }
    if (usedCachedUrl) {
      try { await _newPipeChannel.invokeMethod('stopNative'); } catch (_) {}
      audioUrl = '';
      audioMimeType = '';
    }

    // Start the independent youtube_explode fallback while NewPipe resolves.
    // This layered approach avoids waiting for one extractor to fail before
    // preparing the alternative source.
    final fallbackManifestFuture = () async {
      try {
        return await _yt.videos.streamsClient
            .getManifest(videoId)
            .timeout(const Duration(seconds: 10));
      } catch (_) {
        return null;
      }
    }();

    if (!audioUrl.startsWith('http')) {
      try {
        final streams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
          'extractYouTubeAudio', {'videoId': videoId},
        ).timeout(const Duration(seconds: 10));
        audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
        audioMimeType = (streams?['audioMimeType'] ?? '').toString();
        newPipeSource = audioUrl.startsWith('http');

        // NewPipe can expose several audio formats for the same video.
        // Try a small ranked set instead of trusting a single URL/codec.
        final rawCandidates = streams?['audioCandidates'];
        final candidates = rawCandidates is List
            ? rawCandidates.whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item)).toList()
            : <Map<String, dynamic>>[];
        if (candidates.isEmpty && audioUrl.startsWith('http')) {
          candidates.add({'audioUrl': audioUrl, 'audioMimeType': audioMimeType});
        }
        for (final candidate in candidates.take(5)) {
          if (!mounted || seq != _playSeq) return false;
          final candidateUrl = (candidate['audioUrl'] ?? '').toString().trim();
          final candidateMime = (candidate['audioMimeType'] ?? '').toString();
          if (await tryAudioUrl(candidateUrl, candidateMime)) {
            _currentAudioStream = {
              'audioUrl': candidateUrl,
              'audioMimeType': candidateMime,
            };
            _musicVideoMode = false;
            _startNativeStatePolling();
            return true;
          }
          try { await _newPipeChannel.invokeMethod('stopNative'); } catch (_) {}
        }
      } catch (_) {
        audioUrl = '';
      }
    }

    if (newPipeSource) {
      try { await _newPipeChannel.invokeMethod('stopNative'); } catch (_) {}
    }

    // Independent fallback: try a stable high-quality audio-only stream.
    final manifest = await fallbackManifestFuture;
    if (manifest != null) {
      final sorted = manifest.audioOnly.toList()
        ..sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
      final stableQuality = sorted.where((stream) =>
          stream.bitrate.bitsPerSecond >= 128000 &&
          stream.bitrate.bitsPerSecond <= 192000).toList();
      final candidates = (stableQuality.isNotEmpty ? stableQuality : sorted).take(3);
      for (final stream in candidates) {
        if (!mounted || seq != _playSeq) return false;
        final fallbackUrl = stream.url.toString();
        if (await tryAudioUrl(fallbackUrl, '')) {
          _currentAudioStream = {'audioUrl': fallbackUrl, 'audioMimeType': ''};
          _musicVideoMode = false;
          _startNativeStatePolling();
          return true;
        }
        try { await _newPipeChannel.invokeMethod('stopNative'); } catch (_) {}
      }
    }

    return false;
  }

  Future<bool> _waitForNativeReady(int seq) async {
    // Use one real deadline. The old 40 x 1.5s RPC loop could leave the UI
    // spinning for over a minute before it ever reached another source.
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      if (!mounted || seq != _playSeq) return false;
      final state = await _newPipeChannel
          .invokeMapMethod<String, dynamic>('nativeState')
          .timeout(const Duration(milliseconds: 900));
      final error = (state?['error'] ?? '').toString();
      if (error.isNotEmpty) return false;
      if (state?['ready'] == true) {
        if (mounted && seq == _playSeq) {
          setState(() {
            _nativeReady = true;
            _nativePlaying = state?['playing'] == true;
            _nativeBuffering = false;
            _nativePositionMs = (state?['positionMs'] as num?)?.toDouble() ?? 0;
            _nativeDurationMs = (state?['durationMs'] as num?)?.toDouble() ?? 0;
            _loadingPlayer = false;
          });
        }
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  Future<void> _toggleMusicVideo() async {
    final track = _cur;
    if (track == null || track.isShort) return;
    final seq = _playSeq;
    Map<String, dynamic>? currentState;
    try {
      currentState = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
    } catch (_) {}
    if (!mounted || seq != _playSeq) return;
    var resumeAt = (currentState?['positionMs'] as num?)?.toInt() ??
        _nativePositionMs.round();
    var wasPlaying = (currentState?['playing'] as bool?) ?? _nativePlaying;

    Future<void> refreshAudioPlaybackState() async {
      try {
        final latest = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
        final position = (latest?['positionMs'] as num?)?.toInt();
        if (position != null) resumeAt = position;
        final playing = latest?['playing'];
        if (playing is bool) wasPlaying = playing;
      } catch (_) {}
    }

    Future<void> refreshPositionOnly() async {
      try {
        final latest = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
        final position = (latest?['positionMs'] as num?)?.toInt();
        if (position != null && position > 0) resumeAt = position;
      } catch (_) {}
    }

    if (_musicVideoMode) {
      final audio = _currentAudioStream;
      if (audio == null) return;
      try {
        setState(() => _loadingPlayer = true);
        await _newPipeChannel.invokeMethod('playAudioNative', {
          'audioUrl': audio['audioUrl'],
          'audioMimeType': audio['audioMimeType'] ?? '',
          'title': track.title,
          'artist': track.artist,
          'startPositionMs': resumeAt,
          'playWhenReady': wasPlaying,
        }).timeout(const Duration(seconds: 8));
        if (!mounted || seq != _playSeq) return;
        setState(() {
          _musicVideoMode = false;
          _loadingPlayer = false;
        });
        await _waitForNativeReady(seq);
      } catch (_) {
        if (mounted && seq == _playSeq) setState(() => _loadingPlayer = false);
      }
      return;
    }

    setState(() => _loadingPlayer = true);
    var nativePlaybackReplaced = false;

    Future<void> restoreAudio() async {
      if (!nativePlaybackReplaced) return;
      await refreshPositionOnly();
      final audio = _currentAudioStream;
      if (audio == null) return;
      try {
        await _newPipeChannel.invokeMethod('playAudioNative', {
          'audioUrl': audio['audioUrl'],
          'audioMimeType': audio['audioMimeType'] ?? '',
          'startPositionMs': resumeAt,
          'playWhenReady': wasPlaying,
        }).timeout(const Duration(seconds: 8));
        await _waitForNativeReady(seq);
      } catch (_) {}
      nativePlaybackReplaced = false;
    }

    Future<bool> startVideo(Map<String, dynamic> streams) async {
      if (!mounted || seq != _playSeq) return false;
      final videoWidth = (streams['width'] as num?)?.toDouble() ?? 0;
      final videoHeight = (streams['height'] as num?)?.toDouble() ?? 0;
      final detectedAspect = videoWidth > 0 && videoHeight > 0
          ? (videoWidth / videoHeight).clamp(0.45, 3.2).toDouble()
          : 16 / 9;
      try {
        await _newPipeChannel.invokeMethod('playNative', {
          'videoUrl': streams['videoUrl'],
          'audioUrl': (streams['audioUrl'] ?? '').toString(),
          'videoMimeType': (streams['videoMimeType'] ?? '').toString(),
          'audioMimeType': (streams['audioMimeType'] ?? '').toString(),
          'title': track.title,
          'artist': track.artist,
          'startPositionMs': resumeAt,
          'playWhenReady': wasPlaying,
        }).timeout(const Duration(seconds: 8));
        nativePlaybackReplaced = true;
        final ready = await _waitForNativeReady(seq);
        if (!ready) return false;
        if (mounted && seq == _playSeq) {
          setState(() {
            _musicVideoMode = true;
            _musicVideoAspectRatio = detectedAspect;
            _loadingPlayer = false;
            _playerControlsVisible = false;
          });
          _playerControlsHideTimer?.cancel();
        }
        nativePlaybackReplaced = false;
        return true;
      } catch (_) {
        return false;
      }
    }

    try {
      final officialKey = _officialVideoKey(track);
      final officialVideoId = _officialVideoIdCache[officialKey] ??
          await _findOfficialArtistVideoId(track).timeout(
            const Duration(seconds: 12), onTimeout: () => null);
      if (!mounted || seq != _playSeq) return;
      if (officialVideoId != null && officialVideoId.isNotEmpty) {
        _officialVideoIdCache[officialKey] = officialVideoId;
        // The official upload is always attempted first.
        Map<String, dynamic>? officialStreams;
        try {
          officialStreams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
            'extractYouTubeStreams',
            {'videoId': officialVideoId, 'maxHeight': 2160},
          ).timeout(const Duration(seconds: 18));
        } catch (_) {}
        final officialUrl = (officialStreams?['videoUrl'] ?? '').toString().trim();
        if (officialUrl.startsWith('http')) {
          await refreshAudioPlaybackState();
        }
        if (officialUrl.startsWith('http') &&
            await startVideo(Map<String, dynamic>.from(officialStreams!))) {
          return;
        }
        // If the official stream itself failed, resume audio before fallback search.
        await restoreAudio();
      }

      // Fallback lookup and extraction happen while the original audio/lyrics play.
      final fallbackId = await _findFallbackMusicVideoId(track).timeout(
        const Duration(seconds: 12), onTimeout: () => null);
      if (!mounted || seq != _playSeq) return;
      if (fallbackId != null && fallbackId.isNotEmpty &&
          fallbackId != officialVideoId) {
        try {
          final fallbackStreams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
            'extractYouTubeStreams',
            {'videoId': fallbackId, 'maxHeight': 2160},
          ).timeout(const Duration(seconds: 18));
          final fallbackUrl = (fallbackStreams?['videoUrl'] ?? '').toString().trim();
          if (fallbackUrl.startsWith('http')) {
            await refreshAudioPlaybackState();
          }
          if (fallbackUrl.startsWith('http') &&
              await startVideo(Map<String, dynamic>.from(fallbackStreams!))) {
            return;
          }
        } catch (_) {}
      }
      await restoreAudio();
      throw StateError('Não foi encontrado um vídeo compatível para esta música.');
    } catch (_) {
      await restoreAudio();
      if (mounted && seq == _playSeq) {
        setState(() {
          _musicVideoMode = false;
          _loadingPlayer = false;
          _playerControlsVisible = false;
        });
        _playerControlsHideTimer?.cancel();
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('O vídeo não está disponível. A música continua em áudio.'),
          duration: Duration(seconds: 3),
        ));
      }
    }
  }

  void _handleMusicMediaTap() {
    if (_musicVideoMode) {
      unawaited(_openMusicVideoFullscreen());
    } else {
      _revealPlayerControls();
    }
  }

  Future<void> _openMusicVideoFullscreen() async {
    if (!mounted || !_musicVideoMode || _musicVideoFullscreen) return;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    setState(() => _musicVideoFullscreen = true);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    try {
      await Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 160),
          reverseTransitionDuration: const Duration(milliseconds: 130),
          pageBuilder: (routeContext, animation, secondaryAnimation) =>
              WillPopScope(
            onWillPop: () async {
              Navigator.of(routeContext).pop();
              return false;
            },
            child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                const AndroidView(viewType: 'km.exoplayer/player'),
                Positioned(
                  top: 8, left: 16, right: 16,
                  child: Row(children: [
                    Expanded(child: Text(
                      _cur == null ? 'KM' : _cur!.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 15,
                        fontWeight: FontWeight.w700,
                        shadows: [Shadow(color: Colors.black, blurRadius: 8)]),
                    )),
                    Material(
                      color: const Color(0xCC101010),
                      shape: const CircleBorder(),
                      child: IconButton(
                        autofocus: true,
                        tooltip: 'Voltar ao leitor',
                        onPressed: () => Navigator.of(routeContext).maybePop(),
                        icon: const Icon(Icons.fullscreen_exit_rounded,
                          color: Colors.white, size: 28),
                      ),
                    ),
                  ]),
                ),
              ],
            ),
          )),
          transitionsBuilder: (_, animation, secondaryAnimation, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
    } finally {
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual, overlays: SystemUiOverlay.values);
      if (mounted) setState(() => _musicVideoFullscreen = false);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  Future<void> _musicPauseOrResume() async {
    if (_nativePlaying) {
      await _newPipeChannel.invokeMethod('pauseNative');
    } else {
      await _newPipeChannel.invokeMethod('resumeNative');
    }
    if (mounted) setState(() {});
  }

  void _prefetchNext(List<KMTrack> list, int idx) {
    // Antecipar pesquisa e URL de stream das duas faixas seguintes.
    if (list.isEmpty) return;
    final upcoming = list.skip(idx + 1).take(2).toList();
    unawaited(() async {
      for (final next in upcoming) {
        if (!mounted) return;
        final key =
            '${next.title.toLowerCase().trim()}__${next.artist.toLowerCase().trim()}';
        var videoId = next.youtubeVideoId;
        if (videoId == null || videoId.isEmpty) {
          videoId = _idCache[key];
        }
        if (videoId == null || videoId.isEmpty) {
          try {
            final ids = await _findMatchingVideoIds(next, broadSearch: false)
                .timeout(const Duration(seconds: 14), onTimeout: () => <String>[]);
            if (ids.isNotEmpty) videoId = ids.first;
          } catch (_) {}
        }
        if (videoId == null || videoId.isEmpty) continue;
        if (_nativeAudioCache.containsKey(videoId)) continue;
        next.youtubeVideoId = videoId;
        _idCache[key] = videoId;
        unawaited(_savePlaybackCache());
        // Pre-extract only audio for the next track. Video remains on-demand.
        unawaited(() async {
          try {
            final audio = await _newPipeChannel.invokeMapMethod<String, dynamic>(
              'extractYouTubeAudio', {'videoId': videoId},
            ).timeout(const Duration(seconds: 15));
            if (audio != null && (audio['audioUrl'] ?? '').toString().startsWith('http')) {
              _nativeAudioCache[videoId!] = Map<String, dynamic>.from(audio);
            }
          } catch (_) {}
        }());
      }
    }());
  }

  Future<void> _prepareYoutubeEmbed(String videoId, int seq, {required bool loop}) async {
    final controller = WebViewController();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0xFF000000));
    await controller.addJavaScriptChannel('KMPlayer', onMessageReceived: (message) {
      _onYoutubeEmbedMessage(message.message, seq, loop);
    });
    if (controller.platform is AndroidWebViewController) {
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }

    final html = '''<!doctype html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<style>html,body,#player{margin:0;padding:0;width:100%;height:100%;overflow:hidden;background:#000}iframe{position:absolute;inset:0;width:100%;height:100%;border:0}</style>
</head><body><div id="player"></div><script>
var player;
function onYouTubeIframeAPIReady(){
 player=new YT.Player('player',{width:'100%',height:'100%',videoId:'$videoId',
  playerVars:{autoplay:1,controls:0,modestbranding:1,rel:0,playsinline:1,fs:0,disablekb:1,iv_load_policy:3,loop:${loop ? 1 : 0},playlist:'$videoId',origin:'https://www.youtube.com'},
  events:{onReady:function(e){KMPlayer.postMessage('ready');e.target.playVideo();},
   onStateChange:function(e){KMPlayer.postMessage('state:'+e.data);},
   onError:function(e){KMPlayer.postMessage('error:'+e.data);}}
 });
}
setInterval(function(){try{if(player&&player.getCurrentTime){KMPlayer.postMessage('time:'+player.getCurrentTime()+'|'+player.getDuration());}}catch(e){}},500);
</script><script src="https://www.youtube.com/iframe_api"></script></body></html>''';

    if (!mounted || seq != _playSeq) return;
    _youtubeEmbedController = controller;
    _youtubeEmbedVideoId = videoId;
    _youtubeEmbedReady = false;
    _youtubeEmbedPlaying = false;
    _youtubeEmbedBuffering = true;
    _youtubeEmbedPositionMs = 0;
    _youtubeEmbedDurationMs = 0;
    setState(() {});
    await controller.loadHtmlString(html, baseUrl: 'https://www.youtube.com');
  }

  void _onYoutubeEmbedMessage(String message, int seq, bool loop) {
    if (!mounted || seq != _playSeq) return;
    if (message == 'ready') {
      setState(() {
        _youtubeEmbedReady = true;
        _youtubeEmbedBuffering = false;
        _loadingPlayer = false;
      });
      unawaited(_youtubeEmbedController?.runJavaScript('player.playVideo();') ?? Future<void>.value());
      if (_lyricsEnabled && _syncedLyrics.isNotEmpty) _startLyricsTicker();
      return;
    }
    if (message.startsWith('state:')) {
      final state = int.tryParse(message.substring(6)) ?? -1;
      setState(() {
        _youtubeEmbedPlaying = state == 1;
        _youtubeEmbedBuffering = state == 3;
      });
      if (state == 0 && _youtubeEmbedReady && !loop && !_advancingOnEnd &&
          _qIdx >= 0 && _qIdx + 1 < _queue.length) {
        _advancingOnEnd = true;
        scheduleMicrotask(() {
          if (mounted && seq == _playSeq) _playAt(_queue, _qIdx + 1, title: _qTitle);
        });
      }
      return;
    }
    if (message.startsWith('time:')) {
      final parts = message.substring(5).split('|');
      if (parts.length == 2) {
        final position = (double.tryParse(parts[0]) ?? 0) * 1000;
        final duration = (double.tryParse(parts[1]) ?? 0) * 1000;
        if ((position - _youtubeEmbedPositionMs).abs() >= 300 || duration != _youtubeEmbedDurationMs) {
          setState(() {
            _youtubeEmbedPositionMs = position;
            _youtubeEmbedDurationMs = duration;
          });
        }
      }
      return;
    }
    if (message.startsWith('error:')) {
      final code = message.substring(6);
      if (_youtubeEmbedCandidateIndex + 1 < _youtubeEmbedCandidates.length) {
        _youtubeEmbedCandidateIndex++;
        final nextId = _youtubeEmbedCandidates[_youtubeEmbedCandidateIndex];
        final track = _cur;
        if (track != null) {
          track.youtubeVideoId = nextId;
          _idCache['${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}'] = nextId;
        }
        unawaited(_prepareYoutubeEmbed(nextId, seq, loop: loop));
      } else {
        setState(() { _youtubeEmbedReady = false; _youtubeEmbedBuffering = false; _loadingPlayer = false; });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('O YouTube não permitiu incorporar este vídeo (código $code).'),
          duration: const Duration(seconds: 4),
        ));
      }
    }
  }

  void _shuffleRelatedTracks() {
    if (_queue.length < 3 || _qIdx < 0 || _qIdx >= _queue.length - 1) return;

    if (_queueShuffled && _originalQueue != null) {
      final restored = _originalQueue!;
      final restoredIndex = restored.indexWhere((t) => t.favKey == _cur?.favKey);
      setState(() {
        _queue = restored;
        _qIdx = restoredIndex >= 0 ? restoredIndex : _qIdx;
        _queueShuffled = false;
        _originalQueue = null;
      });
      _prefetchNext(_queue, _qIdx);
      return;
    }

    final original = List<KMTrack>.from(_queue);
    final shuffled = List<KMTrack>.from(_queue);
    final firstUpcoming = _qIdx + 1;
    final random = math.Random();

    // Mantém as faixas já ouvidas e a atual; mistura apenas as seguintes.
    for (var i = shuffled.length - 1; i > firstUpcoming; i--) {
      final j = firstUpcoming + random.nextInt(i - firstUpcoming + 1);
      final item = shuffled[i];
      shuffled[i] = shuffled[j];
      shuffled[j] = item;
    }

    setState(() {
      _originalQueue = original;
      _queue = shuffled;
      _queueShuffled = true;
    });
    _prefetchNext(_queue, _qIdx);
  }

  void _watchPlaybackController(
      VideoPlayerController controller, KMTrack track, int seq) {
    controller.addListener(() {
      if (!mounted || _vc != controller || seq != _playSeq) return;
      final value = controller.value;
      if (!_dragging) setState(() {});

      if (value.isBuffering && value.isPlaying &&
          !track.isShort && !_bufferRecoveryUsed &&
          !_bufferRecoveryRunning) {
        _bufferingRecoveryTimer ??= Timer(const Duration(seconds: 9), () {
          if (mounted && _vc == controller && seq == _playSeq &&
              controller.value.isBuffering && controller.value.isPlaying) {
            unawaited(_recoverFromLongBuffer(controller, track, seq));
          }
        });
      } else if (!value.isBuffering) {
        _bufferingRecoveryTimer?.cancel();
        _bufferingRecoveryTimer = null;
      }

      final ended = value.isCompleted;
      if (ended && !_advancingOnEnd && !track.isShort &&
          _qIdx >= 0 && _qIdx + 1 < _queue.length) {
        _advancingOnEnd = true;
        final nextIndex = _qIdx + 1;
        final activeQueue = _queue;
        final activeTitle = _qTitle;
        scheduleMicrotask(() {
          if (mounted && _vc == controller && seq == _playSeq) {
            _playAt(activeQueue, nextIndex, title: activeTitle);
          }
        });
      }
    });
  }

  Future<void> _recoverFromLongBuffer(
      VideoPlayerController oldController, KMTrack track, int seq) async {
    if (_bufferRecoveryRunning || _bufferRecoveryUsed ||
        !mounted || _vc != oldController || seq != _playSeq) return;
    _bufferRecoveryRunning = true;
    _bufferRecoveryUsed = true;
    final resumeAt = oldController.value.position;
    final shouldPlay = oldController.value.isPlaying;
    VideoPlayerController? replacement;
    try {
      final url = await _resolveStreamUrl(
        track,
        forceRefresh: true,
        maxQuality: yt.VideoQuality.medium480,
      ).timeout(const Duration(seconds: 14));
      if (url == null || url.isEmpty || !mounted ||
          seq != _playSeq || _vc != oldController) return;

      replacement = VideoPlayerController.networkUrl(
        Uri.parse(url),
        httpHeaders: const {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Mobile Safari/537.36',
          'Referer': 'https://www.youtube.com/',
          'Origin': 'https://www.youtube.com',
        },
        videoPlayerOptions: VideoPlayerOptions(
          allowBackgroundPlayback: false,
        ),
      );
      await replacement.initialize().timeout(const Duration(seconds: 20));
      if (!mounted || seq != _playSeq || _vc != oldController) {
        await replacement.dispose();
        return;
      }
      final duration = replacement.value.duration;
      final safePosition = resumeAt < duration
          ? resumeAt
          : Duration.zero;
      await replacement.seekTo(safePosition);
      _vc = replacement;
      _watchPlaybackController(replacement, track, seq);
      if (shouldPlay) await replacement.play();
      await oldController.dispose();
    } catch (_) {
      if (replacement != null) {
        if (_vc == replacement) _vc = oldController;
        await replacement.dispose();
      }
    } finally {
      _bufferRecoveryRunning = false;
      _bufferingRecoveryTimer?.cancel();
      _bufferingRecoveryTimer = null;
      if (mounted && seq == _playSeq) setState(() {});
    }
  }

  Future<void> _playAt(List<KMTrack> list, int idx,
      {String? title, KMCollectionItem? collection}) async {
    if (idx < 0 || idx >= list.length) return;
    final keepShuffle = identical(list, _queue) && _queueShuffled;
    await _tvScreenKey.currentState?.stopPlayback();
    _nativeStateTimer?.cancel();
    _playerControlsHideTimer?.cancel();
    _playerControlsHideTimer = null;
    _miniPlayerControlsHideTimer?.cancel();
    _miniPlayerControlsHideTimer = null;
    _miniPlayerControlsVisible = true;
    unawaited(_newPipeChannel.invokeMethod('stopNative').catchError((_) {}));
    _currentAudioStream = null;
    _musicVideoMode = false;
    _nativeReady = false; _nativePlaying = false; _nativeBuffering = false;
    _nativePositionMs = 0; _nativeDurationMs = 0;
    _musicWasPlayingBeforeTv = false;
    final seq = ++_playSeq;
    _bufferingRecoveryTimer?.cancel();
    _bufferRecoveryUsed = false;
    _bufferRecoveryRunning = false;
    _nativeBufferingSince = null;
    _nativeBufferRecoveryUsed = false;
    _nativeBufferRecoveryRunning = false;
    _advancingOnEnd = false;
    _nextPrefetchNearEndTriggered = false;
    _relatedQueuePreparing = false;
    _relatedQueuePrepared = false;
    final track = list[idx];
    _lyricsTicker?.cancel();
    _syncedLyrics.clear();
    _activeLyricIndex = -1;
    setState(() {
      if (!keepShuffle) { _queueShuffled = false; _originalQueue = null; }
      _queue = list;
      _qIdx = idx;
      _cur = track;
      if (collection != null) { _activeCollection = collection; }
      else if (title != null && title.isNotEmpty) { _activeCollection = null; }
      if (title != null && title.isNotEmpty) _qTitle = title;
      _loadingPlayer = true;
      _dragging = false;
      _minimized = false;
      _playerControlsVisible = false;
      _dragMs = 0;
      _lyricsEnabled = false;
      _musicVideoMode = false;
      _musicVideoFullscreen = false;
      _musicVideoAspectRatio = 16 / 9;
      _currentAudioStream = null;
      _youtubeEmbedController = null;
      _youtubeEmbedVideoId = null;
      _youtubeEmbedReady = false;
      _youtubeEmbedPlaying = false;
      _youtubeEmbedBuffering = true;
      _youtubeEmbedPositionMs = 0;
      _youtubeEmbedDurationMs = 0;
    });
    _recordHeardTrack(track);
    if (track.coverUrl.isNotEmpty) {
      unawaited(precacheImage(
        CachedNetworkImageProvider(track.coverUrl),
        context,
      ).catchError((_) {}));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_relatedTracksScroll.hasClients) return;
      final target = (idx * 62.0).clamp(0.0, _relatedTracksScroll.position.maxScrollExtent);
      _relatedTracksScroll.animateTo(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    });

    final oldVc = _vc;
    _vc = null;
    if (oldVc != null) unawaited(oldVc.dispose());

    try {
      final queryKey = '${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}';
      final cachedId = (track.youtubeVideoId?.trim().isNotEmpty == true)
          ? track.youtubeVideoId!.trim() : _idCache[queryKey];
      List<String> ids = <String>[];
      // A known YouTube ID is the fastest and most reliable lookup. Do not
      // block playback by repeating a search before trying a cached match.
      if (cachedId != null && cachedId.isNotEmpty) ids.add(cachedId);
      if (ids.isEmpty) {
        final quickMatches = await _findMatchingVideoIds(track, broadSearch: false)
            .timeout(const Duration(seconds: 7), onTimeout: () => <String>[]);
        for (final id in quickMatches) { if (!ids.contains(id)) ids.add(id); }
      }
      if (ids.isEmpty) {
        ids = await _findMatchingVideoIds(track, broadSearch: true)
            .timeout(const Duration(seconds: 9), onTimeout: () => <String>[]);
      }
      if (!mounted || seq != _playSeq) return;
      if (ids.isEmpty) {
        throw StateError('Não foi encontrada uma versão de áudio correspondente no YouTube.');
      }
      _youtubeEmbedCandidates = ids;
      _youtubeEmbedCandidateIndex = 0;
      track.youtubeVideoId = ids.first;
      _idCache[queryKey] = ids.first;
      unawaited(_savePlaybackCache());

      if (!track.isShort) {
        Object? lastError;
        var started = false;
        final videoFallbackIds = <String>[...ids.take(3)];
        for (final videoId in ids.take(3)) {
          if (!mounted || seq != _playSeq) return;
          track.youtubeVideoId = videoId;
          _idCache[queryKey] = videoId;
          try {
            if (await _startAudioOnly(videoId, seq)) {
              started = true;
              break;
            }
            lastError = StateError('O stream de áudio não ficou pronto.');
          } catch (error) {
            lastError = error;
          }
        }
        if (!started) {
          final broaderIds = await _findMatchingVideoIds(track, broadSearch: true)
              .timeout(const Duration(seconds: 9), onTimeout: () => <String>[]);
          final extraIds = broaderIds.where((id) => !ids.contains(id)).take(3).toList();
          videoFallbackIds.addAll(extraIds);
          for (final videoId in extraIds) {
            if (!mounted || seq != _playSeq) return;
            track.youtubeVideoId = videoId;
            _idCache[queryKey] = videoId;
            try {
              if (await _startAudioOnly(videoId, seq)) { started = true; break; }
              lastError = StateError('A fonte alternativa não forneceu áudio reproduzível.');
            } catch (error) { lastError = error; }
          }
        }
        if (!started) {
          // Última alternativa: se nenhum áudio isolado for acessível,
          // reproduzir a stream de vídeo com áudio (muxed ou áudio/vídeo
          // separados) em vez de deixar a música sem reprodução.
          for (final videoId in videoFallbackIds.take(6)) {
            if (!mounted || seq != _playSeq) return;
            try {
              final streams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
                'extractYouTubeStreams',
                {'videoId': videoId, 'maxHeight': 2160},
              ).timeout(const Duration(seconds: 18));
              final videoUrl = (streams?['videoUrl'] ?? '').toString().trim();
              if (!videoUrl.startsWith('http')) continue;
              final audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
              final videoMime = (streams?['videoMimeType'] ?? '').toString();
              final audioMime = (streams?['audioMimeType'] ?? '').toString();
              await _newPipeChannel.invokeMethod('playNative', {
                'videoUrl': videoUrl,
                'audioUrl': audioUrl,
                'videoMimeType': videoMime,
                'audioMimeType': audioMime,
                'title': track.title,
                'artist': track.artist,
                'startPositionMs': 0,
                'playWhenReady': true,
                'startMediaService': true,
              }).timeout(const Duration(seconds: 10));
              if (!await _waitForNativeReady(seq)) {
                await _newPipeChannel.invokeMethod('stopNative').catchError((_) {});
                continue;
              }
              final width = (streams?['width'] as num?)?.toDouble() ?? 0;
              final height = (streams?['height'] as num?)?.toDouble() ?? 0;
              if (!mounted || seq != _playSeq) return;
              track.youtubeVideoId = videoId;
              _currentAudioStream = audioUrl.startsWith('http')
                  ? {'audioUrl': audioUrl, 'audioMimeType': audioMime}
                  : null;
              setState(() {
                _musicVideoMode = true;
                _musicVideoAspectRatio = width > 0 && height > 0
                    ? (width / height).clamp(0.5, 2.4).toDouble()
                    : 16 / 9;
                _nativeReady = true;
                _loadingPlayer = false;
                _playerControlsVisible = false;
              });
              started = true;
              break;
            } catch (error) {
              lastError = error;
              await _newPipeChannel.invokeMethod('stopNative').catchError((_) {});
            }
          }
        }
        if (!started) {
          throw StateError(lastError?.toString() ??
              'Não foi possível iniciar áudio ou vídeo para esta música.');
        }
        unawaited(_savePlaybackCache());
        _prefetchNext(_queue, _qIdx);
        // Pré-carregar o vídeo oficial em segundo plano, sem bloquear a reprodução.
        unawaited(_prefetchOfficialArtistVideo(track, seq));
        return;
      }
      await _prepareYoutubeEmbed(ids.first, seq, loop: true);
    } catch (error) {
      if (mounted && seq == _playSeq) {
        setState(() {
          _youtubeEmbedBuffering = false;
          _loadingPlayer = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error is StateError ? error.message : 'Não foi possível abrir o vídeo do YouTube.'),
          duration: const Duration(seconds: 4),
        ));
      }
    } finally {
      if (seq == _playSeq && mounted) setState(() => _loadingPlayer = false);
    }
  }

  void _closePlayer() {
    _playSeq++;
    _playerControlsHideTimer?.cancel();
    _playerControlsHideTimer = null;
    _miniPlayerControlsHideTimer?.cancel();
    _miniPlayerControlsHideTimer = null;
    _nativeStateTimer?.cancel(); _nativeStateTimer = null;
    unawaited(_newPipeChannel.invokeMethod('stopNative').catchError((_) {}));
    _bufferingRecoveryTimer?.cancel();
    _bufferingRecoveryTimer = null;
    _youtubeEmbedController = null;
    _youtubeEmbedVideoId = null;
    _currentAudioStream = null;
    _musicVideoMode = false;
    _youtubeEmbedReady = false;
    _youtubeEmbedPlaying = false;
    _youtubeEmbedBuffering = false;
    _youtubeEmbedPositionMs = 0;
    _youtubeEmbedDurationMs = 0;
    final oldVc = _vc;
    _vc = null;
    if (oldVc != null) {
      unawaited(oldVc.dispose());
    }
    if (mounted) {
      setState(() {
        _cur = null;
        _queue = [];
        _activeCollection = null;
        _qIdx = -1;
        _qTitle = '';
        _loadingPlayer = false;
        _minimized = false;
      });
    }
  }

  Future<void> _exitTvApp() async {
    _closePlayer();
    try {
      await SystemNavigator.pop();
    } catch (_) {}
    if (Platform.isAndroid) {
      exit(0);
    }
  }

  String _fmt(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _nativeStateTimer?.cancel();
    unawaited(_newPipeChannel.invokeMethod('stopNative').catchError((_) {}));
    _bufferingRecoveryTimer?.cancel();
    _bufferingRecoveryTimer = null;
    _lyricsTicker?.cancel();
    _playerControlsHideTimer?.cancel();
    _playerControlsHideTimer = null;
    _miniPlayerControlsHideTimer?.cancel();
    _miniPlayerControlsHideTimer = null;
    _playerEventsChannel.setMethodCallHandler(null);
    _anim.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _searchAlbumResultFocus.dispose();
    _searchTrackResultFocus.dispose();
    _favAlbumFocus.dispose();
    _videoFocusNode.dispose();
    _playerControlsFocusNode.dispose();
    _backResetTimer?.cancel();
    _scrollCtrl.dispose();
    _relatedTracksScroll.dispose();
    _searchTimer?.cancel();
    _spotlightTimer?.cancel();
    _spotlightController.dispose();
    final oldVc = _vc;
    _vc = null;
    if (oldVc != null) {
      unawaited(oldVc.dispose());
    }
    _yt.close();
    super.dispose();
  }

  Widget _carouselItems({
    required String title,
    required List<KMCollectionItem> items,
    required bool tv,
    bool circle = false,
    bool favAlbum = false,
    bool autofocusFirst = false,
    FocusNode? firstItemFocusNode,
  }) {
    final w = tv ? 186.0 : 142.0;
    final art = tv ? 166.0 : 124.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 10),
          child: Row(
            children: [
              Text(title,
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: tv ? 19 : 16.5,
                      fontWeight: FontWeight.w800)),
              const SizedBox(width: 4),
              const Icon(Icons.chevron_right_rounded,
                  color: kBlueSoft, size: 20),
            ],
          ),
        ),
        if (items.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: kCardDark, borderRadius: BorderRadius.circular(14)),
            child: const Text('A carregar...',
                style: TextStyle(color: Colors.white54, fontSize: 12.5)),
          )
        else
          SizedBox(
            height: art + 58,
            child: ListView.builder(
              cacheExtent: w * 3,
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: items.length,
              itemBuilder: (_, i) {
                final it = items[i];
                final palette = _mediaPalette('${it.title}__${it.subtitle}__${it.coverUrl}');
                return Container(
                  width: w,
                  margin: const EdgeInsets.only(right: 14),
                  decoration: it.type == KMCollectionType.artist
                      ? null
                      : BoxDecoration(
                          borderRadius: BorderRadius.circular(circle ? art / 2 : 18),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              palette[0].withOpacity(0.20),
                              palette[1].withOpacity(0.15),
                              const Color(0xFF101014).withOpacity(0.96),
                            ],
                          ),
                          border: Border.all(color: palette[0].withOpacity(0.22)),
                          boxShadow: [
                            BoxShadow(
                              color: palette[0].withOpacity(0.10),
                              blurRadius: 16,
                              spreadRadius: 0.5,
                            ),
                          ],
                        ),
                  padding: const EdgeInsets.all(7),
                  child: Column(
                    crossAxisAlignment: circle
                        ? CrossAxisAlignment.center
                        : CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: art,
                        height: art,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: _CardBtn(
                                autofocus: autofocusFirst && i == 0,
                                focusNode: i == 0 ? firstItemFocusNode : null,
                                radius: circle ? art / 2 : 14,
                                onTap: () => _openCollection(it),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(
                                      circle ? art / 2 : 13),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      CachedNetworkImage(imageUrl: 
                                        it.coverUrl,
                                        fit: BoxFit.cover,
                                        filterQuality: FilterQuality.medium,
                                        errorWidget: (_, __, ___) => DecoratedBox(
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              colors: [palette[0], palette[1]],
                                            ),
                                          ),
                                          child: const Icon(
                                            Icons.music_note_rounded,
                                            color: Colors.white70,
                                            size: 32,
                                          ),
                                        ),
                                      ),
                                      if (!circle)
                                        const DecoratedBox(
                                          decoration: BoxDecoration(
                                            gradient: LinearGradient(
                                              begin: Alignment.topCenter,
                                              end: Alignment.bottomCenter,
                                              colors: [
                                                Colors.transparent,
                                                Color(0x33000000),
                                                Color(0x66000000),
                                              ],
                                              stops: [0.45, 0.78, 1],
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (favAlbum && it.type == KMCollectionType.album)
                              Positioned(
                                top: 6,
                                right: 6,
                                child: _heart(_isFavAlbum(it),
                                    () => _toggleFavAlbum(it),
                                    size: 16),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(it.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign:
                              circle ? TextAlign.center : TextAlign.start,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800)),
                      if (it.subtitle.isNotEmpty)
                        Text(it.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign:
                                circle ? TextAlign.center : TextAlign.start,
                            style: TextStyle(
                                color: palette[0].withOpacity(0.9),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600)),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _carouselTracks({
    required String title,
    required List<KMTrack> tracks,
    required bool tv,
    required String queueTitle,
  }) {
    final w = tv ? 186.0 : 142.0;
    final art = tv ? 166.0 : 124.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: tv ? 19 : 16.5,
                        fontWeight: FontWeight.w800)),
              ),
              if (tracks.isNotEmpty)
                _CardBtn(
                  radius: 20,
                  onTap: () => _playAt(tracks, 0, title: queueTitle),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                        gradient: const LinearGradient(
                            colors: [kBluePrimary, kBlueDeep]),
                        borderRadius: BorderRadius.circular(20)),
                    child: const Text('Tocar tudo',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700)),
                  ),
                ),
            ],
          ),
        ),
        if (tracks.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: kCardDark, borderRadius: BorderRadius.circular(14)),
            child: const Text('A carregar músicas...',
                style: TextStyle(color: Colors.white54, fontSize: 12.5)),
          )
        else
          SizedBox(
            height: art + 62,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: tracks.length,
              itemBuilder: (_, i) {
                final t = tracks[i];
                final play = _cur == t;
                return Container(
                  width: w,
                  margin: const EdgeInsets.only(right: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: art,
                        height: art,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: _CardBtn(
                                radius: 16,
                                active: play,
                                onTap: () =>
                                    _playAt(tracks, i, title: queueTitle),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(15),
                                  child: CachedNetworkImage(imageUrl: t.coverUrl,
                                      fit: BoxFit.cover,
                                      errorWidget: (_, __, ___) => Container(
                                          color: const Color(0xFF0A1628),
                                          child: const Icon(
                                              Icons.music_note_rounded,
                                              color: kBlueSoft,
                                              size: 32))),
                                ),
                              ),
                            ),
                            Positioned(
                              top: 2,
                              right: 2,
                              child: Material(
                                color: kAmoledBlack.withOpacity(0.68),
                                shape: const CircleBorder(),
                                child: _trackMoreMenu(t),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: play ? kBlueSoft : Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700)),
                      Text(t.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white54, fontSize: 11)),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _trackList({
    required String title,
    required List<KMTrack> tracks,
    required bool tv,
    required String queueTitle,
    FocusNode? firstItemFocusNode,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(title,
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: tv ? 20 : 17.5,
                      fontWeight: FontWeight.w800)),
              if (tracks.isNotEmpty)
                _CardBtn(
                  radius: 22,
                  onTap: () => _playAt(tracks, 0, title: queueTitle),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                    decoration: BoxDecoration(
                        gradient: const LinearGradient(
                            colors: [kBluePrimary, kBlueDeep]),
                        borderRadius: BorderRadius.circular(22)),
                    child: const Text('Tocar tudo',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: tracks.length,
            itemBuilder: (_, i) {
              final t = tracks[i];
              final play = _cur == t;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: _CardBtn(
                  focusNode: i == 0 ? firstItemFocusNode : null,
                  radius: 14,
                  active: play,
                  onTap: () => _playAt(tracks, i, title: queueTitle),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(
                      color: play ? const Color(0xFF0A1D37) : kCardDark,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: CachedNetworkImage(imageUrl: t.coverUrl,
                              width: 46,
                              height: 46,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Container(
                                  width: 46, height: 46, color: Colors.white12)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(t.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: play ? kBlueSoft : Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13.5)),
                              Text(t.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      color: Colors.white54, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        _trackMoreMenu(t),
                        const SizedBox(width: 4),
                        _CardBtn(
                          radius: 22,
                          onTap: () => _playAt(tracks, i, title: queueTitle),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: play
                                ? _AudioWaveBars(
                                    anim: _anim,
                                    playing: _youtubeEmbedPlaying,
                                    bars: 4,
                                    height: 18,
                                  )
                                : const Icon(Icons.play_circle_fill_rounded,
                                    color: kBlueSoft, size: 25),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      );

  List<KMTopicBlock> _uniqueExploreSections() {
    final shown = <String>{
      ..._portugalArtists.map((x) => 'artist:${x.id}'),
      ..._worldArtists.map((x) => 'artist:${x.id}'),
      ..._portugalAlbums.map((x) => 'album:${x.id}'),
      ..._worldAlbums.map((x) => 'album:${x.id}'),
      ..._portugalPlaylists.map((x) => 'playlist:${x.id}'),
      ..._worldPlaylists.map((x) => 'playlist:${x.id}'),
    };
    final result = <KMTopicBlock>[];
    for (final section in _explorePlaylistSections) {
      final unique = section.collections.where((item) =>
        shown.add('${item.type.name}:${item.id}')).toList();
      if (unique.isNotEmpty) {
        result.add(KMTopicBlock(
          id: section.id, name: section.name,
          tracks: const [], collections: unique));
      }
    }
    return result;
  }

  Widget _homeView(bool tv) {
    final hasContent = _portugalTracks.isNotEmpty || _worldTracks.isNotEmpty ||
        _portugalArtists.isNotEmpty || _worldArtists.isNotEmpty ||
        _portugalAlbums.isNotEmpty || _worldAlbums.isNotEmpty ||
        _portugalPlaylists.isNotEmpty || _worldPlaylists.isNotEmpty ||
        _newReleaseAlbums.isNotEmpty ||
        _explorePlaylistSections.any((s) => s.collections.isNotEmpty);
    Widget trackRow(String title, List<KMTrack> tracks, String queue) =>
        _carouselTracks(title: title, tracks: tracks, tv: tv, queueTitle: queue);
    Widget collectionRow(String title, List<KMCollectionItem> items,
        {bool artists = false, bool albums = false}) =>
        _carouselItems(title: title, items: items, tv: tv,
            circle: artists, favAlbum: albums);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _spotlightPlaylistCard(tv),
        Padding(
          padding: const EdgeInsets.fromLTRB(3, 0, 3, 8),
          child: Row(
            children: [
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Descobrir música',
                    style: TextStyle(color: Colors.white,
                      fontSize: tv ? 25 : 22, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 4),
                  const Text('Seleção global, novidades e descobertas',
                    style: TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              )),
              _CardBtn(
                radius: 18,
                onTap: () { unawaited(_fetchCharts()); unawaited(_fetchExplorePlaylists()); },
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: kCardDark,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Colors.white10)),
                  child: Icon(Icons.refresh_rounded,
                    color: _refreshing ? Colors.white30 : Colors.white70, size: 19),
                ),
              ),
            ],
          ),
        ),
        if (_worldTracks.isNotEmpty) ...[
          const SizedBox(height: 27),
          trackRow('Top mundial · Músicas', _worldTracks, 'Top mundial · Deezer'),
        ],
        if (_worldArtists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Artistas populares no mundo', _worldArtists, artists: true),
        ],
        if (_worldAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Álbuns mais ouvidos no mundo', _worldAlbums, albums: true),
        ],
        if (_worldPlaylists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Playlists em destaque · Mundo', _worldPlaylists),
        ],
        if (_newReleaseAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Lançamentos recentes', _newReleaseAlbums, albums: true),
        ],
        // Mostrar apenas coleções ainda não apresentadas noutras secções,
        // evitando que a última faixa de Explorar repita artistas/álbuns/playlists.
        for (final section in _uniqueExploreSections())
          if (section.collections.isNotEmpty) ...[
            const SizedBox(height: 27),
            collectionRow(section.name, section.collections,
              artists: section.id.startsWith('genre-artists-'),
              albums: section.id.startsWith('genre-albums-')),
          ],
        if (!hasContent)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 38),
            child: Center(child: Column(children: [
              const CircularProgressIndicator(color: kBluePrimary),
              const SizedBox(height: 12),
              const Text('A carregar os tops e novidades do Deezer...',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
              const SizedBox(height: 12),
              TextButton(onPressed: () {
                unawaited(_fetchCharts()); unawaited(_fetchExplorePlaylists());
              }, child: const Text('Tentar novamente')),
            ])),
          ),
      ],
    );
  }

  int _spotlightPage = 0;

  Widget _spotlightPlaylistCard(bool tv) {
    if (tv) return _spotlightPlaylistCardTv(true);
    return _spotlightMobileCarousel();
  }

  Widget _spotlightMobileCarousel() {
    final playlist = _spotlightPlaylist;
    if (playlist == null) return const SizedBox.shrink();
    final tracks = _spotlightTracks;
    if (tracks.isEmpty) {
      return Container(
        margin: const EdgeInsets.only(bottom: 24),
        height: 300,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: kCardDark,
          borderRadius: BorderRadius.circular(24),
        ),
        child: const CircularProgressIndicator(color: kBluePrimary),
      );
    }
    final page = _spotlightPage.clamp(0, tracks.length - 1);
    final palette = _mediaPalette('${playlist.title}__${tracks[page].title}');
    return Container(
      margin: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 13),
            child: Row(
              children: [
                const Expanded(
                  child: Text('EM DESTAQUE',
                    style: TextStyle(color: Colors.white70, fontSize: 10,
                      letterSpacing: 1.8, fontWeight: FontWeight.w900)),
                ),
                Text(playlist.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 10,
                    fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final artHeight = (constraints.maxWidth * 1.02).clamp(280.0, 430.0);
              return SizedBox(
                height: artHeight,
                child: PageView.builder(
                  controller: _spotlightController,
                  itemCount: tracks.length,
                  physics: const BouncingScrollPhysics(),
                  onPageChanged: (index) {
                    if (mounted) setState(() => _spotlightPage = index);
                  },
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    final image = track.coverUrl.isNotEmpty
                        ? track.coverUrl : playlist.coverUrl;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1),
                      child: _CardBtn(
                        radius: 25,
                        autofocus: index == _spotlightPage,
                        onFocusChange: (focused) {
                          if (focused && mounted && _spotlightPage != index) {
                            setState(() => _spotlightPage = index);
                          }
                        },
                        onTap: () => _playAt(tracks, index,
                          title: playlist.title, collection: playlist),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(24),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              CachedNetworkImage(imageUrl: image, fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => Container(
                                  color: palette[1],
                                  child: const Icon(Icons.music_note_rounded,
                                    color: Colors.white70, size: 72),
                                )),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.black.withOpacity(0.02),
                                      Colors.transparent,
                                      Colors.black.withOpacity(0.28),
                                      Colors.black.withOpacity(0.88),
                                    ],
                                    stops: const [0, 0.38, 0.62, 1],
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 18, right: 16, bottom: 18,
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(track.artist.toUpperCase(),
                                            maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: Colors.white70,
                                              fontSize: 10, letterSpacing: 1.3,
                                              fontWeight: FontWeight.w800)),
                                          const SizedBox(height: 5),
                                          Text(track.title,
                                            maxLines: 2, overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: Colors.white,
                                              fontSize: 23, height: 1.05,
                                              fontWeight: FontWeight.w900)),
                                          const SizedBox(height: 5),
                                          Text('Mento · seleção Deezer',
                                            style: TextStyle(color: Colors.white.withOpacity(0.68),
                                              fontSize: 11)),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Container(
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(24),
                                      ),
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                                      child: const Row(mainAxisSize: MainAxisSize.min, children: [
                                        Icon(Icons.play_arrow_rounded, color: Colors.black, size: 18),
                                        SizedBox(width: 3),
                                        Text('Tocar', style: TextStyle(color: Colors.black,
                                          fontSize: 11, fontWeight: FontWeight.w900)),
                                      ]),
                                    ),
                                  ],
                                ),
                              ),
                              Positioned(
                                top: 14, right: 14,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacity(0.42),
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(color: Colors.white24),
                                  ),
                                  child: Text('${index + 1} / ${tracks.length}',
                                    style: const TextStyle(color: Colors.white,
                                      fontSize: 10, fontWeight: FontWeight.w800)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(tracks.length, (index) {
              final active = index == page;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                width: active ? 19 : 6,
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: active ? Colors.white : Colors.white.withOpacity(0.28),
                  borderRadius: BorderRadius.circular(8),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _spotlightPlaylistCardTv(bool tv) {
    final playlist = _spotlightPlaylist;
    final tracks = _spotlightTracks;
    if (playlist == null) return const SizedBox.shrink();
    if (tracks.isEmpty) {
      return Container(
        margin: const EdgeInsets.only(bottom: 24),
        height: 210,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: kCardDark,
          borderRadius: BorderRadius.circular(20),
        ),
        child: const CircularProgressIndicator(color: kBluePrimary),
      );
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(3, 0, 3, 12),
            child: Row(
              children: [
                const Expanded(
                  child: Text('EM DESTAQUE',
                    style: TextStyle(color: Colors.white70, fontSize: 11,
                      letterSpacing: 1.8, fontWeight: FontWeight.w900)),
                ),
                Text(playlist.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white54, fontSize: 11,
                    fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              // Cartões quadrados mais compactos para mostrar várias músicas no ecrã.
              final cardWidth = (constraints.maxWidth * 0.225).clamp(220.0, 280.0);
              final cardHeight = cardWidth;
              return SizedBox(
                height: cardHeight,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  itemCount: tracks.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    final image = track.coverUrl.isNotEmpty
                        ? track.coverUrl : playlist.coverUrl;
                    final palette = _mediaPalette('${track.title}__${track.artist}__${image}');
                    return SizedBox(
                      width: cardWidth,
                      height: cardHeight,
                      child: _CardBtn(
                        autofocus: index == 0,
                        onFocusChange: (focused) {
                          if (focused && mounted && _spotlightPage != index) {
                            setState(() => _spotlightPage = index);
                          }
                        },
                        radius: 18,
                        onTap: () => _playAt(tracks, index,
                          title: playlist.title, collection: playlist),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(17),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              CachedNetworkImage(imageUrl: image, fit: BoxFit.cover,
                                errorWidget: (_, __, ___) => Container(
                                  color: palette[1],
                                  child: const Icon(Icons.music_note_rounded,
                                    color: Colors.white70, size: 54),
                                )),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: [
                                      Colors.black.withOpacity(0.82),
                                      Colors.black.withOpacity(0.48),
                                      Colors.black.withOpacity(0.04),
                                    ],
                                    stops: const [0, 0.55, 1],
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 14,
                                right: 14,
                                top: 14,
                                bottom: 14,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisAlignment: MainAxisAlignment.end,
                                        children: [
                                          Text(track.artist.toUpperCase(),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white70,
                                              fontSize: 9,
                                              letterSpacing: 1.1,
                                              fontWeight: FontWeight.w800)),
                                          const SizedBox(height: 7),
                                          Text(track.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 17,
                                              height: 1.05,
                                              fontWeight: FontWeight.w900)),
                                          const SizedBox(height: 5),
                                          Text('Mento · seleção Deezer',
                                            style: TextStyle(
                                              color: Colors.white.withOpacity(0.72),
                                              fontSize: 9)),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: const BoxDecoration(
                                        color: Colors.white,
                                        shape: BoxShape.circle),
                                      child: const Icon(Icons.play_arrow_rounded,
                                        color: Colors.black, size: 25),
                                    ),
                                  ],
                                ),
                              ),
                              Positioned(
                                top: 12,
                                right: 14,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacity(0.48),
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(color: Colors.white24)),
                                  child: Text('${index + 1} / ${tracks.length}',
                                    style: const TextStyle(color: Colors.white,
                                      fontSize: 10, fontWeight: FontWeight.w800)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  void _resolveCoverPalette(String url) {
    if (url.isEmpty || url == _paletteCoverUrl) return;
    _paletteCoverUrl = url;
    // Evita manter as cores da música anterior durante a extração da nova capa.
    setState(() => _coverPalette = null);
    unawaited(() async {
      try {
        final scheme = await ColorScheme.fromImageProvider(
          provider: NetworkImage(url),
          brightness: Brightness.dark,
        ).timeout(const Duration(seconds: 5));
        if (!mounted || _paletteCoverUrl != url) return;
        setState(() {
          _coverPalette = [
            scheme.primary,
            scheme.secondary,
            scheme.surface,
          ];
        });
      } catch (_) {
        // Mantém a paleta de reserva caso a capa não esteja disponível.
      }
    }());
  }

  Widget _favoritesView(bool tv) {
    final total = _favAlbums.length + _favTracks.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          const Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('A tua biblioteca',
                  style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
              SizedBox(height: 4),
              Text('Tudo o que guardaste num só lugar',
                  style: TextStyle(color: Colors.white54, fontSize: 11)),
            ],
          )),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(20),
                border: Border.all(color: kBlueSoft.withOpacity(0.2))),
            child: Text('$total guardados',
                style: const TextStyle(color: kBlueSoft, fontSize: 11, fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 20),
        if (_favAlbums.isEmpty && _favTracks.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 34),
            decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withOpacity(0.06))),
            child: const Column(children: [
              Icon(Icons.favorite_border_rounded, color: kBlueSoft, size: 38),
              SizedBox(height: 12),
              Text('Ainda não tens favoritos',
                  style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
              SizedBox(height: 6),
              Text('Guarda músicas e álbuns através do menu de opções (⋯).',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, fontSize: 12)),
            ]),
          ),
        if (_favAlbums.isNotEmpty)
          FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: _carouselItems(title: 'Os meus álbuns', items: _favAlbums,
              tv: tv, favAlbum: true, autofocusFirst: tv,
              firstItemFocusNode: _favAlbumFocus),
          ),
        if (_favAlbums.isNotEmpty && _favTracks.isNotEmpty)
          const SizedBox(height: 26),
        if (_favTracks.isNotEmpty)
          _trackList(title: 'As minhas músicas', tracks: _favTracks,
              tv: tv, queueTitle: 'Favoritos'),
      ],
    );
  }

  double _mediaAspectRatio(KMTrack t, bool ready) {
    // O leitor incorporado do YouTube usa a área 16:9; Shorts mantêm o cartão vertical.
    return t.isShort ? 0.62 : (_musicVideoMode ? (16 / 9) : 1.0);
  }

  String _formatPlayerTime(double milliseconds) {
    final total = (milliseconds / 1000).floor();
    final minutes = total ~/ 60;
    final seconds = total % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  Widget _splitPlayerBody(BuildContext ctx, KMTrack t, bool playing, bool ready,
      int durMs, double maxMs, double posMs, {required bool horizontal}) {
    final ar = _mediaAspectRatio(t, ready);
    final lyricStart = _syncedLyrics.isEmpty ? 0
        : _activeLyricIndex.clamp(0, _syncedLyrics.length - 1).toInt();
    final lyricOffset = (lyricStart - 1).clamp(0, _syncedLyrics.length).toInt();
    final visibleLyrics = _syncedLyrics.skip(lyricOffset).take(5).toList();
    final activeLyricVisibleIndex = lyricStart - lyricOffset;
    final lyricPalette = _coverPalette ??
        _bluePalette('${t.coverUrl}__${t.title}__${t.artist}');
    final lyricsOverlay = AnimatedContainer(
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeInOutCubic,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [
            Color.lerp(lyricPalette[0], Colors.black, 0.86)!.withOpacity(0.88),
            Color.lerp(lyricPalette[1], Colors.black, 0.90)!.withOpacity(0.92),
            Colors.black.withOpacity(0.985),
          ],
        ),
      ),
      child: Stack(children: [
        // A capa original do single fica desfocada e discreta por trás das
        // letras, sem competir com a leitura do texto sincronizado.
        Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: 0.18,
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                child: CachedNetworkImage(
                  imageUrl: t.coverUrl,
                  fit: BoxFit.cover,
                  errorWidget: (_, __, ___) => const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: -90, right: -70,
          child: IgnorePointer(child: Container(
            width: 260, height: 260,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [kBluePrimary.withOpacity(0.22), Colors.transparent],
              ),
            ),
          )),
        ),
        Positioned.fill(
          child: Focus(
            autofocus: horizontal,
            canRequestFocus: true,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontal ? 24 : 18,
                vertical: horizontal ? 22 : 16,
              ),
              child: Column(children: [
                Row(children: [
                  const Icon(Icons.lyrics_rounded, color: kBlueSoft, size: 19),
                  const SizedBox(width: 8),
                  Expanded(child: Text(t.title, maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white,
                      fontWeight: FontWeight.w800, fontSize: 13))),
                ]),
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerLeft,
                  child: Text(t.artist, maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 10))),
                const SizedBox(height: 12),
                Expanded(child: Center(
                  child: _lyricsLoading
                    ? const CircularProgressIndicator(color: kBlueSoft)
                    : _syncedLyrics.isEmpty
                      ? const Text(
                          'Não há letras sincronizadas disponíveis para esta versão.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70, height: 1.5, fontSize: 13))
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < visibleLyrics.length; i++)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 7),
                                child: AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: i == activeLyricVisibleIndex ? Colors.white
                                      : Colors.white.withOpacity(
                                          i == activeLyricVisibleIndex - 1 ||
                                          i == activeLyricVisibleIndex + 1 ? 0.62 : 0.34),
                                    fontSize: horizontal
                                      ? (i == activeLyricVisibleIndex ? 23 : 15)
                                      : (i == activeLyricVisibleIndex ? 19 : 12),
                                    fontWeight: i == activeLyricVisibleIndex
                                      ? FontWeight.w900 : FontWeight.w500,
                                    height: 1.35,
                                    shadows: const [Shadow(color: Colors.black87, blurRadius: 12)],
                                  ),
                                  child: Text(visibleLyrics[i].text,
                                    maxLines: 2, overflow: TextOverflow.ellipsis),
                                ),
                              ),
                          ],
                        ),
                )),
              ]),
            ),
          ),
        ),
      ]),
    );
    final playerCard = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: LayoutBuilder(
        builder: (context, constraints) => Focus(
          autofocus: horizontal && _lyricsEnabled,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) {
              final key = event.logicalKey;
              final confirm = key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.numpadEnter ||
                  key == LogicalKeyboardKey.gameButtonA ||
                  key == LogicalKeyboardKey.space;
              final direction = key == LogicalKeyboardKey.arrowUp ||
                  key == LogicalKeyboardKey.arrowDown ||
                  key == LogicalKeyboardKey.arrowLeft ||
                  key == LogicalKeyboardKey.arrowRight;
              if (confirm || direction) {
                if (!_playerControlsVisible) {
                  _revealPlayerControls(focusPlay: true);
                  return KeyEventResult.handled;
                }
                _schedulePlayerControlsHide();
                if (!_playerControlsFocusNode.hasFocus) {
                  _playerControlsFocusNode.requestFocus();
                  return KeyEventResult.handled;
                }
              } else if (_playerControlsVisible) {
                _schedulePlayerControlsHide();
              }
            }
            return KeyEventResult.ignored;
          },
          child: Listener(
            onPointerDown: (_) => _revealPlayerControls(),
            child: MouseRegion(
              onEnter: (_) => _revealPlayerControls(),
              child: Stack(
            fit: StackFit.expand,
            children: [
              Container(color: Colors.black),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) =>
                    FadeTransition(opacity: animation, child: child),
                child: t.isShort && _youtubeEmbedController != null
                    ? Focus(
                        key: ValueKey<String>('km-youtube-embed-${_youtubeEmbedVideoId ?? ''}'),
                        focusNode: _videoFocusNode,
                        autofocus: horizontal,
                        onKeyEvent: (_, event) {
                          if (event is KeyDownEvent &&
                              (event.logicalKey == LogicalKeyboardKey.select ||
                               event.logicalKey == LogicalKeyboardKey.enter ||
                               event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                               event.logicalKey == LogicalKeyboardKey.gameButtonA ||
                               event.logicalKey == LogicalKeyboardKey.space)) {
                            _revealPlayerControls(focusPlay: true);
                            return KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _revealPlayerControls(),
                          child: WebViewWidget(controller: _youtubeEmbedController!),
                        ),
                      )
                    : (!t.isShort && _lyricsEnabled)
                        ? Container(
                            key: const ValueKey<String>('km-lyrics-media-hidden'),
                            color: Colors.black,
                          )
                        : (!t.isShort)
                        ? Focus(
                            key: ValueKey<String>('km-native-video-${t.youtubeVideoId ?? t.favKey}'),
                            focusNode: _videoFocusNode,
                            autofocus: horizontal,
                            onKeyEvent: (_, event) {
                              if (event is KeyDownEvent &&
                                  (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter ||
                                   event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA ||
                                   event.logicalKey == LogicalKeyboardKey.space)) {
                                if (_musicVideoMode) {
                                  unawaited(_openMusicVideoFullscreen());
                                } else {
                                  _revealPlayerControls(focusPlay: true);
                                }
                                return KeyEventResult.handled;
                              }
                              return KeyEventResult.ignored;
                            },
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _handleMusicMediaTap,
                              child: Stack(fit: StackFit.expand, children: [
                                if (_musicVideoMode && !_musicVideoFullscreen)
                                  Center(
                                    child: AspectRatio(
                                      aspectRatio: _musicVideoAspectRatio,
                                      child: const AndroidView(viewType: 'km.exoplayer/player'),
                                    ),
                                  )
                                else if (_musicVideoMode)
                                  const ColoredBox(color: Colors.black)
                                else
                                  Center(
                                    child: AspectRatio(
                                      aspectRatio: 1,
                                      child: CachedNetworkImage(
                                        imageUrl: t.coverUrl,
                                        fit: BoxFit.cover,
                                        fadeInDuration: const Duration(milliseconds: 120),
                                        errorWidget: (_, __, ___) => Container(
                                          color: const Color(0xFF111111),
                                          alignment: Alignment.center,
                                          child: const Icon(Icons.music_note_rounded,
                                            color: Colors.white70, size: 72),
                                        ),
                                      ),
                                    ),
                                  ),
                                if (_loadingPlayer && !_nativeReady)
                                  Container(color: const Color(0x99050505), alignment: Alignment.center,
                                    child: const Column(mainAxisSize: MainAxisSize.min, children: [
                                      SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.4, color: kBlueSoft)),
                                      SizedBox(height: 12),
                                      Text('A iniciar áudio...', style: TextStyle(color: Colors.white70, fontSize: 12)),
                                    ]),
                                  ),
                              ]),
                            ),
                          )
                        : Container(
                        key: const ValueKey<String>('km-direct-video-loading'),
                        color: const Color(0xFF050505),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_loadingPlayer) ...[
                                const SizedBox(
                                  width: 21,
                                  height: 21,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: kBlueSoft,
                                  ),
                                ),
                                const SizedBox(height: 11),
                                const Text(
                                  'A procurar no YouTube…',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ] else ...[
                                const Icon(Icons.play_circle_outline_rounded, color: kBlueSoft, size: 30),
                                const SizedBox(height: 8),
                                const Text(
                                  'Não foi possível iniciar este vídeo. Tenta novamente.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
              ),
              if (_lyricsEnabled && !t.isShort)
                Positioned.fill(child: IgnorePointer(ignoring: true, child: lyricsOverlay)),
              if (ready)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _VideoGlowPainter(
                        animation: _anim,
                        accent: _mediaPalette('${t.coverUrl}__${t.title}__${t.artist}').first,
                      ),
                    ),
                  ),
                ),
        
      if (_playerControlsVisible && ready)
                Positioned(
                  left: 8,
                  right: 8,
                  bottom: 8,
                  child: Material(
                    color: Colors.transparent,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(9, 20, 4, 3),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x00101010),
                            Color(0xB8000000),
                            Color(0xE6000000),
                          ],
                          stops: [0.0, 0.42, 1.0],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(7),
                                child: CachedNetworkImage(imageUrl: t.coverUrl,
                                  width: 34,
                                  height: 34,
                                  fit: BoxFit.cover,
                                  errorWidget: (_, __, ___) => const SizedBox(
                                    width: 34,
                                    height: 34,
                                    child: Icon(Icons.music_note_rounded,
                                        color: Colors.white70, size: 18),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(t.title, maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700)),
                                    Text(t.artist, maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white60, fontSize: 10)),
                                  ],
                                ),
                              ),
                              IconButton(
                                constraints: const BoxConstraints.tightFor(width: 46, height: 46),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.standard,
                                tooltip: 'Anterior',
                                onPressed: _qIdx > 0
                                    ? () => _playAt(_queue, _qIdx - 1) : null,
                                icon: const Icon(Icons.skip_previous_rounded,
                                    color: Colors.white, size: 27),
                              ),
                              IconButton(
                                focusNode: _playerControlsFocusNode,
                                constraints: const BoxConstraints.tightFor(width: 52, height: 48),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.standard,
                                tooltip: playing ? 'Pausa' : 'Reproduzir',
                                onPressed: () async {
                                  if (t.isShort) {
                                    if (_youtubeEmbedPlaying) {
                                      await _youtubeEmbedController?.runJavaScript('player.pauseVideo();');
                                    } else {
                                      await _youtubeEmbedController?.runJavaScript('player.playVideo();');
                                    }
                                  } else {
                                    await _musicPauseOrResume();
                                  }
                                  if (mounted) setState(() {});
                                },
                                icon: Icon(
                                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                  color: kBlueSoft, size: 32),
                              ),
                              IconButton(
                                constraints: const BoxConstraints.tightFor(width: 46, height: 46),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.standard,
                                tooltip: 'Seguinte',
                                onPressed: _qIdx < _queue.length - 1
                                    ? () => _playAt(_queue, _qIdx + 1) : null,
                                icon: const Icon(Icons.skip_next_rounded,
                                    color: Colors.white, size: 27),
                              ),
                            ],
                          ),
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 2.5,
                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                              activeTrackColor: kBluePrimary,
                              inactiveTrackColor: Colors.white24,
                              thumbColor: Colors.white,
                            ),
                            child: Slider(
                              min: 0,
                              max: maxMs > 0 ? maxMs : 1,
                              value: posMs.clamp(0.0, maxMs > 0 ? maxMs : 1),
                              onChangeStart: (value) => setState(() {
                                _dragging = true;
                                _dragMs = value;
                              }),
                              onChanged: (value) => setState(() {
                                _dragging = true;
                                _dragMs = value;
                              }),
                              onChangeEnd: (value) async {
                                if (ready) {
                                  if (t.isShort && _youtubeEmbedController != null) {
                                    final seconds = value / 1000.0;
                                    await _youtubeEmbedController!.runJavaScript('player.seekTo($seconds, true);');
                                  } else {
                                    await _newPipeChannel.invokeMethod('seekNative', {'positionMs': value.round()});
                                  }
                                }
                                if (mounted) setState(() {
                                  _dragging = false;
                                  _dragMs = value;
                                });
                              },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(_formatPlayerTime(posMs), style: const TextStyle(color: Colors.white60, fontSize: 9)),
                                Text(_formatPlayerTime(durMs.toDouble()), style: const TextStyle(color: Colors.white60, fontSize: 9)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
            ),
          ),
        ),
      ),
    );

    final relatedCard = Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: kCardDark.withOpacity(0.95),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: kBlueSoft.withOpacity(0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Músicas relacionadas',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5)),
              ),

              if (!t.isShort && ready) ...[
                _CardBtn(
                  radius: 18,
                  active: _lyricsEnabled,
                  onTap: _toggleLyrics,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: _lyricsEnabled ? kBlueDeep.withOpacity(0.55) : Colors.white.withOpacity(0.045),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Tooltip(
                      message: 'Letras',
                      child: Icon(Icons.lyrics_rounded, color: kBlueSoft, size: 17),
                    ),
                  ),
                ),
                const SizedBox(width: 7),
              ],
              if (_queue.length > 2)
                _CardBtn(
                  radius: 18,
                  active: _queueShuffled,
                  onTap: _shuffleRelatedTracks,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: _queueShuffled
                          ? kBlueDeep.withOpacity(0.55)
                          : Colors.white.withOpacity(0.045),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Tooltip(
                      message: _queueShuffled ? 'Misturar ativo' : 'Misturar',
                      child: Icon(Icons.shuffle_rounded,
                          color: _queueShuffled ? kBlueSoft : Colors.white70, size: 17),
                    ),
                  ),
                ),
              const SizedBox(width: 7),
              Text('${_queue.length}',
                  style: const TextStyle(
                      color: kBlueSoft,
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5)),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              cacheExtent: 62 * 8,
              controller: _relatedTracksScroll,
              itemExtent: 62,
              itemCount: _queue.length,
              itemBuilder: (_, i) {
                final item = _queue[i];
                final act = i == _qIdx;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _CardBtn(
                    radius: 12,
                    active: act,
                    onTap: () => _playAt(_queue, i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: act ? const Color(0xFF0A1D37) : kCardDark,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: CachedNetworkImage(imageUrl: item.coverUrl,
                              width: 34,
                              height: 34,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Container(
                                width: 34,
                                height: 34,
                                color: const Color(0xFF0C1A2E),
                                child: const Icon(Icons.music_note_rounded,
                                    color: kBlueSoft, size: 20),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: act ? kBlueSoft : Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11.5)),
                                Text(item.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        color: Colors.white54, fontSize: 10)),
                              ],
                            ),
                          ),
                          _trackMoreMenu(item),
                          const SizedBox(width: 5),
                          act
                              ? _AudioWaveBars(
                                  anim: _anim,
                                  playing: playing,
                                  bars: 4,
                                  height: 16,
                                )
                              : const Icon(Icons.play_arrow_rounded,
                                  color: kBlueSoft),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );

    final secondaryCard = relatedCard;

    if (horizontal) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Em áudio/letras, a própria caixa do leitor passa a ser 1:1.
          // Assim a capa não fica centrada dentro de uma área 16:9 com barras.
          Expanded(
            flex: t.isShort ? 7 : (_musicVideoMode
                ? (ar >= 1.55 ? 10 : (ar >= 1.0 ? 8 : 7))
                : 8),
            child: _musicVideoMode || t.isShort
                ? playerCard
                : Center(
                    child: AspectRatio(aspectRatio: 1, child: playerCard),
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(flex: t.isShort ? 6 : 5, child: secondaryCard),
        ],
      );
    }

    return Column(
      children: [
        // No mobile, o cartão de áudio/letras também é quadrado; o vídeo
        // conserva a proporção real do conteúdo e adapta-se ao espaço.
        Expanded(
          flex: t.isShort ? 6 : (_musicVideoMode ? 6 : 7),
          child: _musicVideoMode || t.isShort
              ? playerCard
              : Center(
                  child: AspectRatio(aspectRatio: 1, child: playerCard),
                ),
        ),
        const SizedBox(height: 8),
        Expanded(flex: t.isShort ? 5 : 3, child: secondaryCard),
      ],
    );
  }

  Widget _playerView(BuildContext ctx, bool tv, bool ready, int durMs,
      double maxMs, double posMs) {
    final t = _cur!;
    final playing = ready &&
        (t.isShort ? _youtubeEmbedPlaying : _nativePlaying);
    final col = _activeCollection;

    return Padding(
      padding: EdgeInsets.fromLTRB(tv ? 22 : 14, 8, tv ? 22 : 14, 14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(_qTitle.isNotEmpty ? _qTitle : t.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700)),
              ),
              if (!t.isShort && ready && _currentAudioStream != null) ...[
                _CardBtn(
                  radius: 18,
                  active: _musicVideoMode,
                  onTap: _toggleMusicVideo,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: _musicVideoMode ? kBlueDeep.withOpacity(0.55) : kCardDark,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_musicVideoMode ? Icons.album_rounded : Icons.play_circle_outline_rounded,
                        color: kBlueSoft, size: 16),
                      const SizedBox(width: 5),
                      Text(_musicVideoMode ? 'Áudio' : 'Vídeo',
                        style: const TextStyle(color: Colors.white, fontSize: 11,
                          fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (col != null && col.type == KMCollectionType.album) ...[
                _heart(_isFavAlbum(col), () => _toggleFavAlbum(col), size: 18),
                const SizedBox(width: 8),
              ],
              _AudioWaveBars(
                  anim: _anim, playing: playing, bars: 5, height: 18),
              const SizedBox(width: 10),

            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: _splitPlayerBody(
                  ctx, t, playing, ready, durMs, maxMs, posMs,
                  horizontal: tv),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniPlayer(bool tv, bool ready, int durMs, double maxMs, double posMs,
      double ar) {
    final t = _cur!;
    final playing = ready &&
        (t.isShort ? _youtubeEmbedPlaying : _nativePlaying);
    final progress = maxMs > 0 ? (posMs / maxMs).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(tv ? 24 : 10, 2, tv ? 24 : 10, tv ? 5 : 3),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Material(
          color: const Color(0xFF090D14),
          child: _CardBtn(
            radius: 12,
            onTap: _maximizePlayer,
            child: Container(
              height: tv ? 56 : 48,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [Color(0xFF151B25), Color(0xFF080B11)],
                ),
                border: Border.all(color: Colors.white.withOpacity(0.09)),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Stack(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(tv ? 10 : 8, 5, 5, 6),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: SizedBox(
                            width: tv ? 62 : 52,
                            height: tv ? 42 : 34,
                            child: CachedNetworkImage(
                              imageUrl: t.coverUrl,
                              fit: BoxFit.cover,
                              memCacheWidth: 180,
                              memCacheHeight: 180,
                              fadeInDuration: const Duration(milliseconds: 80),
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: tv ? 13 : 11,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                t.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white60,
                                  fontSize: tv ? 10 : 9,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (_miniPlayerControlsVisible) ...[
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                            visualDensity: VisualDensity.compact,
                            tooltip: playing ? 'Pausa' : 'Reproduzir',
                            icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                              color: Colors.white, size: 23),
                            onPressed: !ready ? null : () async {
                              if (t.isShort) {
                                if (_youtubeEmbedPlaying) {
                                  await _youtubeEmbedController?.runJavaScript('player.pauseVideo();');
                                } else {
                                  await _youtubeEmbedController?.runJavaScript('player.playVideo();');
                                }
                              } else {
                                await _musicPauseOrResume();
                              }
                              if (mounted) setState(() {});
                              _scheduleMiniPlayerControlsHide();
                            },
                          ),
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 30, height: 34),
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Fechar leitor',
                            icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 17),
                            onPressed: _closePlayer,
                          ),
                        ],
                      ],
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SizedBox(
                      height: 2,
                      child: LinearProgressIndicator(
                        value: progress,
                        backgroundColor: Colors.white12,
                        valueColor: const AlwaysStoppedAnimation<Color>(kBluePrimary),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tv = MediaQuery.of(context).size.width > 700;
    final ready = _cur?.isShort == true
        ? _youtubeEmbedReady
        : _nativeReady;
    final ar = _cur != null ? _mediaAspectRatio(_cur!, ready) : (16 / 9);
    final durMs = _cur?.isShort == true
        ? _youtubeEmbedDurationMs.round()
        : _nativeDurationMs.round();
    final maxMs = durMs > 0 ? durMs.toDouble() : 1.0;
    final currentPositionMs = _cur?.isShort == true
        ? _youtubeEmbedPositionMs
        : _nativePositionMs;
    final posMs = (_dragging ? _dragMs : currentPositionMs).clamp(0.0, maxMs);

    final featuredTrack = _spotlightTracks.isNotEmpty
        ? _spotlightTracks[_spotlightPage.clamp(0, _spotlightTracks.length - 1)]
        : null;
    final ambientTrack = _cur ?? (_tab == 0 ? featuredTrack : null);
    final activeCover = ambientTrack?.coverUrl ?? '';
    if (activeCover.isNotEmpty && activeCover != _paletteCoverUrl) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resolveCoverPalette(activeCover);
      });
    }
    final pal = _coverPalette ?? _bluePalette('km_red_$_tab');

    return WillPopScope(
      onWillPop: _handleSystemBack,
      child: Scaffold(
      bottomNavigationBar: tv
          ? null
          : BottomNavigationBar(
              type: BottomNavigationBarType.fixed,
              iconSize: 18,
              selectedFontSize: 9,
              unselectedFontSize: 8,
              elevation: 0,
              currentIndex: _tab,
              onTap: _selectTab,
              backgroundColor: kAmoledBlack,
              selectedItemColor: kBluePrimary,
              unselectedItemColor: Colors.white54,
              items: const [
                BottomNavigationBarItem(
                    icon: Icon(Icons.home_rounded), label: 'Início'),
                BottomNavigationBarItem(
                    icon: Icon(Icons.search_rounded), label: 'Pesquisa'),
                BottomNavigationBarItem(
                    icon: Icon(Icons.favorite_rounded), label: 'Favoritos'),
                BottomNavigationBarItem(
                    icon: Icon(Icons.live_tv_rounded), label: 'TV'),
              ],
            ),
      body: _AmoledBlueBg(
        colors: pal,
        anim: _anim,
        child: SafeArea(
          child: FocusTraversalGroup(
            // A TV remote should follow the visible layout, not an incomplete
            // explicit order that can strand focus between sections.
            policy: ReadingOrderTraversalPolicy(),
            child: Stack(
            children: [
              Column(
                children: [
                  if (_cur == null || _minimized)
                    Padding(
                    padding: EdgeInsets.fromLTRB(20, tv ? 16 : 12, 20, 10),
                    child: tv
                        ? Stack(
                            alignment: Alignment.center,
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: _logoBadge(size: 46),
                              ),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(30),
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(
                                      sigmaX: 14, sigmaY: 14),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.48),
                                      borderRadius: BorderRadius.circular(30),
                                      border: Border.all(
                                          color: Colors.white.withOpacity(0.08)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        for (final e in [
                                          'Início',
                                          'Pesquisa',
                                          'Favoritos',
                                          'TV'
                                        ].asMap().entries)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 3),
                                            child: _CardBtn(
                                              radius: 22,
                                              active: _tab == e.key,
                                              autofocus: e.key == 0 && _tab == 0,
                                              onTap: () => _selectTab(e.key),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 6),
                                                decoration: BoxDecoration(
                                                  color: Colors.transparent,
                                                  borderRadius:
                                                      BorderRadius.circular(22),
                                                ),
                                                child: Text(e.value,
                                                    style: TextStyle(
                                                        color: _tab == e.key
                                                            ? Colors.white
                                                            : Colors.white54,
                                                        fontSize: 12,
                                                        fontWeight:
                                                            _tab == e.key
                                                                ? FontWeight
                                                                    .w700
                                                                : FontWeight
                                                                    .w500)),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: IconButton(
                                  tooltip: 'Definições',
                                  onPressed: _showSettingsDialog,
                                  icon: const Icon(Icons.tune_rounded, color: Colors.white70, size: 22),
                                ),
                              ),
                            ],
                          )
                        : SizedBox(
                            height: 58,
                            child: Row(
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 12),
                                  child: _logoBadge(size: 43),
                                ),
                                const Expanded(
                                  child: Text(
                                    'DESCOBRE  •  OUVE  •  VÊ',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.15,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Pesquisa',
                                  onPressed: () {
                                    _selectTab(1);
                                    WidgetsBinding.instance.addPostFrameCallback((_) {
                                      if (mounted) FocusScope.of(context).requestFocus(_searchFocus);
                                    });
                                  },
                                  icon: const Icon(Icons.search_rounded, color: Colors.white, size: 23),
                                ),
                                IconButton(
                                  tooltip: 'Definições',
                                  onPressed: _showSettingsDialog,
                                  icon: Icon(Icons.tune_rounded, color: Colors.white24, size: 21),
                                ),
                              ],
                            ),
                          ),
                  ),
                  Expanded(
                    child: _loading
                        ? const Center(
                            child: CircularProgressIndicator(
                                color: kBluePrimary))
                        : IndexedStack(
                            index: _tab == 3 ? 1 : 0,
                            children: [
                              Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 1280),
                              child: (_cur != null && !_minimized)
                                  ? _playerView(
                                      context, tv, ready, durMs, maxMs, posMs)
                                  : SingleChildScrollView(
                                      controller: _scrollCtrl,
                                      physics: const BouncingScrollPhysics(),
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 10, 20, 24),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (_tab == 0) _homeView(tv),
                                                                                    if (_tab == 1)
                                            Container(
                                              padding: EdgeInsets.zero,
                                              decoration: const BoxDecoration(),
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  TextField(
                                                    // Na Android TV a caixa recebe foco pelo comando;
                                                    // OK/Select abre o teclado nativo para escrever.
                                                    autofocus: false,
                                                    focusNode: _searchFocus,
                                                    controller: _searchCtrl,
                                                    keyboardType: TextInputType.text,
                                                    textInputAction: TextInputAction.search,
                                                    enableSuggestions: true,
                                                    autocorrect: false,
                                                    style: const TextStyle(
                                                        color: Colors.white),
                                                    onTap: () {
                                                      if (!_searchFocus.hasFocus) {
                                                        FocusScope.of(context).requestFocus(_searchFocus);
                                                      }
                                                    },
                                                    onChanged: _onSearch,
                                                    onSubmitted: (value) {
                                                      _rememberSearch(value);
                                                      _focusSearchResultsWhenReady = tv;
                                                      _searchTimer?.cancel();
                                                      _onSearch(value);
                                                    },
                                                    onEditingComplete: () {
                                                      if (!tv) FocusScope.of(context).unfocus();
                                                    },
                                                    decoration: InputDecoration(
                                                      hintText: 'O que queres ouvir?',
                                                      hintStyle: const TextStyle(color: Colors.white54, fontSize: 14),
                                                      prefixIcon: const Icon(Icons.search_rounded, color: Colors.white70),
                                                      suffixIcon: _searchCtrl.text.isNotEmpty
                                                          ? IconButton(
                                                              tooltip: 'Limpar pesquisa',
                                                              icon: const Icon(Icons.close_rounded, color: Colors.white60),
                                                              onPressed: () {
                                                                _searchCtrl.clear();
                                                                _focusSearchResultsWhenReady = false;
                                                                _onSearch('');
                                                                _searchFocus.requestFocus();
                                                              },
                                                            )
                                                          : null,
                                                      filled: true,
                                                      fillColor: const Color(0xFF171717),
                                                      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
                                                      enabledBorder: OutlineInputBorder(
                                                        borderRadius: BorderRadius.circular(16),
                                                        borderSide: BorderSide(color: Colors.white.withOpacity(0.10)),
                                                      ),
                                                      focusedBorder: OutlineInputBorder(
                                                        borderRadius: BorderRadius.circular(16),
                                                        borderSide: const BorderSide(color: kBluePrimary, width: 1.8),
                                                      ),
                                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
                                                    ),
                                                  ),
                                                  if (_searching)
                                                    const Padding(
                                                      padding:
                                                          EdgeInsets.all(20),
                                                      child: Center(
                                                          child:
                                                              CircularProgressIndicator(
                                                                  color:
                                                                      kBluePrimary)),
                                                    )
                                                  else ...[
                                                    if (_searchCtrl.text.trim().isEmpty && _personalSearchSuggestions().isNotEmpty) ...[
                                                      const SizedBox(height: 22),
                                                      _trackList(
                                                        title: 'Sugestões para ti',
                                                        tracks: _personalSearchSuggestions(),
                                                        tv: tv,
                                                        queueTitle: 'Sugestões',
                                                        firstItemFocusNode: tv ? _searchTrackResultFocus : null,
                                                      ),
                                                    ],
                                                    if (_searchAlbums.isNotEmpty) ...[
                                                      const SizedBox(
                                                          height: 18),
                                                      _carouselItems(
                                                          title: 'Álbuns',
                                                          items: _searchAlbums,
                                                          tv: tv,
                                                          favAlbum: true,
                                                          firstItemFocusNode: tv ? _searchAlbumResultFocus : null),
                                                    ],
                                                    if (_searchTracks
                                                        .isNotEmpty) ...[
                                                      const SizedBox(
                                                          height: 20),
                                                      _trackList(
                                                          title: 'Músicas',
                                                          tracks:
                                                              _searchTracks,
                                                          tv: tv,
                                                          queueTitle:
                                                              'Pesquisa',
                                                          firstItemFocusNode: tv ? _searchTrackResultFocus : null),
                                                    ],
                                                    if (!_searching &&
                                                        _searchCtrl.text.trim().isNotEmpty &&
                                                        _searchAlbums.isEmpty &&
                                                        _searchTracks.isEmpty)
                                                      Padding(
                                                        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 8),
                                                        child: Column(
                                                          children: [
                                                            const Icon(Icons.search_off_rounded, color: Colors.white38, size: 30),
                                                            const SizedBox(height: 8),
                                                            const Text('Não foram encontrados resultados',
                                                                textAlign: TextAlign.center,
                                                                style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700)),
                                                            const SizedBox(height: 4),
                                                            const Text('Experimenta outro nome de música ou artista.',
                                                                textAlign: TextAlign.center,
                                                                style: TextStyle(color: Colors.white38, fontSize: 12)),
                                                          ],
                                                        ),
                                                      ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          if (_tab == 2) _favoritesView(tv),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                              KMTvScreen(
                                key: _tvScreenKey,
                                embedded: true,
                                onStateChanged: () { if (mounted) setState(() {}); },
                                onOpenTvTab: () => _selectTab(3),
                              ),
                            ]),
                  ),
                  if (_tab != 3 && _cur == null && _tvScreenKey.currentState?.hasPlayer == true)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1280),
                      child: _tvScreenKey.currentState!.buildSharedMiniPlayer(tv),
                    ),
                  if (_cur != null && _minimized)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1280),
                      child: _miniPlayer(tv, ready, durMs, maxMs, posMs, ar),
                    ),
                ],
              ),
            ],
          ),
          ),
        ),
      ),
      ),
    );
  }
}




class _TvPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  const _TvPill({required this.label, required this.icon, required this.active, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(30),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: active ? kBluePrimary.withOpacity(0.18) : Colors.white.withOpacity(0.045),
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: active ? kBluePrimary.withOpacity(0.55) : Colors.white.withOpacity(0.08)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 16, color: active ? kBluePrimary : Colors.white60),
        const SizedBox(width: 7),
        Text(label, style: TextStyle(color: active ? Colors.white : Colors.white60, fontSize: 11, fontWeight: FontWeight.w800)),
      ]),
    ),
  );
}

class _KMTvChannel {
  final String name, url, id, logo, group;
  final Map<String, String> headers;
  final String drmScheme, drmLicenseUrl;
  const _KMTvChannel({
    required this.name, required this.url, required this.id, required this.logo,
    required this.group, this.headers = const {}, this.drmScheme = '',
    this.drmLicenseUrl = '',
  });
}
class _KMTvProgramme {
  final String title, channelId;
  final DateTime start, stop;
  const _KMTvProgramme(this.title, this.channelId, this.start, this.stop);
}
class KMTvScreen extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onStateChanged;
  final VoidCallback? onOpenTvTab;
  const KMTvScreen({super.key, this.embedded = false, this.onStateChanged, this.onOpenTvTab});
  @override
  State<KMTvScreen> createState() => _KMTvScreenState();
}
class _KMTvScreenState extends State<KMTvScreen> {
  static const _m3uUrl = 'https://m3upt.com/iptv';
  static const _epgUrl = 'https://m3upt.com/epg';
  final _client = http.Client();
  final _channels = <_KMTvChannel>[];
  final _programmes = <_KMTvProgramme>[];
  final Map<String, String> _epgChannelAliases = {};
  final _search = TextEditingController();
  final _tvPlayFocus = FocusNode(debugLabel: 'KM TV reproduzir ou pausar');
  static const MethodChannel _tvNativeChannel = MethodChannel('km.newpipe/extractor');
  int _selected = -1;
  bool _tvNativeReady = false, _tvNativePlaying = false, _tvNativeBuffering = false;
  Timer? _tvNativePollTimer;
  bool _loading = true, _starting = false, _fullScreen = false, _controls = true;
  bool _playerRouteOpen = false;
  bool _showGuide = false, _muted = false;
  bool _miniPlayerCollapsed = false;
  bool _webChannelMode = false;
  WebViewController? _webChannelController;
  int _tvSection = 0;
  int _tvCategory = 0; // 0 = generalistas, 1 = desporto
  String? _message;
  String _filter = '';
  Timer? _hideTimer;
  Timer? _epgRefreshTimer;
  bool get hasPlayer => _selected >= 0 && _selected < _channels.length &&
      (_tvNativeReady || _starting);
  Future<void> stopPlayback() async {
    if (_fullScreen) await _returnToChannels();
    await _closeMiniPlayer();
  }

  Future<void> deactivateForTab() async {
    if (_fullScreen) await _returnToChannels();
  }

    int _preferredChannelIndex() {
      if (_channels.isEmpty) return -1;
      final cnnIndex = _channels.indexWhere(
        (channel) => _normaliseTvName(channel.name) == 'cnnportugal',
      );
      // A CNN Portugal continua a abrir por defeito; a lista visível mantém
      // a ordenação de prioridade definida para os restantes canais.
      return cnnIndex >= 0 ? cnnIndex : 0;
    }

Future<void> activateForTab() async {
    if (_channels.isEmpty) {
      if (!_loading) {
        await _loadChannels();
      } else {
        // Aguarda o carregamento iniciado em segundo plano ao abrir a app.
        for (var attempt = 0; attempt < 180 && mounted && _loading; attempt++) {
          await Future.delayed(const Duration(milliseconds: 250));
        }
      }
      if (!mounted || _channels.isEmpty) return;
    }
    if (_selected >= 0 && _selected < _channels.length && _tvNativeReady) {
      var playing = true;
      if (_webChannelMode) {
        final state = await _webVideoCommand('state');
        playing = state['playing'] == true;
      } else {
        await _tvNativeChannel.invokeMethod('resumeNative');
      }
      if (mounted) setState(() {
        _tvNativePlaying = playing;
        _fullScreen = false;
        _controls = false;
      });
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      widget.onStateChanged?.call();
      return;
    }
    final preferred = _preferredChannelIndex();
    await _playChannel(preferred, fullscreen: false, fallback: true);
  }
  Widget buildSharedMiniPlayer(bool tv) {
    if (_selected < 0 || _selected >= _channels.length) return const SizedBox.shrink();
    final channel = _channels[_selected];
    final ready = _tvNativeReady;
    return Padding(
      padding: EdgeInsets.fromLTRB(tv ? 24 : 10, 2, tv ? 24 : 10, tv ? 5 : 3),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Material(
          color: const Color(0xFF090D14),
          child: InkWell(
            onTap: widget.onOpenTvTab,
            child: Container(
              height: tv ? 76 : 52,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [Color(0xFF211018), Color(0xFF090D14)]),
                border: Border.all(color: Colors.white.withOpacity(0.10)),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                ClipRRect(borderRadius: BorderRadius.circular(7), child: SizedBox(
                  width: tv ? 88 : 58, height: tv ? 60 : 40,
                  child: _webChannelMode && _webChannelController != null && !_fullScreen
                    ? WebViewWidget(controller: _webChannelController!)
                    : ready && !_fullScreen
                      ? const AndroidView(viewType: 'km.exoplayer/player')
                      : const ColoredBox(color: Colors.black, child: Icon(Icons.live_tv_rounded, color: kBlueSoft)),
                )),
                const SizedBox(width: 10),
                Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                  const SizedBox(height: 2),
                  const Text('EM DIRETO · KM TV', style: TextStyle(color: kBlueSoft, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
                ])),
                IconButton(tooltip: _tvNativePlaying ? 'Pausar' : 'Reproduzir', onPressed: !ready ? null : _toggleTvPlayback, icon: Icon(_tvNativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 25)),
                IconButton(tooltip: 'Fechar leitor e parar transmissão', onPressed: _closeMiniPlayer, icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 19)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
  @override
  void initState() { super.initState(); _loadChannels(); _epgRefreshTimer = Timer.periodic(const Duration(minutes: 30), (_) { if (mounted) _loadChannels(); }); }
  @override
  void dispose() {
    _hideTimer?.cancel(); _epgRefreshTimer?.cancel(); _tvNativePollTimer?.cancel();
    final webController = _webChannelController;
    if (webController != null) {
      unawaited(webController.loadRequest(Uri.parse('about:blank')).catchError((_) {}));
    }
    unawaited(_tvNativeChannel.invokeMethod('stopNative').catchError((_) {}));
    _client.close(); _search.dispose(); _tvPlayFocus.dispose(); super.dispose();
  }
  String _decode(String s) => s.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&apos;', "'").trim();

  static const List<String> _tvChannelPriority = [
    'RTP 1', 'RTP 2', 'SIC', 'TVI', 'RTP Notícias', 'SIC Notícias',
    'CNN Portugal', 'CMTV', 'NOW', 'V+ TVI', 'TVI Ficção', 'TVI Reality',
    'Porto Canal', 'RTP Memória', 'RTP Açores', 'RTP Madeira',
    'RTP África', 'RTP Internacional', 'TVI Internacional', 'ARTV',
    'Sport TV 1', 'Sport TV 2', 'Sport TV 3', 'Sport TV 4', 'Sport TV 5',
    'DAZN 1', 'DAZN 2', 'DAZN 3', 'DAZN 4', 'DAZN 5',
    'Eurosport 1', 'Eurosport 2', 'Canal 11', 'A Bola TV',
  ];

  String _normaliseTvName(String value) => value.toLowerCase()
      .replaceAll('ç', 'c').replaceAll('á', 'a').replaceAll('à', 'a')
      .replaceAll('ã', 'a').replaceAll('é', 'e').replaceAll('ê', 'e')
      .replaceAll('í', 'i').replaceAll('ó', 'o').replaceAll('ô', 'o')
      .replaceAll('õ', 'o').replaceAll('ú', 'u')
      .replaceAll(RegExp(r'[^a-z0-9]'), '');

  String? _canonicalTvChannel(String name, String tvgId) {
    const aliases = <String, String>{
      'rtp1':'RTP 1', 'rtp1hd':'RTP 1', 'rtp1pt':'RTP 1',
      'rtp2':'RTP 2', 'rtp2hd':'RTP 2', 'rtp2pt':'RTP 2',
      'sic':'SIC', 'sichd':'SIC', 'sicpt':'SIC',
      'tvi':'TVI', 'tvihd':'TVI', 'tviportugal':'TVI',
      'rtp3':'RTP Notícias', 'rtp3hd':'RTP Notícias',
      'rtpnoticias':'RTP Notícias', 'rtpnoticiashd':'RTP Notícias',
      'rtpnoticiasrtp3':'RTP Notícias', 'rtp3rtpnoticias':'RTP Notícias',
      'sicnoticias':'SIC Notícias', 'sicnoticiashd':'SIC Notícias',
      'cnnportugal':'CNN Portugal', 'cnnportugalhd':'CNN Portugal', 'cnnpt':'CNN Portugal',
      'cmtv':'CMTV', 'cmtvhd':'CMTV',
      'sporttv1':'Sport TV 1', 'sporttv1hd':'Sport TV 1',
      'sporttv2':'Sport TV 2', 'sporttv2hd':'Sport TV 2',
      'sporttv3':'Sport TV 3', 'sporttv3hd':'Sport TV 3',
      'sporttv4':'Sport TV 4', 'sporttv4hd':'Sport TV 4',
      'sporttv5':'Sport TV 5', 'sporttv5hd':'Sport TV 5',
      'dazn1':'DAZN 1', 'dazn1hd':'DAZN 1',
      'dazn2':'DAZN 2', 'dazn2hd':'DAZN 2',
      'dazn3':'DAZN 3', 'dazn3hd':'DAZN 3',
      'dazn4':'DAZN 4', 'dazn4hd':'DAZN 4',
      'dazn5':'DAZN 5', 'dazn5hd':'DAZN 5',
      'eurosport1':'Eurosport 1', 'eurosport1hd':'Eurosport 1',
      'eurosport2':'Eurosport 2', 'eurosport2hd':'Eurosport 2',
      'canal11':'Canal 11', 'canal11hd':'Canal 11',
      'abolatv':'A Bola TV', 'abolatvhd':'A Bola TV',
      'now':'NOW', 'nowhd':'NOW', 'nowcanal':'NOW',
      'vmais':'V+ TVI', 'vtvi':'V+ TVI', 'maistvi':'V+ TVI',
      'tvificcao':'TVI Ficção', 'tvificcaohd':'TVI Ficção',
      'tvireality':'TVI Reality', 'tvirealityhd':'TVI Reality',
      'portocanal':'Porto Canal', 'portocanalhd':'Porto Canal',
      'rtpmemoria':'RTP Memória', 'rtpmemoriahd':'RTP Memória',
      'rtpacores':'RTP Açores', 'rtpacoreshd':'RTP Açores',
      'rtpmadeira':'RTP Madeira', 'rtpmadeirahd':'RTP Madeira',
      'rtpafrica':'RTP África', 'rtpafricahd':'RTP África',
      'rtpinternacional':'RTP Internacional', 'rtpinternacionalhd':'RTP Internacional',
      'tviinternacional':'TVI Internacional', 'tviinternacionalhd':'TVI Internacional',
      'artv':'ARTV', 'artvhd':'ARTV',
    };
    for (final raw in [name, tvgId]) {
      final key = _normaliseTvName(raw);
      final direct = aliases[key];
      if (direct != null) return direct;
      var withoutQuality = key.replaceFirst(RegExp(r'(portugal|pt)
      if (qualityMatch != null) return qualityMatch;
    }
    return null;
  }

  bool _isSportsChannel(String name) {
    final n = _normaliseTvName(name);
    return n.startsWith('sporttv') || n.startsWith('dazn') ||
        n.startsWith('eurosport') || n == 'canal11' || n == 'abolatv';
  }

  bool _isPortugueseTvChannel(String name, String group, String url, String tvgId) {
    final n = _normaliseTvName(name);
    final g = _normaliseTvName(group);
    if (RegExp(r'radio|beach|cam|webcam|test|teste|adult|xxx').hasMatch('$n$g')) return false;
    return _canonicalTvChannel(name, tvgId) != null;
  }

  Future<Map<String, dynamic>> _webVideoCommand(
    String action, {WebViewController? target}
  ) async {
    final controller = target ?? _webChannelController;
    if (controller == null) return <String, dynamic>{};
    final volume = _muted ? 0.0 : 1.0;
    final muted = _muted ? 'true' : 'false';
    final script = '''
      (() => {
        const roots = [document];
        const seen = new Set();
        const mediaElements = [];
        const actions = [];
        while (roots.length) {
          const root = roots.shift();
          if (!root || seen.has(root)) continue;
          seen.add(root);
          try {
            root.querySelectorAll('video,audio').forEach(media => mediaElements.push(media));
            root.querySelectorAll('a,button,[role="button"]').forEach(el => actions.push(el));
            root.querySelectorAll('iframe').forEach(frame => {
              try { if (frame.contentDocument) roots.push(frame.contentDocument); } catch (_) {}
            });
          } catch (_) {}
        }
        mediaElements.sort((a, b) =>
          (b.getBoundingClientRect().width * b.getBoundingClientRect().height) -
          (a.getBoundingClientRect().width * a.getBoundingClientRect().height));
        const video = mediaElements.find(v => v.readyState >= 2) || mediaElements[0];
        const command = ${jsonEncode(action)};
        if (!video) {
          if (command === 'open') {
            const candidate = actions.find(el => {
              const label = ((el.innerText || el.getAttribute('aria-label') ||
                el.getAttribute('title') || '').trim()).toLowerCase();
              const rect = el.getBoundingClientRect();
              return label.length > 0 && label.length < 80 &&
                rect.width > 0 && rect.height > 0 &&
                /ver em direto|ver canal|assistir em direto|watch live|live tv|watch now|reproduzir|play/.test(label);
            });
            if (candidate) {
              candidate.click();
              return {found:false, playing:false, clicked:true};
            }
          }
          return {found:false, playing:false, clicked:false};
        }
        try {
          Array.from(video.textTracks || []).forEach(track => { track.mode = 'disabled'; });
        } catch (_) {}
        if (command === 'toggle') {
          if (video.paused || video.ended) {
            video.muted = ${muted};
            video.volume = ${volume};
            video.play().catch(() => {});
          } else {
            video.pause();
          }
        } else if (command === 'play') {
          video.muted = ${muted};
          video.volume = ${volume};
          video.play().catch(() => {});
        } else if (command === 'pause') {
          video.pause();
        } else if (command === 'volume') {
          video.muted = ${muted};
          video.volume = ${volume};
        } else if (command === 'state') {
          // Read the real HTML5 playback state after asynchronous play().
        }
        return {found:true, playing:!video.paused && !video.ended,
          muted:video.muted, volume:video.volume};
      })()
    ''';
    try {
      final raw = await controller.runJavaScriptReturningResult(script);
      if (raw is Map) return Map<String, dynamic>.from(raw);
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _toggleTvPlayback() async {
    if (_webChannelMode && _webChannelController != null) {
      // Liga os controlos KM ao vídeo HTML5 do serviço sempre que o site o
      // disponibiliza no documento ou num iframe da mesma origem.
      final result = await _webVideoCommand('toggle');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final state = result['found'] == true
          ? await _webVideoCommand('state')
          : result;
      if (mounted && state['found'] == true) {
        setState(() => _tvNativePlaying = state['playing'] == true);
      } else if (mounted) {
        setState(() {
          _tvNativePlaying = false;
          _message = 'O leitor deste serviço está protegido ou isolado num iframe externo. Usa os controlos oficiais apresentados na página.';
        });
      }
      _revealControls();
      return;
    }
    if (_tvNativePlaying) {
      await _tvNativeChannel.invokeMethod('pauseNative');
    } else {
      await _tvNativeChannel.invokeMethod('resumeNative');
    }
    if (mounted) setState(() => _tvNativePlaying = !_tvNativePlaying);
    _revealControls();
  }

  Future<void> _setTvVolume() async {
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('volume');
      return;
    }
    await _tvNativeChannel.invokeMethod('setVolumeNative', {'volume': _muted ? 0.0 : 1.0});
  }

  void _startTvNativePolling() {
    _tvNativePollTimer?.cancel();
    _tvNativePollTimer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
      if (!mounted || _selected < 0 || _selected >= _channels.length) return;
      try {
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (!mounted || state == null) return;
        final ready = state['ready'] == true;
        final playing = state['playing'] == true;
        final buffering = state['buffering'] == true;
        if (_tvNativeReady != ready || _tvNativePlaying != playing ||
            _tvNativeBuffering != buffering) {
          setState(() {
            _tvNativeReady = ready; _tvNativePlaying = playing;
            _tvNativeBuffering = buffering;
            if (ready) _starting = false;
          });
          widget.onStateChanged?.call();
        }
      } catch (_) {}
    });
  }

  Future<void> _loadChannels() async {
    if (mounted) setState(() { _loading = true; _message = null; });
    try {
      // A grelha de canais e a reprodução arrancam sem esperar pelo EPG.
      // O guia é carregado em paralelo e atualizado depois do primeiro canal iniciar.
      final epgFuture = _client.get(Uri.parse(_epgUrl)).timeout(const Duration(seconds: 40));
      final playlistResponse = await _client.get(Uri.parse(_m3uUrl)).timeout(const Duration(seconds: 30));
      if (playlistResponse.statusCode < 200 || playlistResponse.statusCode >= 300) throw Exception('M3U HTTP error');
      final channels = <_KMTvChannel>[];
      String? name, id, logo, group, drmScheme, drmLicenseUrl;
      final streamHeaders = <String, String>{};
      final playlist = utf8.decode(playlistResponse.bodyBytes, allowMalformed: true);
      for (final raw in const LineSplitter().convert(playlist)) {
        final line = raw.trim();
        if (line.startsWith('#EXTINF')) {
          String attr(String key) => RegExp('$key="([^"]*)"').firstMatch(line)?.group(1) ?? '';
          id = attr('tvg-id'); logo = attr('tvg-logo'); group = attr('group-title');
          name = line.contains(',') ? _decode(line.substring(line.lastIndexOf(',') + 1)) : 'Canal';
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        } else if (line.startsWith('#EXTVLCOPT:')) {
          final option = line.substring('#EXTVLCOPT:'.length);
          final split = option.indexOf('=');
          if (split > 0) {
            final key = option.substring(0, split).trim().toLowerCase();
            final value = option.substring(split + 1).trim();
            if (key == 'http-user-agent') streamHeaders['User-Agent'] = value;
            if (key == 'http-referrer' || key == 'http-referer') streamHeaders['Referer'] = value;
          }
        } else if (line.startsWith('#EXTHTTP:')) {
          try {
            final rawHeaders = jsonDecode(line.substring('#EXTHTTP:'.length));
            if (rawHeaders is Map) {
              for (final entry in rawHeaders.entries) {
                streamHeaders[entry.key.toString()] = entry.value.toString();
              }
            }
          } catch (_) {}
        } else if (line.startsWith('#KODIPROP:')) {
          final prop = line.substring('#KODIPROP:'.length);
          final split = prop.indexOf('=');
          if (split > 0) {
            final key = prop.substring(0, split).trim().toLowerCase();
            final value = prop.substring(split + 1).trim();
            if (key.endsWith('license_type')) {
              if (value.toLowerCase().contains('widevine')) drmScheme = 'widevine';
              if (value.toLowerCase().contains('clearkey')) drmScheme = 'clearkey';
            } else if (key.endsWith('license_key')) {
              final candidate = value.split('|').first.trim();
              if (candidate.startsWith('https://')) drmLicenseUrl = candidate;
            }
          }
        } else if (line.isNotEmpty && !line.startsWith('#') && name != null) {
          final uri = Uri.tryParse(line);
          final canonical = _canonicalTvChannel(name!, id ?? '');
          if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') &&
              canonical != null &&
              _isPortugueseTvChannel(name!, group ?? '', line, id ?? '')) {
            channels.add(_KMTvChannel(
              name: canonical, url: line, id: id ?? '', logo: logo ?? '',
              group: group ?? 'Portugal', headers: Map.unmodifiable(streamHeaders),
              drmScheme: drmScheme ?? '', drmLicenseUrl: drmLicenseUrl ?? '',
            ));
          }
          name = null; id = null; logo = null; group = null;
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        }
      }
      // HLS/DASH podem rejeitar pedidos Range ou usar content-types genéricos.
      // Não testar os URLs antes da reprodução: o player negocia o formato real.
      final rank = {for (var i = 0; i < _tvChannelPriority.length; i++)
        _normaliseTvName(_tvChannelPriority[i]): i};
      channels.sort((a, b) {
        final ar = rank[_normaliseTvName(a.name)] ?? 999;
        final br = rank[_normaliseTvName(b.name)] ?? 999;
        return ar.compareTo(br);
      });
      final deduplicated = <String, _KMTvChannel>{};
      for (final channel in channels) {
        deduplicated.putIfAbsent(_normaliseTvName(channel.name), () => channel);
      }
      channels
        ..clear()
        ..addAll(deduplicated.values);
      if (!mounted) return;
      setState(() {
        _channels..clear()..addAll(channels);
        _programmes.clear();
        _loading = false;
      });
      if (channels.isEmpty) {
        setState(() => _message = 'A lista foi recebida, mas não contém canais reconhecíveis.');
        return;
      }

      // A lista e o guia carregam em segundo plano; a emissão só começa
      // quando o utilizador abre explicitamente o separador TV.

      final programmes = <_KMTvProgramme>[];
      try {
        final epgResponse = await epgFuture;
        if (epgResponse.statusCode >= 200 && epgResponse.statusCode < 300) {
          final xml = XmlDocument.parse(utf8.decode(epgResponse.bodyBytes, allowMalformed: true));
          String normaliseEpgName(String value) =>
              value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          for (final channelNode in xml.findAllElements('channel')) {
            final epgId = channelNode.getAttribute('id') ?? '';
            if (epgId.isEmpty) continue;
            for (final display in channelNode.findElements('display-name')) {
              final alias = normaliseEpgName(display.innerText);
              if (alias.isNotEmpty) _epgChannelAliases[alias] = epgId;
            }
          }
          for (final node in xml.findAllElements('programme')) {
            final channelId = node.getAttribute('channel') ?? '';
            final start = _parseXmlTvDate(node.getAttribute('start') ?? '');
            final stop = _parseXmlTvDate(node.getAttribute('stop') ?? '');
            final titleNodes = node.findElements('title');
            final title = titleNodes.isEmpty ? '' : _decode(titleNodes.first.innerText);
            if (channelId.isNotEmpty && start != null && stop != null && title.isNotEmpty) {
              programmes.add(_KMTvProgramme(title, channelId, start, stop));
            }
          }
        }
      } catch (_) {
        // Falha do guia não deve interromper a transmissão em direto.
      }
      if (!mounted) return;
      await Future.wait([
        _loadOfficialSicEpg(_channels, programmes),
        _loadOfficialRtpEpg(_channels, programmes),
        _loadOfficialTviEpg(_channels, programmes),
      ]);
      if (mounted) setState(() {
        _programmes..clear()..addAll(programmes);
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _message = 'Não foi possível obter a lista de canais. Confirma a ligação e tenta novamente.'; });
    }
  }

  Future<void> _loadOfficialTviEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final tviChannels = channels.where((channel) =>
      channel.name.toLowerCase().trim() == 'tvi' ||
      channel.name.toLowerCase().trim() == 'tvi hd').toList();
    if (tviChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    for (final channel in tviChannels) {
      try {
        final uri = Uri.https('tvi.iol.pt', '/emissao/dia/tvi', {'data': date});
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final html = utf8.decode(response.bodyBytes, allowMalformed: true);
        final rowPattern = RegExp(
          r'''<[^>]*class=["'][^"']*guiatv-linha[^"']*["'][^>]*>([\s\S]*?)(?=<[^>]*class=["'][^"']*guiatv-linha|$)''',
          caseSensitive: false,
        );
        final rows = rowPattern.allMatches(html).toList();
        final items = <({String title, DateTime start})>[];
        String plainText(String value) => _decode(value
          .replaceAll(RegExp(r'<[^>]*>'), ' ')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&#160;', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')).trim();
        for (final match in rows) {
          final row = match.group(1) ?? '';
          final timeMatch = RegExp(
            r'''class=["'][^"']*hora[^"']*["'][^>]*>([\s\S]*?)</''',
            caseSensitive: false,
          ).firstMatch(row);
          final titleMatch = RegExp(
            r'''class=["'][^"']*guiatv-programa[^"']*["'][^>]*>[\s\S]*?<h2[^>]*>([\s\S]*?)</h2>''',
            caseSensitive: false,
          ).firstMatch(row);
          final time = plainText(timeMatch?.group(1) ?? '');
          final title = plainText(titleMatch?.group(1) ?? '');
          final clock = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(time);
          if (clock == null || title.isEmpty) continue;
          final start = DateTime(today.year, today.month, today.day,
            int.parse(clock.group(1)!), int.parse(clock.group(2)!));
          items.add((title: title, start: start));
        }
        items.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < items.length; i++) {
          final start = items[i].start;
          final stop = i + 1 < items.length
            ? items[i + 1].start
            : start.add(const Duration(minutes: 30));
          if (stop.isAfter(start)) {
            programmes.add(_KMTvProgramme(items[i].title, channel.id,
              start.toUtc(), stop.toUtc()));
          }
        }
      } catch (_) {
        // A grelha XMLTV mantém-se como alternativa se o site oficial falhar.
      }
    }
  }

  Future<void> _loadOfficialRtpEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final rtpChannels = <_KMTvChannel, String>{};
    for (final channel in channels) {
      final name = channel.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (name.startsWith('rtp1')) rtpChannels[channel] = '1';
      else if (name.startsWith('rtp2')) rtpChannels[channel] = '8';
      else if (name.startsWith('rtp3') || name.startsWith('rtpnoticias')) rtpChannels[channel] = '7';
    }
    if (rtpChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.day}-${today.month}-${today.year}';
    await Future.wait(rtpChannels.entries.map((entry) async {
      final channel = entry.key;
      final code = entry.value;
      try {
        final uri = Uri.https('www.rtp.pt',
          '/EPG/json/rtp-channels-page/list-grid/tv/$code/$date/lis');
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! Map || data['result'] is! Map) return;
        final result = data['result'] as Map;
        final items = <Map>[];
        for (final value in result.values) {
          if (value is List) items.addAll(value.whereType<Map>());
        }
        final entries = <({String title, DateTime start})>[];
        for (final item in items) {
          final title = (item['name'] ?? '').toString().trim();
          final rawDate = (item['date'] ?? '').toString().trim();
          final start = DateTime.tryParse(rawDate);
          if (title.isNotEmpty && start != null) entries.add((title: title, start: start));
        }
        entries.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < entries.length; i++) {
          final current = entries[i];
          final stop = i + 1 < entries.length
            ? entries[i + 1].start
            : current.start.add(const Duration(minutes: 30));
          if (!stop.isAfter(current.start)) continue;
          programmes.add(_KMTvProgramme(
            current.title,
            channel.id,
            current.start.toUtc(),
            stop.toUtc(),
          ));
        }
      } catch (_) {
        // Manter o XMLTV se a API oficial da RTP estiver temporariamente indisponível.
      }
    }));
  }

  Future<void> _loadOfficialSicEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final sicChannels = channels.where((channel) => channel.name.toLowerCase().startsWith('sic')).toList();
    if (sicChannels.isEmpty) return;
    final officialIds = <String, String>{};
    try {
      final response = await _client.get(Uri.https('opto.sic.pt', '/api/v1/content/channel')).timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is List) for (final item in data.whereType<Map>()) {
          final id = (item['id'] ?? '').toString().trim();
          final name = (item['name'] ?? '').toString().toLowerCase().trim();
          if (id.isNotEmpty && name.isNotEmpty) officialIds[name] = id;
        }
      }
    } catch (_) {}
    final start = DateTime.now().toUtc();
    final end = start.add(const Duration(days: 1));
    final startEpoch = start.millisecondsSinceEpoch ~/ 1000;
    final endEpoch = end.millisecondsSinceEpoch ~/ 1000;
    await Future.wait(sicChannels.map((channel) async {
      final name = channel.name.toLowerCase();
      final matches = officialIds.entries.where((entry) => name == entry.key || name.contains(entry.key) || entry.key.contains(name)).toList()
        ..sort((a, b) {
          final aExact = name == a.key ? 1 : 0;
          final bExact = name == b.key ? 1 : 0;
          if (aExact != bExact) return bExact.compareTo(aExact);
          return b.key.length.compareTo(a.key.length);
        });
      final sicId = matches.isEmpty ? '' : matches.first.value;
      if (sicId.isEmpty) return;
      try {
        final uri = Uri.https('opto.sic.pt', '/api/v1/content/epg', {
          'startDate': '$startEpoch',
          'endDate': '$endEpoch',
          'channels': sicId,
        });
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! List) return;
        for (final item in data.whereType<Map>()) {
          final title = (item['title'] ?? '').toString().trim();
          final startValue = int.tryParse((item['start_time'] ?? '').toString());
          final stopValue = int.tryParse((item['end_time'] ?? '').toString());
          if (title.isEmpty || startValue == null || stopValue == null || stopValue <= startValue) continue;
          programmes.add(_KMTvProgramme(
            title,
            channel.id,
            DateTime.fromMillisecondsSinceEpoch(startValue * 1000, isUtc: true),
            DateTime.fromMillisecondsSinceEpoch(stopValue * 1000, isUtc: true),
          ));
        }
      } catch (_) {
        // Se a fonte oficial estiver indisponível, manter a grelha XMLTV existente.
      }
    }));
  }

  DateTime? _parseXmlTvDate(String value) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-])(\d{2})(\d{2}))?').firstMatch(value);
    if (m == null) return null;
    try {
      final date = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
      if (m[7] == null) return date;
      final offset = Duration(hours: int.parse(m[8]!), minutes: int.parse(m[9]!));
      return m[7] == '+' ? date.subtract(offset) : date.add(offset);
    } catch (_) { return null; }
  }
  _KMTvProgramme? _programme(_KMTvChannel channel, {bool next = false}) {
    if (channel.id.isEmpty) return null;
    final now = DateTime.now().toUtc();
    String key(String value) => value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final channelKeys = {
      key(channel.id), key(channel.name),
      _epgChannelAliases[key(channel.id)] ?? '',
      _epgChannelAliases[key(channel.name)] ?? '',
    }..remove('');
    final list = _programmes.where((p) =>
      channelKeys.contains(key(p.channelId))).toList()
      ..sort((a,b) => a.start.compareTo(b.start));
    for (final p in list) { if (next ? p.start.isAfter(now) : (!now.isBefore(p.start) && now.isBefore(p.stop))) return p; }
    return null;
  }

  void _openFullscreenRoute(bool tv) {
    if (!widget.embedded || _playerRouteOpen || !mounted) return;
    _playerRouteOpen = true;
    Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, __, ___) => WillPopScope(
        onWillPop: _onBack,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: _playerView(tv),
        ),
      ),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
    )).then((_) {
      _playerRouteOpen = false;
      if (mounted && _fullScreen) setState(() { _fullScreen = false; _starting = false; _controls = true; });
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    });
  }

  Future<void> _playChannel(int index, {bool fullscreen = true, bool fallback = false}) async {
    if (index < 0 || index >= _channels.length) return;
    final channel = _channels[index];
    // Stop the previous embedded site player before changing channel so its
    // audio cannot continue behind the next stream.
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    final isTvDevice = MediaQuery.of(context).size.width > 700;
    final useFullscreen = fullscreen && isTvDevice;
    setState(() {
      _miniPlayerCollapsed = false;
      _webChannelMode = false;
      _webChannelController = null;
      _selected = index; _fullScreen = useFullscreen; _starting = true;
      _controls = true; _message = null; _tvNativeReady = false;
      _tvNativePlaying = false; _tvNativeBuffering = true;
    });
    widget.onStateChanged?.call();
    if (useFullscreen) {
      _openFullscreenRoute(true);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    try {
      final officialUrl = _officialServiceUrl(channel);
      if (officialUrl != null) {
        await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
        final controller = await _createTvWebController(officialUrl)
            .timeout(const Duration(seconds: 20));
        if (!mounted || _selected != index) return;
        _webChannelController = controller;
        _webChannelMode = true;
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await _webVideoCommand('open', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        final playResult = await _webVideoCommand('play', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final webState = playResult['found'] == true
            ? await _webVideoCommand('state', target: controller)
            : playResult;
        if (!mounted || _selected != index) return;
        setState(() {
          _tvNativeReady = true;
          _tvNativePlaying = webState['playing'] == true;
          _tvNativeBuffering = false;
          _starting = false;
          _controls = true;
          _message = webState['found'] != true
              ? 'Página do serviço aberta. O leitor não ficou acessível aos controlos KM; se necessário, inicia a emissão no próprio site.'
              : webState['playing'] == true
                  ? null
                  : 'Leitor encontrado, mas o serviço não autorizou o arranque automático. Inicia a emissão no botão do próprio leitor.';
        });
        widget.onStateChanged?.call();
        _revealControls(focusPlay: true);
        return;
      }
      final lower = channel.url.toLowerCase();
      final mime = lower.contains('.mpd') ? 'application/dash+xml'
          : lower.contains('.m3u8') ? 'application/x-mpegURL'
          : lower.contains('.ts') ? 'video/mp2t'
          : lower.contains('.mp4') ? 'video/mp4'
          : lower.contains('.webm') ? 'video/webm'
          : 'application/x-mpegURL';
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
        'Accept': '*/*',
        ...channel.headers,
      };
      await _tvNativeChannel.invokeMethod('playNative', {
        'videoUrl': channel.url,
        'videoMimeType': mime,
        'headers': headers,
        if (channel.drmScheme.isNotEmpty && channel.drmLicenseUrl.isNotEmpty) ...{
          'drmScheme': channel.drmScheme,
          'drmLicenseUrl': channel.drmLicenseUrl,
          'drmHeaders': headers,
        },
        'playWhenReady': true,
        'startMediaService': false,
      }).timeout(const Duration(seconds: 12));
      _startTvNativePolling();
      var ready = false;
      for (var attempt = 0; attempt < 70 && mounted && _selected == index; attempt++) {
        await Future.delayed(const Duration(milliseconds: 400));
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (state?['ready'] == true) { ready = true; break; }
        final error = (state?['error'] ?? '').toString();
        if (error.isNotEmpty) throw StateError(error);
      }
      if (!ready) throw TimeoutException('A transmissão não ficou pronta a tempo.');
      if (!mounted || _selected != index) return;
      await _setTvVolume();
      setState(() {
        _tvNativeReady = true; _tvNativePlaying = true;
        _tvNativeBuffering = false; _starting = false; _controls = false;
      });
      widget.onStateChanged?.call();
      _scheduleHide();
    } catch (error) {
      if (!mounted || _selected != index) return;
      await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
      setState(() {
        _tvNativeReady = false; _tvNativePlaying = false;
        _tvNativeBuffering = false; _starting = false;
      });
      if (fallback && index + 1 < _channels.length) {
        await _playChannel(index + 1, fullscreen: fullscreen, fallback: true);
      } else {
        setState(() => _message = 'Não foi possível reproduzir ${channel.name}. ${error.toString()}');
      }
      widget.onStateChanged?.call();
    }
  }


  String? _officialServiceUrl(_KMTvChannel channel) {
    final name = _normaliseTvName(channel.name);
    if (name == 'rtp1') return 'https://www.rtp.pt/play/direto/rtp1';
    if (name == 'rtp2') return 'https://www.rtp.pt/play/direto/rtp2';
    if (name == 'rtpnoticias' || name == 'rtp3') return 'https://www.rtp.pt/play/direto/rtp3';
    if (name.startsWith('rtp')) return 'https://www.rtp.pt/play/';
    if (name == 'sic' || name == 'sicnoticias') return 'https://sic.pt/direto/';
    if (name == 'tvi' || name == 'vmais' || name == 'tvificcao' ||
        name == 'tvireality' || name == 'tviinternacional') return 'https://tviplayer.iol.pt/direto';
    if (name == 'now') return 'https://www.nowcanal.pt/';
    if (name == 'cnnportugal') return 'https://cnnportugal.iol.pt/';
    if (name == 'cmtv') return 'https://oca-multimedia-tvemdireto.blogspot.com/p/cmtv.html';
    if (name.startsWith('sporttv')) return 'https://www.sporttv.pt/';
    if (name.startsWith('dazn')) return 'https://www.dazn.com/pt-PT/home';
    if (name.startsWith('eurosport')) return 'https://www.eurosport.pt/';
    if (name == 'canal11') return 'https://www.canal11.pt/';
    if (name == 'abolatv') return 'https://www.abola.pt/tv';
    if (name == 'portocanal') return 'https://portocanal.sapo.pt/';
    if (name == 'artv') return 'https://www.parlamento.pt/TV/';
    return null;
  }

  Future<WebViewController> _createTvWebController(String url) async {
    final controller = WebViewController();
    final pageLoaded = Completer<void>();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0xFF000000));
    await controller.setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) {
        if (!pageLoaded.isCompleted) pageLoaded.complete();
      },
      onWebResourceError: (error) {
        if (error.isForMainFrame == true && !pageLoaded.isCompleted) {
          pageLoaded.complete();
        }
        if (!mounted || error.isForMainFrame != true) return;
        setState(() => _message =
          'O serviço web não conseguiu carregar (${error.description}). Confirma a ligação ou tenta novamente.');
      },
    ));
    if (controller.platform is AndroidWebViewController) {
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }
    await controller.loadRequest(Uri.parse(url));
    try {
      await pageLoaded.future.timeout(const Duration(seconds: 15));
    } catch (_) {
      // Alguns serviços mantêm pedidos de página abertos; o WebView continua
      // visível e a verificação do leitor é feita depois da navegação.
    }
    return controller;
  }

  Future<void> _openOfficialService() async {
    if (_selected < 0 || _selected >= _channels.length) return;
    final url = _officialServiceUrl(_channels[_selected]);
    if (url == null) return;
    try {
      final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        setState(() => _message = 'Não foi possível abrir a transmissão. Verifica a ligação à internet e tenta novamente.');
      }
    } catch (_) {
      if (mounted) setState(() => _message = 'Não foi possível abrir o serviço oficial. Verifica a ligação à internet e tenta novamente.');
    }
  }

  Future<void> _returnToChannels() async {
    _hideTimer?.cancel();
    if (mounted) setState(() { _fullScreen = false; _starting = false; _controls = true; _message = null; });
    if (_playerRouteOpen && Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }
  Future<void> _closeMiniPlayer() async {
    _hideTimer?.cancel(); _tvNativePollTimer?.cancel();
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    _webChannelController = null;
    _webChannelMode = false;
    if (mounted) setState(() {
      _miniPlayerCollapsed = false;
      _selected = -1; _starting = false; _message = null;
      _tvNativeReady = false; _tvNativePlaying = false; _tvNativeBuffering = false;
    });
    widget.onStateChanged?.call();
    await _tvNativeChannel.invokeMethod('stopNative');
  }
  Future<bool> _onBack() async { if (_fullScreen) { await _returnToChannels(); return false; } return true; }
  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _fullScreen && (_tvNativePlaying || _webChannelMode)) {
        setState(() => _controls = false);
      }
    });
  }
  void _revealControls({bool focusPlay = false}) {
    if (!_controls) setState(() => _controls = true);
    _scheduleHide();
    if (focusPlay) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fullScreen && _controls) _tvPlayFocus.requestFocus();
    });
  }
  Future<void> _changeChannel(int delta) async { if (_channels.isNotEmpty) await _playChannel((_selected + delta + _channels.length) % _channels.length); }

  @override
  Widget build(BuildContext context) {
    final tv = MediaQuery.of(context).size.width > 700;
    return WillPopScope(
      onWillPop: _fullScreen ? _onBack : (widget.embedded ? () async => true : _onBack),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: (_fullScreen && !widget.embedded) ? _playerView(tv) : _channelMenu(tv),
        ),
      ),
    );
  }

  Widget _channelMenu(bool tv) {
    final searchMatching = _channels.where((c) =>
      '${c.name} ${c.group}'.toLowerCase().contains(_filter.toLowerCase())).toList();
    final allMatching = searchMatching.where((c) =>
      _tvCategory == 1 ? _isSportsChannel(c.name) : !_isSportsChannel(c.name)).toList();
    final shown = allMatching;
    final now = DateTime.now();
    Widget tab(String label, IconData icon, bool active, VoidCallback onTap) =>
      _TvPill(label: label, icon: icon, active: active, onTap: onTap);

    final hasPlayer = this.hasPlayer;
    final playlist = _channelPlaylist(shown, tv);
    final guide = _tvSection == 1 ? _guideView(allMatching, tv, now) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 0, tv ? 30 : 4, 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              tab('Em direto', Icons.live_tv_rounded, _tvSection == 0,
                () => setState(() { _tvSection = 0; _showGuide = false; })),
              const SizedBox(width: 7),
              tab('Programação', Icons.calendar_month_rounded, _tvSection == 1,
                () => setState(() { _tvSection = 1; _showGuide = true; })),
              if (_tvSection == 0) ...[
                const SizedBox(width: 14),
                tab('Generalistas', Icons.tv_rounded, _tvCategory == 0,
                  () => setState(() => _tvCategory = 0)),
                const SizedBox(width: 7),
                tab('Desporto', Icons.sports_soccer_rounded, _tvCategory == 1,
                  () => setState(() => _tvCategory = 1)),
              ],

              if (!_loading && _programmes.isNotEmpty) ...[
                const SizedBox(width: 12),
                const Row(children: [
                  Icon(Icons.circle, color: Color(0xFFE50935), size: 7),
                  SizedBox(width: 5),
                  Text('EPG disponível', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ]),
              ],
            ]),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tv ? 30 : 4),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _filter = v),
            style: const TextStyle(color: Colors.white, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Pesquisar canais',
              hintStyle: const TextStyle(color: Colors.white38),
              prefixIcon: const Icon(Icons.search_rounded, color: Colors.white54),
              filled: true, fillColor: Colors.white.withOpacity(0.055),
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: const BorderSide(color: kBluePrimary, width: 1.4)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _loading
            ? const Center(child: CircularProgressIndicator(color: kBluePrimary))
            : _channels.isEmpty
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.live_tv_rounded, color: Colors.white38, size: 44),
                    const SizedBox(height: 12),
                    Text(_message ?? 'Não foram encontrados canais nesta lista.',
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: _loadChannels,
                      icon: const Icon(Icons.refresh_rounded), label: const Text('Tentar novamente')),
                  ]),
                ))
              : guide != null
                  ? guide
                  : tv
                    ? Padding(
                      padding: const EdgeInsets.fromLTRB(30, 2, 30, 22),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 7,
                            child: hasPlayer
                              ? Padding(
                                  padding: const EdgeInsets.only(right: 20),
                                  child: _miniChannelPlayer(true),
                                )
                              : const Center(child: CircularProgressIndicator(color: kBluePrimary)),
                          ),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.only(bottom: 10),
                                  child: Text('CANAIS', style: TextStyle(
                                    color: Colors.white70, fontSize: 12,
                                    fontWeight: FontWeight.w900, letterSpacing: 1.2)),
                                ),
                                Expanded(child: playlist),
                              ],
                            ),
                          ),
                        ],
                      ),
                    )
                    : Column(
                      children: [
                        if (hasPlayer)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                            child: _miniChannelPlayer(false),
                          ),
                        Expanded(child: playlist),
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _channelPlaylist(List<_KMTvChannel> shown, bool tv) {
    if (shown.isEmpty) {
      return const Center(child: Text('Nenhum canal encontrado.',
        style: TextStyle(color: Colors.white54)));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 2 : 4, 2, tv ? 2 : 4, 20),
      itemCount: shown.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final index = _channels.indexOf(channel);
        final current = _programme(channel);
        final selected = index == _selected;
        return Focus(
          autofocus: i == 0,
          child: Builder(builder: (context) {
            final focused = Focus.of(context).hasFocus;
            return InkWell(
              onTap: () => _playChannel(index, fullscreen: false),
              borderRadius: BorderRadius.circular(14),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: EdgeInsets.all(tv ? 11 : 9),
                decoration: BoxDecoration(
                  color: selected
                    ? kBluePrimary.withOpacity(0.17)
                    : Colors.white.withOpacity(focused ? 0.09 : 0.045),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: focused ? kBlueSoft
                      : selected ? kBluePrimary.withOpacity(0.75)
                      : Colors.white.withOpacity(0.09),
                    width: focused || selected ? 1.7 : 1,
                  ),
                ),
                child: Row(children: [
                  Container(
                    width: tv ? 54 : 48, height: tv ? 54 : 48,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.30),
                      borderRadius: BorderRadius.circular(10)),
                    child: channel.logo.isNotEmpty
                      ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                          errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white60))
                      : const Icon(Icons.live_tv_rounded, color: Colors.white60),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(children: [
                        Expanded(child: Text(channel.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w900, fontSize: tv ? 14 : 13))),
                        if (selected) const Icon(Icons.equalizer_rounded,
                          color: kBlueSoft, size: 17),
                      ]),
                      const SizedBox(height: 4),
                      Text(current?.title ?? 'Emissão em direto',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 10)),
                      if (selected)
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text('A REPRODUZIR',
                            style: TextStyle(color: kBlueSoft, fontSize: 8,
                              fontWeight: FontWeight.w900, letterSpacing: 0.8)),
                        ),
                    ],
                  )),
                  const SizedBox(width: 5),
                  Icon(selected ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                    color: selected ? kBlueSoft : Colors.white38, size: 20),
                ]),
              ),
            );
          }),
        );
      },
    );
  }

  Future<void> _openChannelFullscreen() async {
    if (!mounted || _fullScreen || _selected < 0 || _selected >= _channels.length) return;
    setState(() { _fullScreen = true; _controls = false; });
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _openFullscreenRoute(true);
  }

  Widget _miniChannelPlayer(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady;
    if (_miniPlayerCollapsed) {
      return Container(
        height: tv ? 76 : 58,
        padding: EdgeInsets.symmetric(horizontal: tv ? 14 : 9, vertical: 5),
        decoration: BoxDecoration(color: const Color(0xFF090D14), borderRadius: BorderRadius.circular(13), border: Border.all(color: Colors.white.withOpacity(0.10))),
        child: Row(children: [
          SizedBox(
            width: tv ? 68 : 48,
            height: tv ? 48 : 38,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: _webChannelMode && _webChannelController != null
                  ? WebViewWidget(controller: _webChannelController!)
                  : const ColoredBox(color: Colors.black,
                      child: Icon(Icons.live_tv_rounded, color: kBlueSoft, size: 24)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
            const SizedBox(height: 2),
            Text(_tvNativeBuffering ? 'A ligar…' : (_tvNativePlaying ? 'EM DIRETO' : 'EM PAUSA'), style: const TextStyle(color: kBlueSoft, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
          ])),
          IconButton(tooltip: _tvNativePlaying ? 'Pausar' : 'Reproduzir', onPressed: !ready ? null : _toggleTvPlayback, icon: Icon(_tvNativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 25)),
          IconButton(tooltip: 'Fechar leitor e parar transmissão', onPressed: _closeMiniPlayer, icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 19)),
        ]),
      );
    }
    final current = _programme(channel);
    return Focus(
      autofocus: tv,
      onKeyEvent: (_, event) {
        if (tv && _webChannelMode) return KeyEventResult.ignored;
        if (tv && event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
             event.logicalKey == LogicalKeyboardKey.enter ||
             event.logicalKey == LogicalKeyboardKey.numpadEnter ||
             event.logicalKey == LogicalKeyboardKey.gameButtonA ||
             event.logicalKey == LogicalKeyboardKey.space)) {
          unawaited(_openChannelFullscreen());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () async {
              await _openChannelFullscreen();
            },
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF080808),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: kBluePrimary.withOpacity(0.42), width: 1.2),
                ),
                child: Stack(fit: StackFit.expand, children: [
                  if (_webChannelMode && _webChannelController != null && !_fullScreen)
                    WebViewWidget(controller: _webChannelController!)
                  else if (ready && !_fullScreen)
                    const AndroidView(viewType: 'km.exoplayer/player')
                  else
                    const Center(child: Icon(Icons.live_tv_rounded, color: Colors.white54, size: 42)),
                  if (!tv) Positioned(
                    right: 7, top: 7,
                    child: IconButton(
                      tooltip: 'Recolher para mini player',
                      onPressed: () { if (mounted) setState(() => _miniPlayerCollapsed = true); widget.onStateChanged?.call(); },
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(backgroundColor: Colors.black54),
                      icon: const Icon(Icons.close_rounded, color: Colors.white, size: 17),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 9),
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: tv ? 16 : 14)),
              const SizedBox(height: 3),
              Text(current?.title ?? 'Emissão em direto', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 10)),
            ])),
          ]),
        ],
      ),
    );
  }

  Widget _guideView(List<_KMTvChannel> shown, bool tv, DateTime now) {
    if (_programmes.isEmpty) {
      return Center(child: Text(
        'A programação EPG não está disponível neste momento.\nPodes continuar a ver os canais.',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white60, height: 1.5),
      ));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 4, tv ? 30 : 4, 24),
      itemCount: shown.length,
      separatorBuilder: (_, __) => Divider(color: Colors.white.withOpacity(0.07), height: 1),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final current = _programme(channel);
        final next = _programme(channel, next: true);
        final progress = current == null ? 0.0 :
          ((now.toUtc().difference(current.start).inSeconds /
            current.stop.difference(current.start).inSeconds).clamp(0.0, 1.0));
        return InkWell(
          onTap: () => _playChannel(_channels.indexOf(channel), fullscreen: false),
          borderRadius: BorderRadius.circular(15),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            child: Row(children: [
              SizedBox(width: tv ? 112 : 76, height: 48,
                child: channel.logo.isNotEmpty
                  ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                      errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white54))
                  : const Icon(Icons.live_tv_rounded, color: Colors.white54)),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(channel.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                const SizedBox(height: 5),
                if (current != null) ...[
                  Row(children: [
                    const Text('AGORA', style: TextStyle(color: kBluePrimary, fontSize: 9, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 7),
                    Expanded(child: Text(current.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12))),
                    Text('${TimeOfDay.fromDateTime(current.start.toLocal()).format(context)}',
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                  ]),
                  const SizedBox(height: 6),
                  ClipRRect(borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(value: progress, minHeight: 3,
                      backgroundColor: Colors.white12, valueColor: const AlwaysStoppedAnimation(kBluePrimary))),
                ] else
                  const Text('Sem informação do programa atual', style: TextStyle(color: Colors.white38, fontSize: 10)),
                if (next != null) Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text('A seguir · ${TimeOfDay.fromDateTime(next.start.toLocal()).format(context)}  ${next.title}',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 10)),
                ),
              ])),
              const SizedBox(width: 8),
              const Icon(Icons.play_circle_outline_rounded, color: Colors.white70, size: 25),
            ]),
          ),
        );
      },
    );
  }

  Widget _playerView(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady; final playing = _tvNativePlaying;
    final current = _programme(channel); final upcoming = _programme(channel, next: true);
    return Focus(autofocus: true, onKeyEvent: (_, event) {
      if (event is KeyDownEvent) {
        final key = event.logicalKey;
        if (_webChannelMode) {
          if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            _returnToChannels();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
            if (!_controls) {
              _revealControls(focusPlay: true);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          }
          if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space) {
            if (!_controls) {
              _revealControls(focusPlay: true);
            } else {
              unawaited(_toggleTvPlayback());
            }
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft) {
          if (_controls) return KeyEventResult.ignored;
          _changeChannel(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
          if (!_controls) {
            _revealControls(focusPlay: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space) {
          if (!_controls) {
            _revealControls(focusPlay: true);
          } else {
            unawaited(_toggleTvPlayback());
          }
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.browserBack) { _returnToChannels(); return KeyEventResult.handled; }
      }
      return KeyEventResult.ignored;
    }, child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _revealControls, child: Stack(fit: StackFit.expand, children: [
      if (_webChannelMode && _webChannelController != null)
        Positioned.fill(child: WebViewWidget(controller: _webChannelController!))
      else if (ready)
        const Positioned.fill(child: AndroidView(viewType: 'km.exoplayer/player'))
      else const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_starting) const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_controls) Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black.withOpacity(0.62), Colors.transparent, Colors.black.withOpacity(0.70)],
            stops: const [0, 0.48, 1]),
        ),
        child: Column(children: [
        Padding(padding: EdgeInsets.all(tv ? 26 : 10), child: Row(children: [
          IconButton(onPressed: _returnToChannels, icon: const Icon(Icons.arrow_back, color: Colors.white, size: 28)), const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, style: TextStyle(color: Colors.white, fontSize: tv ? 22 : 17, fontWeight: FontWeight.w900)),
            if (current != null) Text('EM DIRETO · ${current.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          IconButton(onPressed: () => _changeChannel(-1), icon: const Icon(Icons.skip_previous, color: Colors.white)),
          IconButton(onPressed: () => _changeChannel(1), icon: const Icon(Icons.skip_next_rounded, color: Colors.white)),
          IconButton(
            tooltip: _muted ? 'Ativar som' : 'Silenciar',
            onPressed: () async {
              _muted = !_muted;
              await _setTvVolume();
              if (mounted) setState(() {});
              _revealControls();
            },
            icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Colors.white),
          ),
          PopupMenuButton<String>(
            tooltip: 'Opções do leitor',
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
            color: const Color(0xFF21151A),
            onSelected: (value) {
              if (value == 'channels') _returnToChannels();
              if (value == 'reload') _playChannel(_selected);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'channels', child: Text('Lista de canais', style: TextStyle(color: Colors.white))),
              PopupMenuItem(value: 'reload', child: Text('Recarregar transmissão', style: TextStyle(color: Colors.white))),
            ],
          ),
        ])),
        const Spacer(),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(-1), icon: const Icon(Icons.chevron_left, color: Colors.white)),
          IconButton(
            focusNode: _tvPlayFocus,
            autofocus: true,
            iconSize: tv ? 58 : 48,
            onPressed: () { if (ready) unawaited(_toggleTvPlayback()); _revealControls(); },
            icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: Colors.white)), 
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(1), icon: const Icon(Icons.chevron_right, color: Colors.white)),
        ]),
        Padding(padding: EdgeInsets.fromLTRB(20, 10, 20, tv ? 26 : 16), child: Row(children: [
          Expanded(child: Text(upcoming == null ? 'KM TV' : 'A seguir: ${upcoming.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70))),
          Text('${_selected + 1} / ${_channels.length}', style: const TextStyle(color: Colors.white54)),
        ])),
      ])),
      if (_message != null) Positioned(
        bottom: 20, left: 18, right: 18,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xE8171115),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: kBluePrimary.withOpacity(0.35)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_message!, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 12)),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _loadChannels,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Tentar novamente'),
              style: TextButton.styleFrom(foregroundColor: kBluePrimary),
            ),
          ]),
        ),
      ),
    ])));
  }
}
), '');
      withoutQuality = withoutQuality.replaceFirst(
          RegExp(r'(fullhd|hd|fhd|uhd|4k|sd)
      if (qualityMatch != null) return qualityMatch;
    }
    return null;
  }

  bool _isSportsChannel(String name) {
    final n = _normaliseTvName(name);
    return n.startsWith('sporttv') || n.startsWith('dazn') ||
        n.startsWith('eurosport') || n == 'canal11' || n == 'abolatv';
  }

  bool _isPortugueseTvChannel(String name, String group, String url, String tvgId) {
    final n = _normaliseTvName(name);
    final g = _normaliseTvName(group);
    if (RegExp(r'radio|beach|cam|webcam|test|teste|adult|xxx').hasMatch('$n$g')) return false;
    return _canonicalTvChannel(name, tvgId) != null;
  }

  Future<Map<String, dynamic>> _webVideoCommand(
    String action, {WebViewController? target}
  ) async {
    final controller = target ?? _webChannelController;
    if (controller == null) return <String, dynamic>{};
    final volume = _muted ? 0.0 : 1.0;
    final muted = _muted ? 'true' : 'false';
    final script = '''
      (() => {
        const roots = [document];
        const seen = new Set();
        const mediaElements = [];
        const actions = [];
        while (roots.length) {
          const root = roots.shift();
          if (!root || seen.has(root)) continue;
          seen.add(root);
          try {
            root.querySelectorAll('video,audio').forEach(media => mediaElements.push(media));
            root.querySelectorAll('a,button,[role="button"]').forEach(el => actions.push(el));
            root.querySelectorAll('iframe').forEach(frame => {
              try { if (frame.contentDocument) roots.push(frame.contentDocument); } catch (_) {}
            });
          } catch (_) {}
        }
        mediaElements.sort((a, b) =>
          (b.getBoundingClientRect().width * b.getBoundingClientRect().height) -
          (a.getBoundingClientRect().width * a.getBoundingClientRect().height));
        const video = mediaElements.find(v => v.readyState >= 2) || mediaElements[0];
        const command = ${jsonEncode(action)};
        if (!video) {
          if (command === 'open') {
            const candidate = actions.find(el => {
              const label = ((el.innerText || el.getAttribute('aria-label') ||
                el.getAttribute('title') || '').trim()).toLowerCase();
              const rect = el.getBoundingClientRect();
              return label.length > 0 && label.length < 80 &&
                rect.width > 0 && rect.height > 0 &&
                /ver em direto|ver canal|assistir em direto|watch live|live tv|watch now|reproduzir|play/.test(label);
            });
            if (candidate) {
              candidate.click();
              return {found:false, playing:false, clicked:true};
            }
          }
          return {found:false, playing:false, clicked:false};
        }
        if (command === 'toggle') {
          if (video.paused || video.ended) {
            video.muted = false;
            video.volume = 1.0;
            video.play().catch(() => {});
          } else {
            video.pause();
          }
        } else if (command === 'play') {
          video.muted = false;
          video.volume = 1.0;
          video.play().catch(() => {});
        } else if (command === 'pause') {
          video.pause();
        } else if (command === 'volume') {
          video.muted = ${muted};
          video.volume = ${volume};
        } else if (command === 'state') {
          // Read the real HTML5 playback state after asynchronous play().
        }
        return {found:true, playing:!video.paused && !video.ended,
          muted:video.muted, volume:video.volume};
      })()
    ''';
    try {
      final raw = await controller.runJavaScriptReturningResult(script);
      if (raw is Map) return Map<String, dynamic>.from(raw);
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _toggleTvPlayback() async {
    if (_webChannelMode && _webChannelController != null) {
      // Liga os controlos KM ao vídeo HTML5 do serviço sempre que o site o
      // disponibiliza no documento ou num iframe da mesma origem.
      final result = await _webVideoCommand('toggle');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final state = result['found'] == true
          ? await _webVideoCommand('state')
          : result;
      if (mounted && state['found'] == true) {
        setState(() => _tvNativePlaying = state['playing'] == true);
      } else if (mounted) {
        setState(() {
          _tvNativePlaying = false;
          _message = 'O leitor deste serviço está protegido ou isolado num iframe externo. Usa os controlos oficiais apresentados na página.';
        });
      }
      _revealControls();
      return;
    }
    if (_tvNativePlaying) {
      await _tvNativeChannel.invokeMethod('pauseNative');
    } else {
      await _tvNativeChannel.invokeMethod('resumeNative');
    }
    if (mounted) setState(() => _tvNativePlaying = !_tvNativePlaying);
    _revealControls();
  }

  Future<void> _setTvVolume() async {
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('volume');
      return;
    }
    await _tvNativeChannel.invokeMethod('setVolumeNative', {'volume': _muted ? 0.0 : 1.0});
  }

  void _startTvNativePolling() {
    _tvNativePollTimer?.cancel();
    _tvNativePollTimer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
      if (!mounted || _selected < 0 || _selected >= _channels.length) return;
      try {
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (!mounted || state == null) return;
        final ready = state['ready'] == true;
        final playing = state['playing'] == true;
        final buffering = state['buffering'] == true;
        if (_tvNativeReady != ready || _tvNativePlaying != playing ||
            _tvNativeBuffering != buffering) {
          setState(() {
            _tvNativeReady = ready; _tvNativePlaying = playing;
            _tvNativeBuffering = buffering;
            if (ready) _starting = false;
          });
          widget.onStateChanged?.call();
        }
      } catch (_) {}
    });
  }

  Future<void> _loadChannels() async {
    if (mounted) setState(() { _loading = true; _message = null; });
    try {
      // A grelha de canais e a reprodução arrancam sem esperar pelo EPG.
      // O guia é carregado em paralelo e atualizado depois do primeiro canal iniciar.
      final epgFuture = _client.get(Uri.parse(_epgUrl)).timeout(const Duration(seconds: 40));
      final playlistResponse = await _client.get(Uri.parse(_m3uUrl)).timeout(const Duration(seconds: 30));
      if (playlistResponse.statusCode < 200 || playlistResponse.statusCode >= 300) throw Exception('M3U HTTP error');
      final channels = <_KMTvChannel>[];
      String? name, id, logo, group, drmScheme, drmLicenseUrl;
      final streamHeaders = <String, String>{};
      final playlist = utf8.decode(playlistResponse.bodyBytes, allowMalformed: true);
      for (final raw in const LineSplitter().convert(playlist)) {
        final line = raw.trim();
        if (line.startsWith('#EXTINF')) {
          String attr(String key) => RegExp('$key="([^"]*)"').firstMatch(line)?.group(1) ?? '';
          id = attr('tvg-id'); logo = attr('tvg-logo'); group = attr('group-title');
          name = line.contains(',') ? _decode(line.substring(line.lastIndexOf(',') + 1)) : 'Canal';
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        } else if (line.startsWith('#EXTVLCOPT:')) {
          final option = line.substring('#EXTVLCOPT:'.length);
          final split = option.indexOf('=');
          if (split > 0) {
            final key = option.substring(0, split).trim().toLowerCase();
            final value = option.substring(split + 1).trim();
            if (key == 'http-user-agent') streamHeaders['User-Agent'] = value;
            if (key == 'http-referrer' || key == 'http-referer') streamHeaders['Referer'] = value;
          }
        } else if (line.startsWith('#EXTHTTP:')) {
          try {
            final rawHeaders = jsonDecode(line.substring('#EXTHTTP:'.length));
            if (rawHeaders is Map) {
              for (final entry in rawHeaders.entries) {
                streamHeaders[entry.key.toString()] = entry.value.toString();
              }
            }
          } catch (_) {}
        } else if (line.startsWith('#KODIPROP:')) {
          final prop = line.substring('#KODIPROP:'.length);
          final split = prop.indexOf('=');
          if (split > 0) {
            final key = prop.substring(0, split).trim().toLowerCase();
            final value = prop.substring(split + 1).trim();
            if (key.endsWith('license_type')) {
              if (value.toLowerCase().contains('widevine')) drmScheme = 'widevine';
              if (value.toLowerCase().contains('clearkey')) drmScheme = 'clearkey';
            } else if (key.endsWith('license_key')) {
              final candidate = value.split('|').first.trim();
              if (candidate.startsWith('https://')) drmLicenseUrl = candidate;
            }
          }
        } else if (line.isNotEmpty && !line.startsWith('#') && name != null) {
          final uri = Uri.tryParse(line);
          final canonical = _canonicalTvChannel(name!, id ?? '');
          if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') &&
              canonical != null &&
              _isPortugueseTvChannel(name!, group ?? '', line, id ?? '')) {
            channels.add(_KMTvChannel(
              name: canonical, url: line, id: id ?? '', logo: logo ?? '',
              group: group ?? 'Portugal', headers: Map.unmodifiable(streamHeaders),
              drmScheme: drmScheme ?? '', drmLicenseUrl: drmLicenseUrl ?? '',
            ));
          }
          name = null; id = null; logo = null; group = null;
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        }
      }
      // HLS/DASH podem rejeitar pedidos Range ou usar content-types genéricos.
      // Não testar os URLs antes da reprodução: o player negocia o formato real.
      final rank = {for (var i = 0; i < _tvChannelPriority.length; i++)
        _normaliseTvName(_tvChannelPriority[i]): i};
      channels.sort((a, b) {
        final ar = rank[_normaliseTvName(a.name)] ?? 999;
        final br = rank[_normaliseTvName(b.name)] ?? 999;
        return ar.compareTo(br);
      });
      final deduplicated = <String, _KMTvChannel>{};
      for (final channel in channels) {
        deduplicated.putIfAbsent(_normaliseTvName(channel.name), () => channel);
      }
      channels
        ..clear()
        ..addAll(deduplicated.values);
      if (!mounted) return;
      setState(() {
        _channels..clear()..addAll(channels);
        _programmes.clear();
        _loading = false;
      });
      if (channels.isEmpty) {
        setState(() => _message = 'A lista foi recebida, mas não contém canais reconhecíveis.');
        return;
      }

      // A lista e o guia carregam em segundo plano; a emissão só começa
      // quando o utilizador abre explicitamente o separador TV.

      final programmes = <_KMTvProgramme>[];
      try {
        final epgResponse = await epgFuture;
        if (epgResponse.statusCode >= 200 && epgResponse.statusCode < 300) {
          final xml = XmlDocument.parse(utf8.decode(epgResponse.bodyBytes, allowMalformed: true));
          String normaliseEpgName(String value) =>
              value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          for (final channelNode in xml.findAllElements('channel')) {
            final epgId = channelNode.getAttribute('id') ?? '';
            if (epgId.isEmpty) continue;
            for (final display in channelNode.findElements('display-name')) {
              final alias = normaliseEpgName(display.innerText);
              if (alias.isNotEmpty) _epgChannelAliases[alias] = epgId;
            }
          }
          for (final node in xml.findAllElements('programme')) {
            final channelId = node.getAttribute('channel') ?? '';
            final start = _parseXmlTvDate(node.getAttribute('start') ?? '');
            final stop = _parseXmlTvDate(node.getAttribute('stop') ?? '');
            final titleNodes = node.findElements('title');
            final title = titleNodes.isEmpty ? '' : _decode(titleNodes.first.innerText);
            if (channelId.isNotEmpty && start != null && stop != null && title.isNotEmpty) {
              programmes.add(_KMTvProgramme(title, channelId, start, stop));
            }
          }
        }
      } catch (_) {
        // Falha do guia não deve interromper a transmissão em direto.
      }
      if (!mounted) return;
      await Future.wait([
        _loadOfficialSicEpg(_channels, programmes),
        _loadOfficialRtpEpg(_channels, programmes),
        _loadOfficialTviEpg(_channels, programmes),
      ]);
      if (mounted) setState(() {
        _programmes..clear()..addAll(programmes);
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _message = 'Não foi possível obter a lista de canais. Confirma a ligação e tenta novamente.'; });
    }
  }

  Future<void> _loadOfficialTviEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final tviChannels = channels.where((channel) =>
      channel.name.toLowerCase().trim() == 'tvi' ||
      channel.name.toLowerCase().trim() == 'tvi hd').toList();
    if (tviChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    for (final channel in tviChannels) {
      try {
        final uri = Uri.https('tvi.iol.pt', '/emissao/dia/tvi', {'data': date});
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final html = utf8.decode(response.bodyBytes, allowMalformed: true);
        final rowPattern = RegExp(
          r'''<[^>]*class=["'][^"']*guiatv-linha[^"']*["'][^>]*>([\s\S]*?)(?=<[^>]*class=["'][^"']*guiatv-linha|$)''',
          caseSensitive: false,
        );
        final rows = rowPattern.allMatches(html).toList();
        final items = <({String title, DateTime start})>[];
        String plainText(String value) => _decode(value
          .replaceAll(RegExp(r'<[^>]*>'), ' ')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&#160;', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')).trim();
        for (final match in rows) {
          final row = match.group(1) ?? '';
          final timeMatch = RegExp(
            r'''class=["'][^"']*hora[^"']*["'][^>]*>([\s\S]*?)</''',
            caseSensitive: false,
          ).firstMatch(row);
          final titleMatch = RegExp(
            r'''class=["'][^"']*guiatv-programa[^"']*["'][^>]*>[\s\S]*?<h2[^>]*>([\s\S]*?)</h2>''',
            caseSensitive: false,
          ).firstMatch(row);
          final time = plainText(timeMatch?.group(1) ?? '');
          final title = plainText(titleMatch?.group(1) ?? '');
          final clock = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(time);
          if (clock == null || title.isEmpty) continue;
          final start = DateTime(today.year, today.month, today.day,
            int.parse(clock.group(1)!), int.parse(clock.group(2)!));
          items.add((title: title, start: start));
        }
        items.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < items.length; i++) {
          final start = items[i].start;
          final stop = i + 1 < items.length
            ? items[i + 1].start
            : start.add(const Duration(minutes: 30));
          if (stop.isAfter(start)) {
            programmes.add(_KMTvProgramme(items[i].title, channel.id,
              start.toUtc(), stop.toUtc()));
          }
        }
      } catch (_) {
        // A grelha XMLTV mantém-se como alternativa se o site oficial falhar.
      }
    }
  }

  Future<void> _loadOfficialRtpEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final rtpChannels = <_KMTvChannel, String>{};
    for (final channel in channels) {
      final name = channel.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (name.startsWith('rtp1')) rtpChannels[channel] = '1';
      else if (name.startsWith('rtp2')) rtpChannels[channel] = '8';
      else if (name.startsWith('rtp3') || name.startsWith('rtpnoticias')) rtpChannels[channel] = '7';
    }
    if (rtpChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.day}-${today.month}-${today.year}';
    await Future.wait(rtpChannels.entries.map((entry) async {
      final channel = entry.key;
      final code = entry.value;
      try {
        final uri = Uri.https('www.rtp.pt',
          '/EPG/json/rtp-channels-page/list-grid/tv/$code/$date/lis');
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! Map || data['result'] is! Map) return;
        final result = data['result'] as Map;
        final items = <Map>[];
        for (final value in result.values) {
          if (value is List) items.addAll(value.whereType<Map>());
        }
        final entries = <({String title, DateTime start})>[];
        for (final item in items) {
          final title = (item['name'] ?? '').toString().trim();
          final rawDate = (item['date'] ?? '').toString().trim();
          final start = DateTime.tryParse(rawDate);
          if (title.isNotEmpty && start != null) entries.add((title: title, start: start));
        }
        entries.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < entries.length; i++) {
          final current = entries[i];
          final stop = i + 1 < entries.length
            ? entries[i + 1].start
            : current.start.add(const Duration(minutes: 30));
          if (!stop.isAfter(current.start)) continue;
          programmes.add(_KMTvProgramme(
            current.title,
            channel.id,
            current.start.toUtc(),
            stop.toUtc(),
          ));
        }
      } catch (_) {
        // Manter o XMLTV se a API oficial da RTP estiver temporariamente indisponível.
      }
    }));
  }

  Future<void> _loadOfficialSicEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final sicChannels = channels.where((channel) => channel.name.toLowerCase().startsWith('sic')).toList();
    if (sicChannels.isEmpty) return;
    final officialIds = <String, String>{};
    try {
      final response = await _client.get(Uri.https('opto.sic.pt', '/api/v1/content/channel')).timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is List) for (final item in data.whereType<Map>()) {
          final id = (item['id'] ?? '').toString().trim();
          final name = (item['name'] ?? '').toString().toLowerCase().trim();
          if (id.isNotEmpty && name.isNotEmpty) officialIds[name] = id;
        }
      }
    } catch (_) {}
    final start = DateTime.now().toUtc();
    final end = start.add(const Duration(days: 1));
    final startEpoch = start.millisecondsSinceEpoch ~/ 1000;
    final endEpoch = end.millisecondsSinceEpoch ~/ 1000;
    await Future.wait(sicChannels.map((channel) async {
      final name = channel.name.toLowerCase();
      final matches = officialIds.entries.where((entry) => name == entry.key || name.contains(entry.key) || entry.key.contains(name)).toList()
        ..sort((a, b) {
          final aExact = name == a.key ? 1 : 0;
          final bExact = name == b.key ? 1 : 0;
          if (aExact != bExact) return bExact.compareTo(aExact);
          return b.key.length.compareTo(a.key.length);
        });
      final sicId = matches.isEmpty ? '' : matches.first.value;
      if (sicId.isEmpty) return;
      try {
        final uri = Uri.https('opto.sic.pt', '/api/v1/content/epg', {
          'startDate': '$startEpoch',
          'endDate': '$endEpoch',
          'channels': sicId,
        });
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! List) return;
        for (final item in data.whereType<Map>()) {
          final title = (item['title'] ?? '').toString().trim();
          final startValue = int.tryParse((item['start_time'] ?? '').toString());
          final stopValue = int.tryParse((item['end_time'] ?? '').toString());
          if (title.isEmpty || startValue == null || stopValue == null || stopValue <= startValue) continue;
          programmes.add(_KMTvProgramme(
            title,
            channel.id,
            DateTime.fromMillisecondsSinceEpoch(startValue * 1000, isUtc: true),
            DateTime.fromMillisecondsSinceEpoch(stopValue * 1000, isUtc: true),
          ));
        }
      } catch (_) {
        // Se a fonte oficial estiver indisponível, manter a grelha XMLTV existente.
      }
    }));
  }

  DateTime? _parseXmlTvDate(String value) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-])(\d{2})(\d{2}))?').firstMatch(value);
    if (m == null) return null;
    try {
      final date = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
      if (m[7] == null) return date;
      final offset = Duration(hours: int.parse(m[8]!), minutes: int.parse(m[9]!));
      return m[7] == '+' ? date.subtract(offset) : date.add(offset);
    } catch (_) { return null; }
  }
  _KMTvProgramme? _programme(_KMTvChannel channel, {bool next = false}) {
    if (channel.id.isEmpty) return null;
    final now = DateTime.now().toUtc();
    String key(String value) => value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final channelKeys = {
      key(channel.id), key(channel.name),
      _epgChannelAliases[key(channel.id)] ?? '',
      _epgChannelAliases[key(channel.name)] ?? '',
    }..remove('');
    final list = _programmes.where((p) =>
      channelKeys.contains(key(p.channelId))).toList()
      ..sort((a,b) => a.start.compareTo(b.start));
    for (final p in list) { if (next ? p.start.isAfter(now) : (!now.isBefore(p.start) && now.isBefore(p.stop))) return p; }
    return null;
  }

  void _openFullscreenRoute(bool tv) {
    if (!widget.embedded || _playerRouteOpen || !mounted) return;
    _playerRouteOpen = true;
    Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, __, ___) => WillPopScope(
        onWillPop: _onBack,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: _playerView(tv),
        ),
      ),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
    )).then((_) {
      _playerRouteOpen = false;
      if (mounted && _fullScreen) setState(() { _fullScreen = false; _starting = false; _controls = true; });
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    });
  }

  Future<void> _playChannel(int index, {bool fullscreen = true, bool fallback = false}) async {
    if (index < 0 || index >= _channels.length) return;
    final channel = _channels[index];
    // Stop the previous embedded site player before changing channel so its
    // audio cannot continue behind the next stream.
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    final isTvDevice = MediaQuery.of(context).size.width > 700;
    final useFullscreen = fullscreen && isTvDevice;
    setState(() {
      _miniPlayerCollapsed = false;
      _webChannelMode = false;
      _webChannelController = null;
      _selected = index; _fullScreen = useFullscreen; _starting = true;
      _controls = true; _message = null; _tvNativeReady = false;
      _tvNativePlaying = false; _tvNativeBuffering = true;
    });
    widget.onStateChanged?.call();
    if (useFullscreen) {
      _openFullscreenRoute(true);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    try {
      final officialUrl = _officialServiceUrl(channel);
      if (officialUrl != null) {
        await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
        final controller = await _createTvWebController(officialUrl)
            .timeout(const Duration(seconds: 20));
        if (!mounted || _selected != index) return;
        _webChannelController = controller;
        _webChannelMode = true;
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await _webVideoCommand('open', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        final playResult = await _webVideoCommand('play', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final webState = playResult['found'] == true
            ? await _webVideoCommand('state', target: controller)
            : playResult;
        if (!mounted || _selected != index) return;
        setState(() {
          _tvNativeReady = true;
          _tvNativePlaying = webState['playing'] == true;
          _tvNativeBuffering = false;
          _starting = false;
          _controls = true;
          _message = webState['found'] != true
              ? 'Página do serviço aberta. O leitor não ficou acessível aos controlos KM; se necessário, inicia a emissão no próprio site.'
              : webState['playing'] == true
                  ? null
                  : 'Leitor encontrado, mas o serviço não autorizou o arranque automático. Inicia a emissão no botão do próprio leitor.';
        });
        widget.onStateChanged?.call();
        _revealControls(focusPlay: true);
        return;
      }
      final lower = channel.url.toLowerCase();
      final mime = lower.contains('.mpd') ? 'application/dash+xml'
          : lower.contains('.m3u8') ? 'application/x-mpegURL'
          : lower.contains('.ts') ? 'video/mp2t'
          : lower.contains('.mp4') ? 'video/mp4'
          : lower.contains('.webm') ? 'video/webm'
          : 'application/x-mpegURL';
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
        'Accept': '*/*',
        ...channel.headers,
      };
      await _tvNativeChannel.invokeMethod('playNative', {
        'videoUrl': channel.url,
        'videoMimeType': mime,
        'headers': headers,
        if (channel.drmScheme.isNotEmpty && channel.drmLicenseUrl.isNotEmpty) ...{
          'drmScheme': channel.drmScheme,
          'drmLicenseUrl': channel.drmLicenseUrl,
          'drmHeaders': headers,
        },
        'playWhenReady': true,
        'startMediaService': false,
      }).timeout(const Duration(seconds: 12));
      _startTvNativePolling();
      var ready = false;
      for (var attempt = 0; attempt < 70 && mounted && _selected == index; attempt++) {
        await Future.delayed(const Duration(milliseconds: 400));
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (state?['ready'] == true) { ready = true; break; }
        final error = (state?['error'] ?? '').toString();
        if (error.isNotEmpty) throw StateError(error);
      }
      if (!ready) throw TimeoutException('A transmissão não ficou pronta a tempo.');
      if (!mounted || _selected != index) return;
      await _setTvVolume();
      setState(() {
        _tvNativeReady = true; _tvNativePlaying = true;
        _tvNativeBuffering = false; _starting = false; _controls = false;
      });
      widget.onStateChanged?.call();
      _scheduleHide();
    } catch (error) {
      if (!mounted || _selected != index) return;
      await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
      setState(() {
        _tvNativeReady = false; _tvNativePlaying = false;
        _tvNativeBuffering = false; _starting = false;
      });
      if (fallback && index + 1 < _channels.length) {
        await _playChannel(index + 1, fullscreen: fullscreen, fallback: true);
      } else {
        setState(() => _message = 'Não foi possível reproduzir ${channel.name}. ${error.toString()}');
      }
      widget.onStateChanged?.call();
    }
  }


  String? _officialServiceUrl(_KMTvChannel channel) {
    final name = _normaliseTvName(channel.name);
    if (name == 'rtp1') return 'https://www.rtp.pt/play/direto/rtp1';
    if (name == 'rtp2') return 'https://www.rtp.pt/play/direto/rtp2';
    if (name == 'rtpnoticias' || name == 'rtp3') return 'https://www.rtp.pt/play/direto/rtp3';
    if (name.startsWith('rtp')) return 'https://www.rtp.pt/play/';
    if (name == 'sic' || name == 'sicnoticias') return 'https://sic.pt/direto/';
    if (name == 'tvi' || name == 'vmais' || name == 'tvificcao' ||
        name == 'tvireality' || name == 'tviinternacional') return 'https://tviplayer.iol.pt/direto';
    if (name == 'now') return 'https://www.nowcanal.pt/';
    if (name == 'cnnportugal') return 'https://cnnportugal.iol.pt/';
    if (name == 'cmtv') return 'https://oca-multimedia-tvemdireto.blogspot.com/p/cmtv.html';
    if (name.startsWith('sporttv')) return 'https://www.sporttv.pt/';
    if (name.startsWith('dazn')) return 'https://www.dazn.com/pt-PT/home';
    if (name.startsWith('eurosport')) return 'https://www.eurosport.pt/';
    if (name == 'canal11') return 'https://www.canal11.pt/';
    if (name == 'abolatv') return 'https://www.abola.pt/tv';
    if (name == 'portocanal') return 'https://portocanal.sapo.pt/';
    if (name == 'artv') return 'https://www.parlamento.pt/TV/';
    return null;
  }

  Future<WebViewController> _createTvWebController(String url) async {
    final controller = WebViewController();
    final pageLoaded = Completer<void>();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0xFF000000));
    await controller.setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) {
        if (!pageLoaded.isCompleted) pageLoaded.complete();
      },
      onWebResourceError: (error) {
        if (error.isForMainFrame == true && !pageLoaded.isCompleted) {
          pageLoaded.complete();
        }
        if (!mounted || error.isForMainFrame != true) return;
        setState(() => _message =
          'O serviço web não conseguiu carregar (${error.description}). Confirma a ligação ou tenta novamente.');
      },
    ));
    if (controller.platform is AndroidWebViewController) {
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }
    await controller.loadRequest(Uri.parse(url));
    try {
      await pageLoaded.future.timeout(const Duration(seconds: 15));
    } catch (_) {
      // Alguns serviços mantêm pedidos de página abertos; o WebView continua
      // visível e a verificação do leitor é feita depois da navegação.
    }
    return controller;
  }

  Future<void> _openOfficialService() async {
    if (_selected < 0 || _selected >= _channels.length) return;
    final url = _officialServiceUrl(_channels[_selected]);
    if (url == null) return;
    try {
      final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        setState(() => _message = 'Não foi possível abrir a transmissão. Verifica a ligação à internet e tenta novamente.');
      }
    } catch (_) {
      if (mounted) setState(() => _message = 'Não foi possível abrir o serviço oficial. Verifica a ligação à internet e tenta novamente.');
    }
  }

  Future<void> _returnToChannels() async {
    _hideTimer?.cancel();
    if (mounted) setState(() { _fullScreen = false; _starting = false; _controls = true; _message = null; });
    if (_playerRouteOpen && Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }
  Future<void> _closeMiniPlayer() async {
    _hideTimer?.cancel(); _tvNativePollTimer?.cancel();
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    _webChannelController = null;
    _webChannelMode = false;
    if (mounted) setState(() {
      _miniPlayerCollapsed = false;
      _selected = -1; _starting = false; _message = null;
      _tvNativeReady = false; _tvNativePlaying = false; _tvNativeBuffering = false;
    });
    widget.onStateChanged?.call();
    await _tvNativeChannel.invokeMethod('stopNative');
  }
  Future<bool> _onBack() async { if (_fullScreen) { await _returnToChannels(); return false; } return true; }
  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _fullScreen && (_tvNativePlaying || _webChannelMode)) {
        setState(() => _controls = false);
      }
    });
  }
  void _revealControls({bool focusPlay = false}) {
    if (!_controls) setState(() => _controls = true);
    _scheduleHide();
    if (focusPlay) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fullScreen && _controls) _tvPlayFocus.requestFocus();
    });
  }
  Future<void> _changeChannel(int delta) async { if (_channels.isNotEmpty) await _playChannel((_selected + delta + _channels.length) % _channels.length); }

  @override
  Widget build(BuildContext context) {
    final tv = MediaQuery.of(context).size.width > 700;
    return WillPopScope(
      onWillPop: _fullScreen ? _onBack : (widget.embedded ? () async => true : _onBack),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: (_fullScreen && !widget.embedded) ? _playerView(tv) : _channelMenu(tv),
        ),
      ),
    );
  }

  Widget _channelMenu(bool tv) {
    final searchMatching = _channels.where((c) =>
      '${c.name} ${c.group}'.toLowerCase().contains(_filter.toLowerCase())).toList();
    final allMatching = searchMatching.where((c) =>
      _tvCategory == 1 ? _isSportsChannel(c.name) : !_isSportsChannel(c.name)).toList();
    final shown = allMatching;
    final now = DateTime.now();
    Widget tab(String label, IconData icon, bool active, VoidCallback onTap) =>
      _TvPill(label: label, icon: icon, active: active, onTap: onTap);

    final hasPlayer = this.hasPlayer;
    final playlist = _channelPlaylist(shown, tv);
    final guide = _tvSection == 1 ? _guideView(allMatching, tv, now) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 0, tv ? 30 : 4, 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              tab('Em direto', Icons.live_tv_rounded, _tvSection == 0,
                () => setState(() { _tvSection = 0; _showGuide = false; })),
              const SizedBox(width: 7),
              tab('Programação', Icons.calendar_month_rounded, _tvSection == 1,
                () => setState(() { _tvSection = 1; _showGuide = true; })),
              if (_tvSection == 0) ...[
                const SizedBox(width: 14),
                tab('Generalistas', Icons.tv_rounded, _tvCategory == 0,
                  () => setState(() => _tvCategory = 0)),
                const SizedBox(width: 7),
                tab('Desporto', Icons.sports_soccer_rounded, _tvCategory == 1,
                  () => setState(() => _tvCategory = 1)),
              ],

              if (!_loading && _programmes.isNotEmpty) ...[
                const SizedBox(width: 12),
                const Row(children: [
                  Icon(Icons.circle, color: Color(0xFFE50935), size: 7),
                  SizedBox(width: 5),
                  Text('EPG disponível', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ]),
              ],
            ]),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tv ? 30 : 4),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _filter = v),
            style: const TextStyle(color: Colors.white, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Pesquisar canais',
              hintStyle: const TextStyle(color: Colors.white38),
              prefixIcon: const Icon(Icons.search_rounded, color: Colors.white54),
              filled: true, fillColor: Colors.white.withOpacity(0.055),
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: const BorderSide(color: kBluePrimary, width: 1.4)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _loading
            ? const Center(child: CircularProgressIndicator(color: kBluePrimary))
            : _channels.isEmpty
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.live_tv_rounded, color: Colors.white38, size: 44),
                    const SizedBox(height: 12),
                    Text(_message ?? 'Não foram encontrados canais nesta lista.',
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: _loadChannels,
                      icon: const Icon(Icons.refresh_rounded), label: const Text('Tentar novamente')),
                  ]),
                ))
              : guide != null
                  ? guide
                  : tv
                    ? Padding(
                      padding: const EdgeInsets.fromLTRB(30, 2, 30, 22),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 7,
                            child: hasPlayer
                              ? Padding(
                                  padding: const EdgeInsets.only(right: 20),
                                  child: _miniChannelPlayer(true),
                                )
                              : const Center(child: CircularProgressIndicator(color: kBluePrimary)),
                          ),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.only(bottom: 10),
                                  child: Text('CANAIS', style: TextStyle(
                                    color: Colors.white70, fontSize: 12,
                                    fontWeight: FontWeight.w900, letterSpacing: 1.2)),
                                ),
                                Expanded(child: playlist),
                              ],
                            ),
                          ),
                        ],
                      ),
                    )
                    : Column(
                      children: [
                        if (hasPlayer)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                            child: _miniChannelPlayer(false),
                          ),
                        Expanded(child: playlist),
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _channelPlaylist(List<_KMTvChannel> shown, bool tv) {
    if (shown.isEmpty) {
      return const Center(child: Text('Nenhum canal encontrado.',
        style: TextStyle(color: Colors.white54)));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 2 : 4, 2, tv ? 2 : 4, 20),
      itemCount: shown.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final index = _channels.indexOf(channel);
        final current = _programme(channel);
        final selected = index == _selected;
        return Focus(
          autofocus: i == 0,
          child: Builder(builder: (context) {
            final focused = Focus.of(context).hasFocus;
            return InkWell(
              onTap: () => _playChannel(index, fullscreen: false),
              borderRadius: BorderRadius.circular(14),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: EdgeInsets.all(tv ? 11 : 9),
                decoration: BoxDecoration(
                  color: selected
                    ? kBluePrimary.withOpacity(0.17)
                    : Colors.white.withOpacity(focused ? 0.09 : 0.045),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: focused ? kBlueSoft
                      : selected ? kBluePrimary.withOpacity(0.75)
                      : Colors.white.withOpacity(0.09),
                    width: focused || selected ? 1.7 : 1,
                  ),
                ),
                child: Row(children: [
                  Container(
                    width: tv ? 54 : 48, height: tv ? 54 : 48,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.30),
                      borderRadius: BorderRadius.circular(10)),
                    child: channel.logo.isNotEmpty
                      ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                          errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white60))
                      : const Icon(Icons.live_tv_rounded, color: Colors.white60),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(children: [
                        Expanded(child: Text(channel.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w900, fontSize: tv ? 14 : 13))),
                        if (selected) const Icon(Icons.equalizer_rounded,
                          color: kBlueSoft, size: 17),
                      ]),
                      const SizedBox(height: 4),
                      Text(current?.title ?? 'Emissão em direto',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 10)),
                      if (selected)
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text('A REPRODUZIR',
                            style: TextStyle(color: kBlueSoft, fontSize: 8,
                              fontWeight: FontWeight.w900, letterSpacing: 0.8)),
                        ),
                    ],
                  )),
                  const SizedBox(width: 5),
                  Icon(selected ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                    color: selected ? kBlueSoft : Colors.white38, size: 20),
                ]),
              ),
            );
          }),
        );
      },
    );
  }

  Future<void> _openChannelFullscreen() async {
    if (!mounted || _fullScreen || _selected < 0 || _selected >= _channels.length) return;
    setState(() { _fullScreen = true; _controls = false; });
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _openFullscreenRoute(true);
  }

  Widget _miniChannelPlayer(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady;
    if (_miniPlayerCollapsed) {
      return Container(
        height: tv ? 76 : 58,
        padding: EdgeInsets.symmetric(horizontal: tv ? 14 : 9, vertical: 5),
        decoration: BoxDecoration(color: const Color(0xFF090D14), borderRadius: BorderRadius.circular(13), border: Border.all(color: Colors.white.withOpacity(0.10))),
        child: Row(children: [
          SizedBox(
            width: tv ? 68 : 48,
            height: tv ? 48 : 38,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: _webChannelMode && _webChannelController != null
                  ? WebViewWidget(controller: _webChannelController!)
                  : const ColoredBox(color: Colors.black,
                      child: Icon(Icons.live_tv_rounded, color: kBlueSoft, size: 24)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
            const SizedBox(height: 2),
            Text(_tvNativeBuffering ? 'A ligar…' : (_tvNativePlaying ? 'EM DIRETO' : 'EM PAUSA'), style: const TextStyle(color: kBlueSoft, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
          ])),
          IconButton(tooltip: _tvNativePlaying ? 'Pausar' : 'Reproduzir', onPressed: !ready ? null : _toggleTvPlayback, icon: Icon(_tvNativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 25)),
          IconButton(tooltip: 'Fechar leitor e parar transmissão', onPressed: _closeMiniPlayer, icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 19)),
        ]),
      );
    }
    final current = _programme(channel);
    return Focus(
      autofocus: tv,
      onKeyEvent: (_, event) {
        if (tv && _webChannelMode) return KeyEventResult.ignored;
        if (tv && event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
             event.logicalKey == LogicalKeyboardKey.enter ||
             event.logicalKey == LogicalKeyboardKey.numpadEnter ||
             event.logicalKey == LogicalKeyboardKey.gameButtonA ||
             event.logicalKey == LogicalKeyboardKey.space)) {
          unawaited(_openChannelFullscreen());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () async {
              await _openChannelFullscreen();
            },
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF080808),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: kBluePrimary.withOpacity(0.42), width: 1.2),
                ),
                child: Stack(fit: StackFit.expand, children: [
                  if (_webChannelMode && _webChannelController != null && !_fullScreen)
                    WebViewWidget(controller: _webChannelController!)
                  else if (ready && !_fullScreen)
                    const AndroidView(viewType: 'km.exoplayer/player')
                  else
                    const Center(child: Icon(Icons.live_tv_rounded, color: Colors.white54, size: 42)),
                  if (!tv) Positioned(
                    right: 7, top: 7,
                    child: IconButton(
                      tooltip: 'Recolher para mini player',
                      onPressed: () { if (mounted) setState(() => _miniPlayerCollapsed = true); widget.onStateChanged?.call(); },
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(backgroundColor: Colors.black54),
                      icon: const Icon(Icons.close_rounded, color: Colors.white, size: 17),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 9),
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: tv ? 16 : 14)),
              const SizedBox(height: 3),
              Text(current?.title ?? 'Emissão em direto', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 10)),
            ])),
          ]),
        ],
      ),
    );
  }

  Widget _guideView(List<_KMTvChannel> shown, bool tv, DateTime now) {
    if (_programmes.isEmpty) {
      return Center(child: Text(
        'A programação EPG não está disponível neste momento.\nPodes continuar a ver os canais.',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white60, height: 1.5),
      ));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 4, tv ? 30 : 4, 24),
      itemCount: shown.length,
      separatorBuilder: (_, __) => Divider(color: Colors.white.withOpacity(0.07), height: 1),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final current = _programme(channel);
        final next = _programme(channel, next: true);
        final progress = current == null ? 0.0 :
          ((now.toUtc().difference(current.start).inSeconds /
            current.stop.difference(current.start).inSeconds).clamp(0.0, 1.0));
        return InkWell(
          onTap: () => _playChannel(_channels.indexOf(channel), fullscreen: false),
          borderRadius: BorderRadius.circular(15),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            child: Row(children: [
              SizedBox(width: tv ? 112 : 76, height: 48,
                child: channel.logo.isNotEmpty
                  ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                      errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white54))
                  : const Icon(Icons.live_tv_rounded, color: Colors.white54)),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(channel.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                const SizedBox(height: 5),
                if (current != null) ...[
                  Row(children: [
                    const Text('AGORA', style: TextStyle(color: kBluePrimary, fontSize: 9, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 7),
                    Expanded(child: Text(current.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12))),
                    Text('${TimeOfDay.fromDateTime(current.start.toLocal()).format(context)}',
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                  ]),
                  const SizedBox(height: 6),
                  ClipRRect(borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(value: progress, minHeight: 3,
                      backgroundColor: Colors.white12, valueColor: const AlwaysStoppedAnimation(kBluePrimary))),
                ] else
                  const Text('Sem informação do programa atual', style: TextStyle(color: Colors.white38, fontSize: 10)),
                if (next != null) Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text('A seguir · ${TimeOfDay.fromDateTime(next.start.toLocal()).format(context)}  ${next.title}',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 10)),
                ),
              ])),
              const SizedBox(width: 8),
              const Icon(Icons.play_circle_outline_rounded, color: Colors.white70, size: 25),
            ]),
          ),
        );
      },
    );
  }

  Widget _playerView(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady; final playing = _tvNativePlaying;
    final current = _programme(channel); final upcoming = _programme(channel, next: true);
    return Focus(autofocus: true, onKeyEvent: (_, event) {
      if (event is KeyDownEvent) {
        final key = event.logicalKey;
        if (_webChannelMode) {
          if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            _returnToChannels();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
            if (!_controls) {
              _revealControls(focusPlay: true);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          }
          if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space) {
            if (!_controls) {
              _revealControls(focusPlay: true);
            } else {
              unawaited(_toggleTvPlayback());
            }
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft) {
          if (_controls) return KeyEventResult.ignored;
          _changeChannel(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
          if (!_controls) {
            _revealControls(focusPlay: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space) {
          if (!_controls) {
            _revealControls(focusPlay: true);
          } else {
            unawaited(_toggleTvPlayback());
          }
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.browserBack) { _returnToChannels(); return KeyEventResult.handled; }
      }
      return KeyEventResult.ignored;
    }, child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _revealControls, child: Stack(fit: StackFit.expand, children: [
      if (_webChannelMode && _webChannelController != null)
        Positioned.fill(child: WebViewWidget(controller: _webChannelController!))
      else if (ready)
        const Positioned.fill(child: AndroidView(viewType: 'km.exoplayer/player'))
      else const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_starting) const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_controls) Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black.withOpacity(0.62), Colors.transparent, Colors.black.withOpacity(0.70)],
            stops: const [0, 0.48, 1]),
        ),
        child: Column(children: [
        Padding(padding: EdgeInsets.all(tv ? 26 : 10), child: Row(children: [
          IconButton(onPressed: _returnToChannels, icon: const Icon(Icons.arrow_back, color: Colors.white, size: 28)), const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, style: TextStyle(color: Colors.white, fontSize: tv ? 22 : 17, fontWeight: FontWeight.w900)),
            if (current != null) Text('EM DIRETO · ${current.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          IconButton(onPressed: () => _changeChannel(-1), icon: const Icon(Icons.skip_previous, color: Colors.white)),
          IconButton(onPressed: () => _changeChannel(1), icon: const Icon(Icons.skip_next_rounded, color: Colors.white)),
          IconButton(
            tooltip: _muted ? 'Ativar som' : 'Silenciar',
            onPressed: () async {
              _muted = !_muted;
              await _setTvVolume();
              if (mounted) setState(() {});
              _revealControls();
            },
            icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Colors.white),
          ),
          PopupMenuButton<String>(
            tooltip: 'Opções do leitor',
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
            color: const Color(0xFF21151A),
            onSelected: (value) {
              if (value == 'channels') _returnToChannels();
              if (value == 'reload') _playChannel(_selected);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'channels', child: Text('Lista de canais', style: TextStyle(color: Colors.white))),
              PopupMenuItem(value: 'reload', child: Text('Recarregar transmissão', style: TextStyle(color: Colors.white))),
            ],
          ),
        ])),
        const Spacer(),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(-1), icon: const Icon(Icons.chevron_left, color: Colors.white)),
          IconButton(
            focusNode: _tvPlayFocus,
            autofocus: true,
            iconSize: tv ? 58 : 48,
            onPressed: () { if (ready) unawaited(_toggleTvPlayback()); _revealControls(); },
            icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: Colors.white)), 
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(1), icon: const Icon(Icons.chevron_right, color: Colors.white)),
        ]),
        Padding(padding: EdgeInsets.fromLTRB(20, 10, 20, tv ? 26 : 16), child: Row(children: [
          Expanded(child: Text(upcoming == null ? 'KM TV' : 'A seguir: ${upcoming.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70))),
          Text('${_selected + 1} / ${_channels.length}', style: const TextStyle(color: Colors.white54)),
        ])),
      ])),
      if (_message != null) Positioned(
        bottom: 20, left: 18, right: 18,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xE8171115),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: kBluePrimary.withOpacity(0.35)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_message!, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 12)),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _loadChannels,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Tentar novamente'),
              style: TextButton.styleFrom(foregroundColor: kBluePrimary),
            ),
          ]),
        ),
      ),
    ])));
  }
}
), '');
      final qualityMatch = aliases[withoutQuality];
      if (qualityMatch != null) return qualityMatch;
    }
    return null;
  }

  bool _isSportsChannel(String name) {
    final n = _normaliseTvName(name);
    return n.startsWith('sporttv') || n.startsWith('dazn') ||
        n.startsWith('eurosport') || n == 'canal11' || n == 'abolatv';
  }

  bool _isPortugueseTvChannel(String name, String group, String url, String tvgId) {
    final n = _normaliseTvName(name);
    final g = _normaliseTvName(group);
    if (RegExp(r'radio|beach|cam|webcam|test|teste|adult|xxx').hasMatch('$n$g')) return false;
    return _canonicalTvChannel(name, tvgId) != null;
  }

  Future<Map<String, dynamic>> _webVideoCommand(
    String action, {WebViewController? target}
  ) async {
    final controller = target ?? _webChannelController;
    if (controller == null) return <String, dynamic>{};
    final volume = _muted ? 0.0 : 1.0;
    final muted = _muted ? 'true' : 'false';
    final script = '''
      (() => {
        const roots = [document];
        const seen = new Set();
        const mediaElements = [];
        const actions = [];
        while (roots.length) {
          const root = roots.shift();
          if (!root || seen.has(root)) continue;
          seen.add(root);
          try {
            root.querySelectorAll('video,audio').forEach(media => mediaElements.push(media));
            root.querySelectorAll('a,button,[role="button"]').forEach(el => actions.push(el));
            root.querySelectorAll('iframe').forEach(frame => {
              try { if (frame.contentDocument) roots.push(frame.contentDocument); } catch (_) {}
            });
          } catch (_) {}
        }
        mediaElements.sort((a, b) =>
          (b.getBoundingClientRect().width * b.getBoundingClientRect().height) -
          (a.getBoundingClientRect().width * a.getBoundingClientRect().height));
        const video = mediaElements.find(v => v.readyState >= 2) || mediaElements[0];
        const command = ${jsonEncode(action)};
        if (!video) {
          if (command === 'open') {
            const candidate = actions.find(el => {
              const label = ((el.innerText || el.getAttribute('aria-label') ||
                el.getAttribute('title') || '').trim()).toLowerCase();
              const rect = el.getBoundingClientRect();
              return label.length > 0 && label.length < 80 &&
                rect.width > 0 && rect.height > 0 &&
                /ver em direto|ver canal|assistir em direto|watch live|live tv|watch now|reproduzir|play/.test(label);
            });
            if (candidate) {
              candidate.click();
              return {found:false, playing:false, clicked:true};
            }
          }
          return {found:false, playing:false, clicked:false};
        }
        if (command === 'toggle') {
          if (video.paused || video.ended) {
            video.muted = false;
            video.volume = 1.0;
            video.play().catch(() => {});
          } else {
            video.pause();
          }
        } else if (command === 'play') {
          video.muted = false;
          video.volume = 1.0;
          video.play().catch(() => {});
        } else if (command === 'pause') {
          video.pause();
        } else if (command === 'volume') {
          video.muted = ${muted};
          video.volume = ${volume};
        } else if (command === 'state') {
          // Read the real HTML5 playback state after asynchronous play().
        }
        return {found:true, playing:!video.paused && !video.ended,
          muted:video.muted, volume:video.volume};
      })()
    ''';
    try {
      final raw = await controller.runJavaScriptReturningResult(script);
      if (raw is Map) return Map<String, dynamic>.from(raw);
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _toggleTvPlayback() async {
    if (_webChannelMode && _webChannelController != null) {
      // Liga os controlos KM ao vídeo HTML5 do serviço sempre que o site o
      // disponibiliza no documento ou num iframe da mesma origem.
      final result = await _webVideoCommand('toggle');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      final state = result['found'] == true
          ? await _webVideoCommand('state')
          : result;
      if (mounted && state['found'] == true) {
        setState(() => _tvNativePlaying = state['playing'] == true);
      } else if (mounted) {
        setState(() {
          _tvNativePlaying = false;
          _message = 'O leitor deste serviço está protegido ou isolado num iframe externo. Usa os controlos oficiais apresentados na página.';
        });
      }
      _revealControls();
      return;
    }
    if (_tvNativePlaying) {
      await _tvNativeChannel.invokeMethod('pauseNative');
    } else {
      await _tvNativeChannel.invokeMethod('resumeNative');
    }
    if (mounted) setState(() => _tvNativePlaying = !_tvNativePlaying);
    _revealControls();
  }

  Future<void> _setTvVolume() async {
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('volume');
      return;
    }
    await _tvNativeChannel.invokeMethod('setVolumeNative', {'volume': _muted ? 0.0 : 1.0});
  }

  void _startTvNativePolling() {
    _tvNativePollTimer?.cancel();
    _tvNativePollTimer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
      if (!mounted || _selected < 0 || _selected >= _channels.length) return;
      try {
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (!mounted || state == null) return;
        final ready = state['ready'] == true;
        final playing = state['playing'] == true;
        final buffering = state['buffering'] == true;
        if (_tvNativeReady != ready || _tvNativePlaying != playing ||
            _tvNativeBuffering != buffering) {
          setState(() {
            _tvNativeReady = ready; _tvNativePlaying = playing;
            _tvNativeBuffering = buffering;
            if (ready) _starting = false;
          });
          widget.onStateChanged?.call();
        }
      } catch (_) {}
    });
  }

  Future<void> _loadChannels() async {
    if (mounted) setState(() { _loading = true; _message = null; });
    try {
      // A grelha de canais e a reprodução arrancam sem esperar pelo EPG.
      // O guia é carregado em paralelo e atualizado depois do primeiro canal iniciar.
      final epgFuture = _client.get(Uri.parse(_epgUrl)).timeout(const Duration(seconds: 40));
      final playlistResponse = await _client.get(Uri.parse(_m3uUrl)).timeout(const Duration(seconds: 30));
      if (playlistResponse.statusCode < 200 || playlistResponse.statusCode >= 300) throw Exception('M3U HTTP error');
      final channels = <_KMTvChannel>[];
      String? name, id, logo, group, drmScheme, drmLicenseUrl;
      final streamHeaders = <String, String>{};
      final playlist = utf8.decode(playlistResponse.bodyBytes, allowMalformed: true);
      for (final raw in const LineSplitter().convert(playlist)) {
        final line = raw.trim();
        if (line.startsWith('#EXTINF')) {
          String attr(String key) => RegExp('$key="([^"]*)"').firstMatch(line)?.group(1) ?? '';
          id = attr('tvg-id'); logo = attr('tvg-logo'); group = attr('group-title');
          name = line.contains(',') ? _decode(line.substring(line.lastIndexOf(',') + 1)) : 'Canal';
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        } else if (line.startsWith('#EXTVLCOPT:')) {
          final option = line.substring('#EXTVLCOPT:'.length);
          final split = option.indexOf('=');
          if (split > 0) {
            final key = option.substring(0, split).trim().toLowerCase();
            final value = option.substring(split + 1).trim();
            if (key == 'http-user-agent') streamHeaders['User-Agent'] = value;
            if (key == 'http-referrer' || key == 'http-referer') streamHeaders['Referer'] = value;
          }
        } else if (line.startsWith('#EXTHTTP:')) {
          try {
            final rawHeaders = jsonDecode(line.substring('#EXTHTTP:'.length));
            if (rawHeaders is Map) {
              for (final entry in rawHeaders.entries) {
                streamHeaders[entry.key.toString()] = entry.value.toString();
              }
            }
          } catch (_) {}
        } else if (line.startsWith('#KODIPROP:')) {
          final prop = line.substring('#KODIPROP:'.length);
          final split = prop.indexOf('=');
          if (split > 0) {
            final key = prop.substring(0, split).trim().toLowerCase();
            final value = prop.substring(split + 1).trim();
            if (key.endsWith('license_type')) {
              if (value.toLowerCase().contains('widevine')) drmScheme = 'widevine';
              if (value.toLowerCase().contains('clearkey')) drmScheme = 'clearkey';
            } else if (key.endsWith('license_key')) {
              final candidate = value.split('|').first.trim();
              if (candidate.startsWith('https://')) drmLicenseUrl = candidate;
            }
          }
        } else if (line.isNotEmpty && !line.startsWith('#') && name != null) {
          final uri = Uri.tryParse(line);
          final canonical = _canonicalTvChannel(name!, id ?? '');
          if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https') &&
              canonical != null &&
              _isPortugueseTvChannel(name!, group ?? '', line, id ?? '')) {
            channels.add(_KMTvChannel(
              name: canonical, url: line, id: id ?? '', logo: logo ?? '',
              group: group ?? 'Portugal', headers: Map.unmodifiable(streamHeaders),
              drmScheme: drmScheme ?? '', drmLicenseUrl: drmLicenseUrl ?? '',
            ));
          }
          name = null; id = null; logo = null; group = null;
          streamHeaders.clear(); drmScheme = null; drmLicenseUrl = null;
        }
      }
      // HLS/DASH podem rejeitar pedidos Range ou usar content-types genéricos.
      // Não testar os URLs antes da reprodução: o player negocia o formato real.
      final rank = {for (var i = 0; i < _tvChannelPriority.length; i++)
        _normaliseTvName(_tvChannelPriority[i]): i};
      channels.sort((a, b) {
        final ar = rank[_normaliseTvName(a.name)] ?? 999;
        final br = rank[_normaliseTvName(b.name)] ?? 999;
        return ar.compareTo(br);
      });
      final deduplicated = <String, _KMTvChannel>{};
      for (final channel in channels) {
        deduplicated.putIfAbsent(_normaliseTvName(channel.name), () => channel);
      }
      channels
        ..clear()
        ..addAll(deduplicated.values);
      if (!mounted) return;
      setState(() {
        _channels..clear()..addAll(channels);
        _programmes.clear();
        _loading = false;
      });
      if (channels.isEmpty) {
        setState(() => _message = 'A lista foi recebida, mas não contém canais reconhecíveis.');
        return;
      }

      // A lista e o guia carregam em segundo plano; a emissão só começa
      // quando o utilizador abre explicitamente o separador TV.

      final programmes = <_KMTvProgramme>[];
      try {
        final epgResponse = await epgFuture;
        if (epgResponse.statusCode >= 200 && epgResponse.statusCode < 300) {
          final xml = XmlDocument.parse(utf8.decode(epgResponse.bodyBytes, allowMalformed: true));
          String normaliseEpgName(String value) =>
              value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          for (final channelNode in xml.findAllElements('channel')) {
            final epgId = channelNode.getAttribute('id') ?? '';
            if (epgId.isEmpty) continue;
            for (final display in channelNode.findElements('display-name')) {
              final alias = normaliseEpgName(display.innerText);
              if (alias.isNotEmpty) _epgChannelAliases[alias] = epgId;
            }
          }
          for (final node in xml.findAllElements('programme')) {
            final channelId = node.getAttribute('channel') ?? '';
            final start = _parseXmlTvDate(node.getAttribute('start') ?? '');
            final stop = _parseXmlTvDate(node.getAttribute('stop') ?? '');
            final titleNodes = node.findElements('title');
            final title = titleNodes.isEmpty ? '' : _decode(titleNodes.first.innerText);
            if (channelId.isNotEmpty && start != null && stop != null && title.isNotEmpty) {
              programmes.add(_KMTvProgramme(title, channelId, start, stop));
            }
          }
        }
      } catch (_) {
        // Falha do guia não deve interromper a transmissão em direto.
      }
      if (!mounted) return;
      await Future.wait([
        _loadOfficialSicEpg(_channels, programmes),
        _loadOfficialRtpEpg(_channels, programmes),
        _loadOfficialTviEpg(_channels, programmes),
      ]);
      if (mounted) setState(() {
        _programmes..clear()..addAll(programmes);
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _message = 'Não foi possível obter a lista de canais. Confirma a ligação e tenta novamente.'; });
    }
  }

  Future<void> _loadOfficialTviEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final tviChannels = channels.where((channel) =>
      channel.name.toLowerCase().trim() == 'tvi' ||
      channel.name.toLowerCase().trim() == 'tvi hd').toList();
    if (tviChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    for (final channel in tviChannels) {
      try {
        final uri = Uri.https('tvi.iol.pt', '/emissao/dia/tvi', {'data': date});
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final html = utf8.decode(response.bodyBytes, allowMalformed: true);
        final rowPattern = RegExp(
          r'''<[^>]*class=["'][^"']*guiatv-linha[^"']*["'][^>]*>([\s\S]*?)(?=<[^>]*class=["'][^"']*guiatv-linha|$)''',
          caseSensitive: false,
        );
        final rows = rowPattern.allMatches(html).toList();
        final items = <({String title, DateTime start})>[];
        String plainText(String value) => _decode(value
          .replaceAll(RegExp(r'<[^>]*>'), ' ')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&#160;', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')).trim();
        for (final match in rows) {
          final row = match.group(1) ?? '';
          final timeMatch = RegExp(
            r'''class=["'][^"']*hora[^"']*["'][^>]*>([\s\S]*?)</''',
            caseSensitive: false,
          ).firstMatch(row);
          final titleMatch = RegExp(
            r'''class=["'][^"']*guiatv-programa[^"']*["'][^>]*>[\s\S]*?<h2[^>]*>([\s\S]*?)</h2>''',
            caseSensitive: false,
          ).firstMatch(row);
          final time = plainText(timeMatch?.group(1) ?? '');
          final title = plainText(titleMatch?.group(1) ?? '');
          final clock = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(time);
          if (clock == null || title.isEmpty) continue;
          final start = DateTime(today.year, today.month, today.day,
            int.parse(clock.group(1)!), int.parse(clock.group(2)!));
          items.add((title: title, start: start));
        }
        items.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < items.length; i++) {
          final start = items[i].start;
          final stop = i + 1 < items.length
            ? items[i + 1].start
            : start.add(const Duration(minutes: 30));
          if (stop.isAfter(start)) {
            programmes.add(_KMTvProgramme(items[i].title, channel.id,
              start.toUtc(), stop.toUtc()));
          }
        }
      } catch (_) {
        // A grelha XMLTV mantém-se como alternativa se o site oficial falhar.
      }
    }
  }

  Future<void> _loadOfficialRtpEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final rtpChannels = <_KMTvChannel, String>{};
    for (final channel in channels) {
      final name = channel.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (name.startsWith('rtp1')) rtpChannels[channel] = '1';
      else if (name.startsWith('rtp2')) rtpChannels[channel] = '8';
      else if (name.startsWith('rtp3') || name.startsWith('rtpnoticias')) rtpChannels[channel] = '7';
    }
    if (rtpChannels.isEmpty) return;
    final today = DateTime.now();
    final date = '${today.day}-${today.month}-${today.year}';
    await Future.wait(rtpChannels.entries.map((entry) async {
      final channel = entry.key;
      final code = entry.value;
      try {
        final uri = Uri.https('www.rtp.pt',
          '/EPG/json/rtp-channels-page/list-grid/tv/$code/$date/lis');
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! Map || data['result'] is! Map) return;
        final result = data['result'] as Map;
        final items = <Map>[];
        for (final value in result.values) {
          if (value is List) items.addAll(value.whereType<Map>());
        }
        final entries = <({String title, DateTime start})>[];
        for (final item in items) {
          final title = (item['name'] ?? '').toString().trim();
          final rawDate = (item['date'] ?? '').toString().trim();
          final start = DateTime.tryParse(rawDate);
          if (title.isNotEmpty && start != null) entries.add((title: title, start: start));
        }
        entries.sort((a, b) => a.start.compareTo(b.start));
        for (var i = 0; i < entries.length; i++) {
          final current = entries[i];
          final stop = i + 1 < entries.length
            ? entries[i + 1].start
            : current.start.add(const Duration(minutes: 30));
          if (!stop.isAfter(current.start)) continue;
          programmes.add(_KMTvProgramme(
            current.title,
            channel.id,
            current.start.toUtc(),
            stop.toUtc(),
          ));
        }
      } catch (_) {
        // Manter o XMLTV se a API oficial da RTP estiver temporariamente indisponível.
      }
    }));
  }

  Future<void> _loadOfficialSicEpg(
    List<_KMTvChannel> channels,
    List<_KMTvProgramme> programmes,
  ) async {
    final sicChannels = channels.where((channel) => channel.name.toLowerCase().startsWith('sic')).toList();
    if (sicChannels.isEmpty) return;
    final officialIds = <String, String>{};
    try {
      final response = await _client.get(Uri.https('opto.sic.pt', '/api/v1/content/channel')).timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is List) for (final item in data.whereType<Map>()) {
          final id = (item['id'] ?? '').toString().trim();
          final name = (item['name'] ?? '').toString().toLowerCase().trim();
          if (id.isNotEmpty && name.isNotEmpty) officialIds[name] = id;
        }
      }
    } catch (_) {}
    final start = DateTime.now().toUtc();
    final end = start.add(const Duration(days: 1));
    final startEpoch = start.millisecondsSinceEpoch ~/ 1000;
    final endEpoch = end.millisecondsSinceEpoch ~/ 1000;
    await Future.wait(sicChannels.map((channel) async {
      final name = channel.name.toLowerCase();
      final matches = officialIds.entries.where((entry) => name == entry.key || name.contains(entry.key) || entry.key.contains(name)).toList()
        ..sort((a, b) {
          final aExact = name == a.key ? 1 : 0;
          final bExact = name == b.key ? 1 : 0;
          if (aExact != bExact) return bExact.compareTo(aExact);
          return b.key.length.compareTo(a.key.length);
        });
      final sicId = matches.isEmpty ? '' : matches.first.value;
      if (sicId.isEmpty) return;
      try {
        final uri = Uri.https('opto.sic.pt', '/api/v1/content/epg', {
          'startDate': '$startEpoch',
          'endDate': '$endEpoch',
          'channels': sicId,
        });
        final response = await _client.get(uri).timeout(const Duration(seconds: 9));
        if (response.statusCode < 200 || response.statusCode >= 300) return;
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data is! List) return;
        for (final item in data.whereType<Map>()) {
          final title = (item['title'] ?? '').toString().trim();
          final startValue = int.tryParse((item['start_time'] ?? '').toString());
          final stopValue = int.tryParse((item['end_time'] ?? '').toString());
          if (title.isEmpty || startValue == null || stopValue == null || stopValue <= startValue) continue;
          programmes.add(_KMTvProgramme(
            title,
            channel.id,
            DateTime.fromMillisecondsSinceEpoch(startValue * 1000, isUtc: true),
            DateTime.fromMillisecondsSinceEpoch(stopValue * 1000, isUtc: true),
          ));
        }
      } catch (_) {
        // Se a fonte oficial estiver indisponível, manter a grelha XMLTV existente.
      }
    }));
  }

  DateTime? _parseXmlTvDate(String value) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(?:\s*([+-])(\d{2})(\d{2}))?').firstMatch(value);
    if (m == null) return null;
    try {
      final date = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
      if (m[7] == null) return date;
      final offset = Duration(hours: int.parse(m[8]!), minutes: int.parse(m[9]!));
      return m[7] == '+' ? date.subtract(offset) : date.add(offset);
    } catch (_) { return null; }
  }
  _KMTvProgramme? _programme(_KMTvChannel channel, {bool next = false}) {
    if (channel.id.isEmpty) return null;
    final now = DateTime.now().toUtc();
    String key(String value) => value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final channelKeys = {
      key(channel.id), key(channel.name),
      _epgChannelAliases[key(channel.id)] ?? '',
      _epgChannelAliases[key(channel.name)] ?? '',
    }..remove('');
    final list = _programmes.where((p) =>
      channelKeys.contains(key(p.channelId))).toList()
      ..sort((a,b) => a.start.compareTo(b.start));
    for (final p in list) { if (next ? p.start.isAfter(now) : (!now.isBefore(p.start) && now.isBefore(p.stop))) return p; }
    return null;
  }

  void _openFullscreenRoute(bool tv) {
    if (!widget.embedded || _playerRouteOpen || !mounted) return;
    _playerRouteOpen = true;
    Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (_, __, ___) => WillPopScope(
        onWillPop: _onBack,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: _playerView(tv),
        ),
      ),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
    )).then((_) {
      _playerRouteOpen = false;
      if (mounted && _fullScreen) setState(() { _fullScreen = false; _starting = false; _controls = true; });
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    });
  }

  Future<void> _playChannel(int index, {bool fullscreen = true, bool fallback = false}) async {
    if (index < 0 || index >= _channels.length) return;
    final channel = _channels[index];
    // Stop the previous embedded site player before changing channel so its
    // audio cannot continue behind the next stream.
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    final isTvDevice = MediaQuery.of(context).size.width > 700;
    final useFullscreen = fullscreen && isTvDevice;
    setState(() {
      _miniPlayerCollapsed = false;
      _webChannelMode = false;
      _webChannelController = null;
      _selected = index; _fullScreen = useFullscreen; _starting = true;
      _controls = true; _message = null; _tvNativeReady = false;
      _tvNativePlaying = false; _tvNativeBuffering = true;
    });
    widget.onStateChanged?.call();
    if (useFullscreen) {
      _openFullscreenRoute(true);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    try {
      final officialUrl = _officialServiceUrl(channel);
      if (officialUrl != null) {
        await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
        final controller = await _createTvWebController(officialUrl)
            .timeout(const Duration(seconds: 20));
        if (!mounted || _selected != index) return;
        _webChannelController = controller;
        _webChannelMode = true;
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await _webVideoCommand('open', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 900));
        final playResult = await _webVideoCommand('play', target: controller);
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final webState = playResult['found'] == true
            ? await _webVideoCommand('state', target: controller)
            : playResult;
        if (!mounted || _selected != index) return;
        setState(() {
          _tvNativeReady = true;
          _tvNativePlaying = webState['playing'] == true;
          _tvNativeBuffering = false;
          _starting = false;
          _controls = true;
          _message = webState['found'] != true
              ? 'Página do serviço aberta. O leitor não ficou acessível aos controlos KM; se necessário, inicia a emissão no próprio site.'
              : webState['playing'] == true
                  ? null
                  : 'Leitor encontrado, mas o serviço não autorizou o arranque automático. Inicia a emissão no botão do próprio leitor.';
        });
        widget.onStateChanged?.call();
        _revealControls(focusPlay: true);
        return;
      }
      final lower = channel.url.toLowerCase();
      final mime = lower.contains('.mpd') ? 'application/dash+xml'
          : lower.contains('.m3u8') ? 'application/x-mpegURL'
          : lower.contains('.ts') ? 'video/mp2t'
          : lower.contains('.mp4') ? 'video/mp4'
          : lower.contains('.webm') ? 'video/webm'
          : 'application/x-mpegURL';
      final headers = <String, String>{
        'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36',
        'Accept': '*/*',
        ...channel.headers,
      };
      await _tvNativeChannel.invokeMethod('playNative', {
        'videoUrl': channel.url,
        'videoMimeType': mime,
        'headers': headers,
        if (channel.drmScheme.isNotEmpty && channel.drmLicenseUrl.isNotEmpty) ...{
          'drmScheme': channel.drmScheme,
          'drmLicenseUrl': channel.drmLicenseUrl,
          'drmHeaders': headers,
        },
        'playWhenReady': true,
        'startMediaService': false,
      }).timeout(const Duration(seconds: 12));
      _startTvNativePolling();
      var ready = false;
      for (var attempt = 0; attempt < 70 && mounted && _selected == index; attempt++) {
        await Future.delayed(const Duration(milliseconds: 400));
        final state = await _tvNativeChannel.invokeMapMethod<String, dynamic>('nativeState');
        if (state?['ready'] == true) { ready = true; break; }
        final error = (state?['error'] ?? '').toString();
        if (error.isNotEmpty) throw StateError(error);
      }
      if (!ready) throw TimeoutException('A transmissão não ficou pronta a tempo.');
      if (!mounted || _selected != index) return;
      await _setTvVolume();
      setState(() {
        _tvNativeReady = true; _tvNativePlaying = true;
        _tvNativeBuffering = false; _starting = false; _controls = false;
      });
      widget.onStateChanged?.call();
      _scheduleHide();
    } catch (error) {
      if (!mounted || _selected != index) return;
      await _tvNativeChannel.invokeMethod('stopNative').catchError((_) {});
      setState(() {
        _tvNativeReady = false; _tvNativePlaying = false;
        _tvNativeBuffering = false; _starting = false;
      });
      if (fallback && index + 1 < _channels.length) {
        await _playChannel(index + 1, fullscreen: fullscreen, fallback: true);
      } else {
        setState(() => _message = 'Não foi possível reproduzir ${channel.name}. ${error.toString()}');
      }
      widget.onStateChanged?.call();
    }
  }


  String? _officialServiceUrl(_KMTvChannel channel) {
    final name = _normaliseTvName(channel.name);
    if (name == 'rtp1') return 'https://www.rtp.pt/play/direto/rtp1';
    if (name == 'rtp2') return 'https://www.rtp.pt/play/direto/rtp2';
    if (name == 'rtpnoticias' || name == 'rtp3') return 'https://www.rtp.pt/play/direto/rtp3';
    if (name.startsWith('rtp')) return 'https://www.rtp.pt/play/';
    if (name == 'sic' || name == 'sicnoticias') return 'https://sic.pt/direto/';
    if (name == 'tvi' || name == 'vmais' || name == 'tvificcao' ||
        name == 'tvireality' || name == 'tviinternacional') return 'https://tviplayer.iol.pt/direto';
    if (name == 'now') return 'https://www.nowcanal.pt/';
    if (name == 'cnnportugal') return 'https://cnnportugal.iol.pt/';
    if (name == 'cmtv') return 'https://oca-multimedia-tvemdireto.blogspot.com/p/cmtv.html';
    if (name.startsWith('sporttv')) return 'https://www.sporttv.pt/';
    if (name.startsWith('dazn')) return 'https://www.dazn.com/pt-PT/home';
    if (name.startsWith('eurosport')) return 'https://www.eurosport.pt/';
    if (name == 'canal11') return 'https://www.canal11.pt/';
    if (name == 'abolatv') return 'https://www.abola.pt/tv';
    if (name == 'portocanal') return 'https://portocanal.sapo.pt/';
    if (name == 'artv') return 'https://www.parlamento.pt/TV/';
    return null;
  }

  Future<WebViewController> _createTvWebController(String url) async {
    final controller = WebViewController();
    final pageLoaded = Completer<void>();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0xFF000000));
    await controller.setNavigationDelegate(NavigationDelegate(
      onPageFinished: (_) {
        if (!pageLoaded.isCompleted) pageLoaded.complete();
      },
      onWebResourceError: (error) {
        if (error.isForMainFrame == true && !pageLoaded.isCompleted) {
          pageLoaded.complete();
        }
        if (!mounted || error.isForMainFrame != true) return;
        setState(() => _message =
          'O serviço web não conseguiu carregar (${error.description}). Confirma a ligação ou tenta novamente.');
      },
    ));
    if (controller.platform is AndroidWebViewController) {
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }
    await controller.loadRequest(Uri.parse(url));
    try {
      await pageLoaded.future.timeout(const Duration(seconds: 15));
    } catch (_) {
      // Alguns serviços mantêm pedidos de página abertos; o WebView continua
      // visível e a verificação do leitor é feita depois da navegação.
    }
    return controller;
  }

  Future<void> _openOfficialService() async {
    if (_selected < 0 || _selected >= _channels.length) return;
    final url = _officialServiceUrl(_channels[_selected]);
    if (url == null) return;
    try {
      final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        setState(() => _message = 'Não foi possível abrir a transmissão. Verifica a ligação à internet e tenta novamente.');
      }
    } catch (_) {
      if (mounted) setState(() => _message = 'Não foi possível abrir o serviço oficial. Verifica a ligação à internet e tenta novamente.');
    }
  }

  Future<void> _returnToChannels() async {
    _hideTimer?.cancel();
    if (mounted) setState(() { _fullScreen = false; _starting = false; _controls = true; _message = null; });
    if (_playerRouteOpen && Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  }
  Future<void> _closeMiniPlayer() async {
    _hideTimer?.cancel(); _tvNativePollTimer?.cancel();
    if (_webChannelMode && _webChannelController != null) {
      await _webVideoCommand('pause');
      try { await _webChannelController!.loadRequest(Uri.parse('about:blank')); } catch (_) {}
    }
    _webChannelController = null;
    _webChannelMode = false;
    if (mounted) setState(() {
      _miniPlayerCollapsed = false;
      _selected = -1; _starting = false; _message = null;
      _tvNativeReady = false; _tvNativePlaying = false; _tvNativeBuffering = false;
    });
    widget.onStateChanged?.call();
    await _tvNativeChannel.invokeMethod('stopNative');
  }
  Future<bool> _onBack() async { if (_fullScreen) { await _returnToChannels(); return false; } return true; }
  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _fullScreen && (_tvNativePlaying || _webChannelMode)) {
        setState(() => _controls = false);
      }
    });
  }
  void _revealControls({bool focusPlay = false}) {
    if (!_controls) setState(() => _controls = true);
    _scheduleHide();
    if (focusPlay) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _fullScreen && _controls) _tvPlayFocus.requestFocus();
    });
  }
  Future<void> _changeChannel(int delta) async { if (_channels.isNotEmpty) await _playChannel((_selected + delta + _channels.length) % _channels.length); }

  @override
  Widget build(BuildContext context) {
    final tv = MediaQuery.of(context).size.width > 700;
    return WillPopScope(
      onWillPop: _fullScreen ? _onBack : (widget.embedded ? () async => true : _onBack),
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: (_fullScreen && !widget.embedded) ? _playerView(tv) : _channelMenu(tv),
        ),
      ),
    );
  }

  Widget _channelMenu(bool tv) {
    final searchMatching = _channels.where((c) =>
      '${c.name} ${c.group}'.toLowerCase().contains(_filter.toLowerCase())).toList();
    final allMatching = searchMatching.where((c) =>
      _tvCategory == 1 ? _isSportsChannel(c.name) : !_isSportsChannel(c.name)).toList();
    final shown = allMatching;
    final now = DateTime.now();
    Widget tab(String label, IconData icon, bool active, VoidCallback onTap) =>
      _TvPill(label: label, icon: icon, active: active, onTap: onTap);

    final hasPlayer = this.hasPlayer;
    final playlist = _channelPlaylist(shown, tv);
    final guide = _tvSection == 1 ? _guideView(allMatching, tv, now) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 0, tv ? 30 : 4, 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              tab('Em direto', Icons.live_tv_rounded, _tvSection == 0,
                () => setState(() { _tvSection = 0; _showGuide = false; })),
              const SizedBox(width: 7),
              tab('Programação', Icons.calendar_month_rounded, _tvSection == 1,
                () => setState(() { _tvSection = 1; _showGuide = true; })),
              if (_tvSection == 0) ...[
                const SizedBox(width: 14),
                tab('Generalistas', Icons.tv_rounded, _tvCategory == 0,
                  () => setState(() => _tvCategory = 0)),
                const SizedBox(width: 7),
                tab('Desporto', Icons.sports_soccer_rounded, _tvCategory == 1,
                  () => setState(() => _tvCategory = 1)),
              ],

              if (!_loading && _programmes.isNotEmpty) ...[
                const SizedBox(width: 12),
                const Row(children: [
                  Icon(Icons.circle, color: Color(0xFFE50935), size: 7),
                  SizedBox(width: 5),
                  Text('EPG disponível', style: TextStyle(color: Colors.white54, fontSize: 10)),
                ]),
              ],
            ]),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: tv ? 30 : 4),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _filter = v),
            style: const TextStyle(color: Colors.white, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Pesquisar canais',
              hintStyle: const TextStyle(color: Colors.white38),
              prefixIcon: const Icon(Icons.search_rounded, color: Colors.white54),
              filled: true, fillColor: Colors.white.withOpacity(0.055),
              contentPadding: const EdgeInsets.symmetric(vertical: 11),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: Colors.white.withOpacity(0.07))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15),
                borderSide: const BorderSide(color: kBluePrimary, width: 1.4)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: _loading
            ? const Center(child: CircularProgressIndicator(color: kBluePrimary))
            : _channels.isEmpty
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.live_tv_rounded, color: Colors.white38, size: 44),
                    const SizedBox(height: 12),
                    Text(_message ?? 'Não foram encontrados canais nesta lista.',
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: _loadChannels,
                      icon: const Icon(Icons.refresh_rounded), label: const Text('Tentar novamente')),
                  ]),
                ))
              : guide != null
                  ? guide
                  : tv
                    ? Padding(
                      padding: const EdgeInsets.fromLTRB(30, 2, 30, 22),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 7,
                            child: hasPlayer
                              ? Padding(
                                  padding: const EdgeInsets.only(right: 20),
                                  child: _miniChannelPlayer(true),
                                )
                              : const Center(child: CircularProgressIndicator(color: kBluePrimary)),
                          ),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Padding(
                                  padding: EdgeInsets.only(bottom: 10),
                                  child: Text('CANAIS', style: TextStyle(
                                    color: Colors.white70, fontSize: 12,
                                    fontWeight: FontWeight.w900, letterSpacing: 1.2)),
                                ),
                                Expanded(child: playlist),
                              ],
                            ),
                          ),
                        ],
                      ),
                    )
                    : Column(
                      children: [
                        if (hasPlayer)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                            child: _miniChannelPlayer(false),
                          ),
                        Expanded(child: playlist),
                      ],
                    ),
        ),
      ],
    );
  }

  Widget _channelPlaylist(List<_KMTvChannel> shown, bool tv) {
    if (shown.isEmpty) {
      return const Center(child: Text('Nenhum canal encontrado.',
        style: TextStyle(color: Colors.white54)));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 2 : 4, 2, tv ? 2 : 4, 20),
      itemCount: shown.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final index = _channels.indexOf(channel);
        final current = _programme(channel);
        final selected = index == _selected;
        return Focus(
          autofocus: i == 0,
          child: Builder(builder: (context) {
            final focused = Focus.of(context).hasFocus;
            return InkWell(
              onTap: () => _playChannel(index, fullscreen: false),
              borderRadius: BorderRadius.circular(14),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: EdgeInsets.all(tv ? 11 : 9),
                decoration: BoxDecoration(
                  color: selected
                    ? kBluePrimary.withOpacity(0.17)
                    : Colors.white.withOpacity(focused ? 0.09 : 0.045),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: focused ? kBlueSoft
                      : selected ? kBluePrimary.withOpacity(0.75)
                      : Colors.white.withOpacity(0.09),
                    width: focused || selected ? 1.7 : 1,
                  ),
                ),
                child: Row(children: [
                  Container(
                    width: tv ? 54 : 48, height: tv ? 54 : 48,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.30),
                      borderRadius: BorderRadius.circular(10)),
                    child: channel.logo.isNotEmpty
                      ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                          errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white60))
                      : const Icon(Icons.live_tv_rounded, color: Colors.white60),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(children: [
                        Expanded(child: Text(channel.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w900, fontSize: tv ? 14 : 13))),
                        if (selected) const Icon(Icons.equalizer_rounded,
                          color: kBlueSoft, size: 17),
                      ]),
                      const SizedBox(height: 4),
                      Text(current?.title ?? 'Emissão em direto',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white60, fontSize: 10)),
                      if (selected)
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text('A REPRODUZIR',
                            style: TextStyle(color: kBlueSoft, fontSize: 8,
                              fontWeight: FontWeight.w900, letterSpacing: 0.8)),
                        ),
                    ],
                  )),
                  const SizedBox(width: 5),
                  Icon(selected ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                    color: selected ? kBlueSoft : Colors.white38, size: 20),
                ]),
              ),
            );
          }),
        );
      },
    );
  }

  Future<void> _openChannelFullscreen() async {
    if (!mounted || _fullScreen || _selected < 0 || _selected >= _channels.length) return;
    setState(() { _fullScreen = true; _controls = false; });
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _openFullscreenRoute(true);
  }

  Widget _miniChannelPlayer(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady;
    if (_miniPlayerCollapsed) {
      return Container(
        height: tv ? 76 : 58,
        padding: EdgeInsets.symmetric(horizontal: tv ? 14 : 9, vertical: 5),
        decoration: BoxDecoration(color: const Color(0xFF090D14), borderRadius: BorderRadius.circular(13), border: Border.all(color: Colors.white.withOpacity(0.10))),
        child: Row(children: [
          SizedBox(
            width: tv ? 68 : 48,
            height: tv ? 48 : 38,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: _webChannelMode && _webChannelController != null
                  ? WebViewWidget(controller: _webChannelController!)
                  : const ColoredBox(color: Colors.black,
                      child: Icon(Icons.live_tv_rounded, color: kBlueSoft, size: 24)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
            const SizedBox(height: 2),
            Text(_tvNativeBuffering ? 'A ligar…' : (_tvNativePlaying ? 'EM DIRETO' : 'EM PAUSA'), style: const TextStyle(color: kBlueSoft, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
          ])),
          IconButton(tooltip: _tvNativePlaying ? 'Pausar' : 'Reproduzir', onPressed: !ready ? null : _toggleTvPlayback, icon: Icon(_tvNativePlaying ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white, size: 25)),
          IconButton(tooltip: 'Fechar leitor e parar transmissão', onPressed: _closeMiniPlayer, icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 19)),
        ]),
      );
    }
    final current = _programme(channel);
    return Focus(
      autofocus: tv,
      onKeyEvent: (_, event) {
        if (tv && _webChannelMode) return KeyEventResult.ignored;
        if (tv && event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
             event.logicalKey == LogicalKeyboardKey.enter ||
             event.logicalKey == LogicalKeyboardKey.numpadEnter ||
             event.logicalKey == LogicalKeyboardKey.gameButtonA ||
             event.logicalKey == LogicalKeyboardKey.space)) {
          unawaited(_openChannelFullscreen());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () async {
              await _openChannelFullscreen();
            },
            borderRadius: BorderRadius.circular(16),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF080808),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: kBluePrimary.withOpacity(0.42), width: 1.2),
                ),
                child: Stack(fit: StackFit.expand, children: [
                  if (_webChannelMode && _webChannelController != null && !_fullScreen)
                    WebViewWidget(controller: _webChannelController!)
                  else if (ready && !_fullScreen)
                    const AndroidView(viewType: 'km.exoplayer/player')
                  else
                    const Center(child: Icon(Icons.live_tv_rounded, color: Colors.white54, size: 42)),
                  if (!tv) Positioned(
                    right: 7, top: 7,
                    child: IconButton(
                      tooltip: 'Recolher para mini player',
                      onPressed: () { if (mounted) setState(() => _miniPlayerCollapsed = true); widget.onStateChanged?.call(); },
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(backgroundColor: Colors.black54),
                      icon: const Icon(Icons.close_rounded, color: Colors.white, size: 17),
                    ),
                  ),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 9),
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: tv ? 16 : 14)),
              const SizedBox(height: 3),
              Text(current?.title ?? 'Emissão em direto', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 10)),
            ])),
          ]),
        ],
      ),
    );
  }

  Widget _guideView(List<_KMTvChannel> shown, bool tv, DateTime now) {
    if (_programmes.isEmpty) {
      return Center(child: Text(
        'A programação EPG não está disponível neste momento.\nPodes continuar a ver os canais.',
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.white60, height: 1.5),
      ));
    }
    return ListView.separated(
      padding: EdgeInsets.fromLTRB(tv ? 30 : 4, 4, tv ? 30 : 4, 24),
      itemCount: shown.length,
      separatorBuilder: (_, __) => Divider(color: Colors.white.withOpacity(0.07), height: 1),
      itemBuilder: (context, i) {
        final channel = shown[i];
        final current = _programme(channel);
        final next = _programme(channel, next: true);
        final progress = current == null ? 0.0 :
          ((now.toUtc().difference(current.start).inSeconds /
            current.stop.difference(current.start).inSeconds).clamp(0.0, 1.0));
        return InkWell(
          onTap: () => _playChannel(_channels.indexOf(channel), fullscreen: false),
          borderRadius: BorderRadius.circular(15),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
            child: Row(children: [
              SizedBox(width: tv ? 112 : 76, height: 48,
                child: channel.logo.isNotEmpty
                  ? CachedNetworkImage(imageUrl: channel.logo, fit: BoxFit.contain,
                      errorWidget: (_, __, ___) => const Icon(Icons.live_tv_rounded, color: Colors.white54))
                  : const Icon(Icons.live_tv_rounded, color: Colors.white54)),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(channel.name, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                const SizedBox(height: 5),
                if (current != null) ...[
                  Row(children: [
                    const Text('AGORA', style: TextStyle(color: kBluePrimary, fontSize: 9, fontWeight: FontWeight.w900)),
                    const SizedBox(width: 7),
                    Expanded(child: Text(current.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12))),
                    Text('${TimeOfDay.fromDateTime(current.start.toLocal()).format(context)}',
                      style: const TextStyle(color: Colors.white38, fontSize: 10)),
                  ]),
                  const SizedBox(height: 6),
                  ClipRRect(borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(value: progress, minHeight: 3,
                      backgroundColor: Colors.white12, valueColor: const AlwaysStoppedAnimation(kBluePrimary))),
                ] else
                  const Text('Sem informação do programa atual', style: TextStyle(color: Colors.white38, fontSize: 10)),
                if (next != null) Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text('A seguir · ${TimeOfDay.fromDateTime(next.start.toLocal()).format(context)}  ${next.title}',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 10)),
                ),
              ])),
              const SizedBox(width: 8),
              const Icon(Icons.play_circle_outline_rounded, color: Colors.white70, size: 25),
            ]),
          ),
        );
      },
    );
  }

  Widget _playerView(bool tv) {
    final channel = _channels[_selected];
    final ready = _tvNativeReady; final playing = _tvNativePlaying;
    final current = _programme(channel); final upcoming = _programme(channel, next: true);
    return Focus(autofocus: true, onKeyEvent: (_, event) {
      if (event is KeyDownEvent) {
        final key = event.logicalKey;
        if (_webChannelMode) {
          if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            _returnToChannels();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
            if (!_controls) {
              _revealControls(focusPlay: true);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          }
          if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
              key == LogicalKeyboardKey.space) {
            if (!_controls) {
              _revealControls(focusPlay: true);
            } else {
              unawaited(_toggleTvPlayback());
            }
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft) {
          if (_controls) return KeyEventResult.ignored;
          _changeChannel(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
          if (!_controls) {
            _revealControls(focusPlay: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        }
        if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter || key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space) {
          if (!_controls) {
            _revealControls(focusPlay: true);
          } else {
            unawaited(_toggleTvPlayback());
          }
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.browserBack) { _returnToChannels(); return KeyEventResult.handled; }
      }
      return KeyEventResult.ignored;
    }, child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _revealControls, child: Stack(fit: StackFit.expand, children: [
      if (_webChannelMode && _webChannelController != null)
        Positioned.fill(child: WebViewWidget(controller: _webChannelController!))
      else if (ready)
        const Positioned.fill(child: AndroidView(viewType: 'km.exoplayer/player'))
      else const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_starting) const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_controls) Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.black.withOpacity(0.62), Colors.transparent, Colors.black.withOpacity(0.70)],
            stops: const [0, 0.48, 1]),
        ),
        child: Column(children: [
        Padding(padding: EdgeInsets.all(tv ? 26 : 10), child: Row(children: [
          IconButton(onPressed: _returnToChannels, icon: const Icon(Icons.arrow_back, color: Colors.white, size: 28)), const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(channel.name, style: TextStyle(color: Colors.white, fontSize: tv ? 22 : 17, fontWeight: FontWeight.w900)),
            if (current != null) Text('EM DIRETO · ${current.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          IconButton(onPressed: () => _changeChannel(-1), icon: const Icon(Icons.skip_previous, color: Colors.white)),
          IconButton(onPressed: () => _changeChannel(1), icon: const Icon(Icons.skip_next_rounded, color: Colors.white)),
          IconButton(
            tooltip: _muted ? 'Ativar som' : 'Silenciar',
            onPressed: () async {
              _muted = !_muted;
              await _setTvVolume();
              if (mounted) setState(() {});
              _revealControls();
            },
            icon: Icon(_muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: Colors.white),
          ),
          PopupMenuButton<String>(
            tooltip: 'Opções do leitor',
            icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
            color: const Color(0xFF21151A),
            onSelected: (value) {
              if (value == 'channels') _returnToChannels();
              if (value == 'reload') _playChannel(_selected);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'channels', child: Text('Lista de canais', style: TextStyle(color: Colors.white))),
              PopupMenuItem(value: 'reload', child: Text('Recarregar transmissão', style: TextStyle(color: Colors.white))),
            ],
          ),
        ])),
        const Spacer(),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(-1), icon: const Icon(Icons.chevron_left, color: Colors.white)),
          IconButton(
            focusNode: _tvPlayFocus,
            autofocus: true,
            iconSize: tv ? 58 : 48,
            onPressed: () { if (ready) unawaited(_toggleTvPlayback()); _revealControls(); },
            icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: Colors.white)), 
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(1), icon: const Icon(Icons.chevron_right, color: Colors.white)),
        ]),
        Padding(padding: EdgeInsets.fromLTRB(20, 10, 20, tv ? 26 : 16), child: Row(children: [
          Expanded(child: Text(upcoming == null ? 'KM TV' : 'A seguir: ${upcoming.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70))),
          Text('${_selected + 1} / ${_channels.length}', style: const TextStyle(color: Colors.white54)),
        ])),
      ])),
      if (_message != null) Positioned(
        bottom: 20, left: 18, right: 18,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xE8171115),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: kBluePrimary.withOpacity(0.35)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_message!, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 12)),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _loadChannels,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Tentar novamente'),
              style: TextButton.styleFrom(foregroundColor: kBluePrimary),
            ),
          ]),
        ),
      ),
    ])));
  }
}
