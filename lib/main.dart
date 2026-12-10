import 'stremio_addons.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;
import 'package:video_player/video_player.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'tmdb_catalog.dart';

const Color kBluePrimary = Color(0xFFE50935);
const Color kBlueSoft = Color(0xFFFF526B);
const Color kBlueDeep = Color(0xFF760018);
const Color kAmoledBlack = Color(0xFF000000);
const Color kCardDark = Color(0xFF101010);
const Color kGlassPill = Color(0xCC171014);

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
  final String category;
  String? youtubeVideoId;

  KMTrack({
    required this.title,
    required this.artist,
    required this.coverUrl,
    this.category = 'Chart',
    this.youtubeVideoId,
  });

  String get favKey =>
      '${title.toLowerCase().trim()}__${artist.toLowerCase().trim()}';

  Map<String, dynamic> toJson() => {
        'title': title,
        'artist': artist,
        'coverUrl': coverUrl,
        'category': category,
        'youtubeVideoId': youtubeVideoId,
      };

  factory KMTrack.fromJson(Map j) => KMTrack(
        title: (j['title'] ?? '').toString(),
        artist: (j['artist'] ?? '').toString(),
        coverUrl: (j['coverUrl'] ?? '').toString(),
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
  static bool _loaded = false;

  Future<File?> _file() async {
    try {
      // Application Support is private app storage. Android keeps this folder
      // when an APK update is installed over the existing package.
      final root = await getApplicationSupportDirectory();
      final d = Directory('${root.path}/km_cache');
      if (!await d.exists()) await d.create(recursive: true);
      return File('${d.path}/store.json');
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> read() async {
    await _ioQueue;
    if (_loaded) return Map<String, dynamic>.from(_mem);
    try {
      final f = await _file();
      if (f != null && await f.exists()) {
        final txt = await f.readAsString();
        if (txt.trim().isNotEmpty) {
          final dec = json.decode(txt);
          if (dec is Map) _mem = Map<String, dynamic>.from(dec);
        }
      }
    } catch (_) {
      // Keep any in-memory values; a malformed cache must not crash startup.
    }
    _loaded = true;
    return Map<String, dynamic>.from(_mem);
  }

  Future<void> write(Map<String, dynamic> patch) async {
    // Load the existing store before applying a patch. This prevents an early
    // write from replacing other saved collections during app startup.
    if (!_loaded) await read();
    _mem.addAll(patch);
    final snapshot = Map<String, dynamic>.from(_mem);
    _ioQueue = _ioQueue.then((_) async {
      try {
        final f = await _file();
        if (f != null) {
          // Write to a temporary file and rename only after the full JSON is
          // flushed, so an interrupted update cannot leave a half-written DB.
          final temporary = File('${f.path}.tmp');
          await temporary.writeAsString(json.encode(snapshot), flush: true);
          await temporary.rename(f.path);
        }
      } catch (_) {
        // Storage failures must not interrupt playback or navigation.
      }
    });
    await _ioQueue;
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
      color: const Color(0xFF090909),
      borderRadius: BorderRadius.circular(size * 0.27),
      border: Border.all(color: kBluePrimary.withOpacity(0.78), width: 1.35),
      boxShadow: [
        BoxShadow(color: kBluePrimary.withOpacity(0.20), blurRadius: 15, spreadRadius: 0.5),
        const BoxShadow(color: Colors.black54, blurRadius: 8, offset: Offset(0, 3)),
      ],
    ),
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned(
          bottom: size * 0.15,
          child: Container(
            width: size * 0.42,
            height: 2,
            decoration: BoxDecoration(
              color: kBluePrimary,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
        ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            colors: [Colors.white, Color(0xFFBFC4CC)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ).createShader(bounds),
          child: Text('KM', style: TextStyle(
            color: Colors.white, fontSize: size * 0.39,
            fontWeight: FontWeight.w900, letterSpacing: -1.2,
          )),
        ),
      ],
    ),
  );
}

class _AmoledBlueBg extends StatelessWidget {
  final List<Color> colors;
  final Widget child;

  const _AmoledBlueBg({required this.colors, required this.child});

  @override
  Widget build(BuildContext context) {
    final c1 = colors.isNotEmpty ? colors[0] : kBluePrimary;
    final c2 = colors.length > 1 ? colors[1] : kBlueDeep;
    final c3 = colors.length > 2 ? colors[2] : const Color(0xFF041326);
    // Keep the full-screen TV backdrop static. Rebuilding the entire home
    // subtree on every animation frame caused avoidable GPU/CPU load.
    return DecoratedBox(
      decoration: BoxDecoration(
        color: kAmoledBlack,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            c1.withOpacity(0.28),
            c2.withOpacity(0.20),
            c3.withOpacity(0.78),
            kAmoledBlack,
          ],
          stops: const [0.0, 0.30, 0.68, 1.0],
        ),
      ),
      child: child,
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

void _ensureFocusedItemVisible(BuildContext context) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    final target = context.findRenderObject();
    final scrollable = Scrollable.maybeOf(context);
    if (target is! RenderBox || !target.attached || scrollable == null) return;
    final viewportObject = scrollable.context.findRenderObject();
    if (viewportObject is! RenderBox || !viewportObject.attached) return;
    final targetRect = target.localToGlobal(Offset.zero) & target.size;
    final viewportRect = viewportObject.localToGlobal(Offset.zero) & viewportObject.size;
    // Do not animate the list on every focus hop. Scroll only when the
    // focused card is actually outside the visible viewport.
    if (targetRect.left < viewportRect.left - 2 ||
        targetRect.right > viewportRect.right + 2 ||
        targetRect.top < viewportRect.top - 2 ||
        targetRect.bottom > viewportRect.bottom + 2) {
      unawaited(Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        alignment: 0.35,
      ));
    }
  });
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
        if (f && mounted) _ensureFocusedItemVisible(context);
      },
      canRequestFocus: true,
      skipTraversal: false,
      onKeyEvent: (node, ev) {
        // Nested controls (for example play/pause inside a mini-player card)
        // must receive OK themselves; the card activates only when it owns focus.
        if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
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
        child: AnimatedScale(
          scale: _focus ? 1.035 : 1.0,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(
                color: _focus
                    ? kBlueSoft.withOpacity(0.95)
                    : (widget.active
                        ? kBluePrimary
                        : kBlueSoft.withOpacity(0.2)),
                width: _focus ? 2.0 : (widget.active ? 1.8 : 1.0),
              ),
              boxShadow: _focus
                  ? [BoxShadow(
                      color: kBluePrimary.withOpacity(0.22),
                      blurRadius: 16,
                      spreadRadius: 1,
                    )]
                  : const [],
            ),
            child: widget.child,
          ),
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
  // Android TV remains landscape through the device's native orientation.
  // Phones and tablets may use portrait outside media playback; movie/series
  // players request landscape only for their own playback route.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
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
        // Give standard Flutter controls (IconButton, InkWell, menus and
        // text fields) a clear focus treatment when operated with a TV remote.
        focusColor: kBluePrimary.withOpacity(0.30),
        hoverColor: kBluePrimary.withOpacity(0.12),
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
  // LRCLIB fornece letras sincronizadas sem chave de API.

  // Catálogo musical, pesquisa e coleções fornecidos pelo YouTube Music.

  // Aba Música: playlists do YouTube Music por pesquisa
  static const _homeSections = [
    {'id': 'new', 'name': 'Novos Lançamentos', 'q': 'new releases US United States'},
    {'id': 'pop', 'name': 'Êxitos Pop', 'q': 'US pop hits United States'},
    {'id': '80s', 'name': 'Anos 80', 'q': '80s hits US United States'},
    {'id': '90s', 'name': 'Anos 90', 'q': '90s hits US United States'},
  ];

  final yt.YoutubeExplode _yt = yt.YoutubeExplode();
  final _cache = _Cache();
  // A pesquisa única agrega música, televisão, rádios, filmes e séries.
  final KmTmdbService _globalMediaApi = KmTmdbService();
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _searchAlbumResultFocus = FocusNode(debugLabel: 'Primeiro álbum da pesquisa');
  final _searchArtistResultFocus = FocusNode(debugLabel: 'Primeiro artista da pesquisa');
  final _searchTrackResultFocus = FocusNode(debugLabel: 'Primeira música da pesquisa');
  final _favAlbumFocus = FocusNode(debugLabel: 'Primeiro álbum favorito');
  final _videoFocusNode = FocusNode(debugLabel: 'Vídeo do player');
  final _playerControlsFocusNode = FocusNode(debugLabel: 'Controlos do vídeo');
  final _fullscreenPlayerControlsFocusNode =
      FocusNode(debugLabel: 'Controlos do vídeo em ecrã completo');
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
  final Map<String, List<String>> _audioIdCache = {};
  final Map<String, String> _streamCache = {};
  final Map<String, DateTime> _streamCacheAt = {};
  final Map<String, Future<String?>> _streamResolveJobs = {};
  final List<KMTrack> _heardTracks = [];
  final List<String> _searchHistory = [];
  final List<_LyricLine> _syncedLyrics = [];
  Timer? _lyricsTicker;
  bool _lyricsEnabled = false;
  bool _nextLyricsEnabled = false;
  bool _lyricsLoading = false;
  String? _lyricsError;
  int _activeLyricIndex = -1;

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
  List<KMCollectionItem> _homeAlbums = [];
  List<KMTrack> _newReleaseVideos = [];
  List<KMTrack> _searchTracks = [];
  List<KMCollectionItem> _searchArtists = [];
  List<KMCollectionItem> _searchAlbums = [];
  List<KMCollectionItem> _searchPlaylists = [];
  List<KmMediaItem> _searchMovies = [];
  List<KmMediaItem> _searchSeries = [];
  bool _mediaSearchLoading = false;
  String _paletteCoverUrl = '';
  List<Color>? _coverPalette;

  final List<KMTrack> _favTracks = [];
  final List<KMCollectionItem> _favAlbums = [];
  final List<KMCollectionItem> _favPlaylists = [];
  final List<KMCollectionItem> _favArtists = [];
  final List<KmMediaItem> _favMovies = [];
  final List<KmMediaItem> _favSeries = [];

  List<KMTrack> _queue = [];
  KMCollectionItem? _activeCollection;
  int _qIdx = -1;
  String _qTitle = '';
  int _playSeq = 0;
  final ScrollController _relatedTracksScroll = ScrollController();
  bool _queueShuffled = false;
  List<KMTrack>? _originalQueue;

  bool _loading = true;
  bool _mediaCacheWarmupStarted = false;
  bool _refreshing = false;
  bool _homeLoading = false;
  bool _searching = false;
  bool _loadingPlayer = false;
  bool _advancingOnEnd = false;
  bool _nextPrefetchNearEndTriggered = false;
  bool _relatedQueuePreparing = false;
  bool _relatedQueuePrepared = false;
  bool _dragging = false;
  bool _minimized = false;
  // Touch-first until the native Android probe confirms Leanback/TV mode.
  // Wide tablets still receive the large-screen layout without remote-only behavior.
  bool _isTvDevice = false;
  String _lastMiniPlayer = 'music';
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
  final List<int> _tabHistory = [];
  // Build heavyweight TV/catalogue pages only when first opened. Once built,
  // keep them in the IndexedStack so focus and scroll position are preserved.
  final Set<int> _initializedPages = <int>{0};

  Timer? _nativeStateTimer;
  Timer? _playbackStartRetryTimer;
  int _playbackStartRetryCount = 0;
  bool _automaticPlaybackRetry = false;
  DateTime? _nativeBufferingSince;
  DateTime? _nativeLastProgressAt;
  DateTime? _nativeLastRecoveryAt;
  DateTime? _nativeErrorSince;
  double _nativeLastObservedPositionMs = -1;
  double _nativeLastGoodPositionMs = 0;
  int _nativeRecoveryAttempts = 0;
  bool _nativePollingInFlight = false;
  bool _nativeBufferRecoveryRunning = false;
  bool _musicResumeInFlight = false;
  bool _nativeReady = false, _nativePlaying = false, _nativeBuffering = false;
  double _nativePositionMs = 0, _nativeDurationMs = 0;
  final Map<String, Map<String, dynamic>> _nativeStreamCache = {};
  final Map<String, Map<String, dynamic>> _nativeAudioCache = {};
  final Map<String, Future<Map<String, dynamic>?>> _nativeAudioPrefetchJobs = {};
  final Map<String, Map<String, dynamic>> _musicVideoStreamCache = {};
  final Map<String, DateTime> _musicVideoStreamCacheAt = {};
  final Map<String, Future<Map<String, dynamic>?>> _musicVideoStreamJobs = {};
  Map<String, dynamic>? _currentAudioStream;
  bool _musicVideoMode = false;
  bool _relatedExpanded = false;
  double _relatedSwipeDistance = 0;
  bool _musicVideoFullscreen = false;
  double _musicVideoAspectRatio = 16 / 9;
  KMTrack? _cur;
  final GlobalKey<_KMTvScreenState> _tvScreenKey = GlobalKey<_KMTvScreenState>();

  @override
  void initState() {
    super.initState();
    _playerEventsChannel.setMethodCallHandler((call) async {
      if (call.method == 'interaction' && mounted && _cur != null) {
        final interaction = call.arguments?.toString() ?? '';
        _revealPlayerControls(focusPlay: interaction == 'key');
      }
    });
    _anim = AnimationController(
        vsync: this, duration: const Duration(seconds: 12))
      ..repeat();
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
    unawaited(_detectTvDevice());
    Future.delayed(const Duration(seconds: 6), () {
      if (mounted) unawaited(_checkForUpdatesOnStartup());
    });
  }

  Future<void> _detectTvDevice() async {
    // A transient MethodChannel startup race must not leave an Android TV
    // permanently in touch mode until the next app launch.
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final detected = await _newPipeChannel
            .invokeMethod<bool>('isTvDevice')
            .timeout(const Duration(seconds: 3));
        if (!mounted) return;
        if (detected != null) {
          if (detected != _isTvDevice) {
            setState(() => _isTvDevice = detected);
          }
          return;
        }
      } catch (_) {
        // Retry briefly while the native Flutter channel finishes starting.
      }
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
    }
    // If native detection remains unavailable, keep the safe touch-first
    // fallback; wide tablets still retain their large-screen layout.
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
    final hasYoutubeMusicCatalog = s['musicCatalogSource'] == 'youtube-music-v1';
    if (hasCachedData && mounted) {
      setState(() {
        _favTracks
          ..clear()
          ..addAll(((s['favTracks'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMTrack.fromJson(e)));
        final storedCollections = ((s['favAlbums'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => KMCollectionItem.fromJson(e))
            .toList();
        _favAlbums
          ..clear()
          ..addAll(storedCollections.where((item) => item.type == KMCollectionType.album));
        _favPlaylists
          ..clear()
          ..addAll([
            ...storedCollections.where((item) => item.type == KMCollectionType.playlist),
            ...((s['favPlaylists'] as List?) ?? [])
                .whereType<Map>()
                .map((e) => KMCollectionItem.fromJson(e))
                .where((item) => item.type == KMCollectionType.playlist),
          ].fold<List<KMCollectionItem>>([], (items, item) {
            if (!items.any((saved) => saved.favKey == item.favKey)) items.add(item);
            return items;
          }));
        _favArtists
          ..clear()
          ..addAll(((s['favArtists'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMCollectionItem.fromJson(e)));
        _favMovies
          ..clear()
          ..addAll(((s['favMovies'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KmMediaItem.fromStoredJson(e)));
        _favSeries
          ..clear()
          ..addAll(((s['favSeries'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KmMediaItem.fromStoredJson(e)));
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
        if (hasYoutubeMusicCatalog) {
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
        }
        if (hasYoutubeMusicCatalog) {
          _homeBlocks = ((s['homeBlocks'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMTopicBlock.fromJson(e))
              .toList();
          _homeAlbums = ((s['homeAlbums'] as List?) ?? [])
              .whereType<Map>()
              .map((e) => KMCollectionItem.fromJson(e))
              .toList();
        } else {
          _homeBlocks = [];
          _homeAlbums = [];
          _newReleaseVideos = [];
        }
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
        _fetchHome(),
      ]);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
      });
      await _saveCatalog();
      // Prepare the two most useful film/series rows in the disk cache after
      // the first screen is already usable. The next visit can render them
      // immediately without waiting for TMDb or blocking startup.
      unawaited(_warmMediaCache());
    } catch (_) {
      if (mounted) setState(() { _loading = false; _refreshing = false; });
    }
  }

  Future<void> _warmMediaCache() async {
    if (_mediaCacheWarmupStarted || !_globalMediaApi.configured) return;
    _mediaCacheWarmupStarted = true;

    Future<void> warm(KmMediaKind kind, String category) async {
      try {
        await _globalMediaApi.catalogue(kind, category);
      } catch (_) {
        // A failed warm-up must never affect the home screen.
      }
    }

    // Let the first screen settle before background catalogue requests.
    // Fetch one catalogue at a time to avoid competing with poster loading,
    // remote-control navigation and playback on lower-powered TV devices.
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    await warm(KmMediaKind.movie, 'Mais Vistas Atualmente');
    if (!mounted) return;
    await warm(KmMediaKind.series, 'Mais Vistas Atualmente');
    if (!mounted) return;
    await warm(KmMediaKind.movie, 'Populares');
    if (!mounted) return;
    await warm(KmMediaKind.series, 'Populares');
  }

  Future<void> _loadSpotlightPlaylist() async {
    try {
      final playlists = await _searchYtMusicCollections(
        'YouTube Music Portugal hits mix', KMCollectionType.playlist, limit: 4);
      final playlist = playlists.isNotEmpty ? playlists.first : null;
      var tracks = <KMTrack>[];
      if (playlist != null && playlist.id.startsWith('PL')) {
        tracks = await _fetchYtPlaylistTracks(playlist.id, playlist.title, limit: 10);
      }
      if (tracks.isEmpty) {
        tracks = await _searchYtMusicTracks(
          'hits Portugal official audio music', limit: 10, strictSearch: false);
      }
      if (!mounted || tracks.isEmpty) return;
      final selected = playlist ?? KMCollectionItem(
        id: 'km-ytmusic-featured',
        title: 'Destaques YouTube Music',
        subtitle: 'Seleção musical',
        coverUrl: tracks.first.coverUrl,
        type: KMCollectionType.playlist,
      );
      setState(() {
        _spotlightPlaylist = selected;
        _spotlightTracks = tracks.take(10).toList();
      });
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

  Future<List<KMTrack>> _fetchYtMusicBrowseTracks(
    String browseId,
    String collectionTitle, {
    int limit = 40,
  }) async {
    final id = browseId.trim();
    if (id.isEmpty) return [];
    try {
      final response = await http.post(
        Uri.parse('https://music.youtube.com/youtubei/v1/browse?prettyPrint=false'),
        headers: const {
          'Content-Type': 'application/json',
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0.0.0 Safari/537.36',
          'Origin': 'https://music.youtube.com',
          'Referer': 'https://music.youtube.com/',
        },
        body: json.encode({
          'context': {'client': {
            'clientName': 'WEB_REMIX',
            'clientVersion': '1.20240101.01.00',
            'hl': 'pt',
            'gl': 'PT',
          }},
          'browseId': id,
        }),
      ).timeout(const Duration(seconds: 7));
      if (response.statusCode != 200) return [];
      final decoded = json.decode(response.body);
      final tracks = <KMTrack>[];
      final seen = <String>{};

      String textRuns(dynamic value) {
        if (value is! Map) return '';
        final runs = value['runs'];
        if (runs is! List) return '';
        return runs.map((run) => run is Map ? '${run['text'] ?? ''}' : '').join().trim();
      }

      void walk(dynamic node) {
        if (tracks.length >= limit) return;
        if (node is Map) {
          final renderer = node['musicResponsiveListItemRenderer'];
          if (renderer is Map) {
            final playlistData = renderer['playlistItemData'];
            final playlistVideoId = playlistData is Map
                ? (playlistData['videoId']?.toString() ?? '') : '';
            final nav = renderer['navigationEndpoint'];
            final watch = nav is Map ? nav['watchEndpoint'] : null;
            final endpointId = watch is Map
                ? (watch['videoId']?.toString() ?? '') : '';
            final overlay = renderer['overlay'];
            final overlayRenderer = overlay is Map
                ? overlay['musicItemThumbnailOverlayRenderer'] : null;
            final overlayContent = overlayRenderer is Map
                ? overlayRenderer['content'] : null;
            final playButton = overlayContent is Map
                ? overlayContent['musicPlayButtonRenderer'] : null;
            final playEndpoint = playButton is Map
                ? playButton['playNavigationEndpoint'] : null;
            final playWatch = playEndpoint is Map
                ? playEndpoint['watchEndpoint'] : null;
            final playId = playWatch is Map
                ? (playWatch['videoId']?.toString() ?? '') : '';
            final videoId = [playlistVideoId, endpointId, playId]
                .firstWhere((value) => value.length == 11, orElse: () => '');
            final columns = renderer['flexColumns'];
            String title = '';
            String artist = '';
            if (columns is List && columns.isNotEmpty) {
              final first = columns.first;
              final firstRenderer = first is Map
                  ? first['musicResponsiveListItemFlexColumnRenderer'] : null;
              final firstText = firstRenderer is Map
                  ? firstRenderer['text'] : null;
              title = textRuns(firstText);
              if (columns.length > 1) {
                final second = columns[1];
                final secondRenderer = second is Map
                    ? second['musicResponsiveListItemFlexColumnRenderer'] : null;
                final secondText = secondRenderer is Map
                    ? secondRenderer['text'] : null;
                artist = textRuns(secondText);
              }
            }
            final thumbnail = renderer['thumbnail'];
            final musicThumb = thumbnail is Map
                ? thumbnail['musicThumbnailRenderer'] : null;
            final thumbData = musicThumb is Map ? musicThumb['thumbnail'] : null;
            final thumbs = thumbData is Map ? thumbData['thumbnails'] : null;
            String cover = '';
            if (thumbs is List && thumbs.isNotEmpty) {
              final last = thumbs.last;
              if (last is Map) cover = last['url']?.toString() ?? '';
            }
            if (videoId.length == 11 && title.isNotEmpty && seen.add(videoId) &&
                !RegExp(r'\b(karaoke|reaction|fan.?made|tribute|podcast)\b',
                    caseSensitive: false).hasMatch(title)) {
              tracks.add(KMTrack(
                title: _cleanVideoTitle(title),
                artist: artist.isNotEmpty ? _cleanVideoTitle(artist) : collectionTitle,
                coverUrl: cover,
                category: collectionTitle,
                youtubeVideoId: videoId,
              ));
            }
          }
          for (final value in node.values) {
            if (tracks.length >= limit) break;
            walk(value);
          }
        } else if (node is List) {
          for (final value in node) {
            if (tracks.length >= limit) break;
            walk(value);
          }
        }
      }

      walk(decoded);
      return tracks;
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

    // YoutubeExplode só consegue fornecer playlists; nunca classificar
    // resultados de playlists como se fossem álbuns ou artistas.
    if (type != KMCollectionType.playlist) return [];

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
    bool strictSearch = false,
  }) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) return [];
    try {
      final res = await _yt.search.search(cleanQuery)
          .timeout(const Duration(seconds: 5));
      final ranked = <MapEntry<int, KMTrack>>[];
      final queryCore = _normaliseVideoText(cleanQuery)
          .replaceAll(RegExp(r'\b(official|audio|video|music|song|songs|track|tracks)\\b'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ').trim();
      final wantedWords = queryCore.split(' ')
          .where((word) => word.length > 1).toSet();
      var order = 0;
      for (final v in res) {
        final vid = v.id.value.trim();
        final rawTitle = v.title.trim();
        final rawAuthor = v.author.trim();
        if (!_isAllowedMusicVideoDuration(v.duration) ||
            vid.length != 11 || rawTitle.isEmpty ||
            RegExp(r'\b(lyrics?|lyric video|karaoke|reaction|fan.?made|cover|nightcore|slowed|reverb|sped up|live concert|compilation|remix)\\b',
                caseSensitive: false).hasMatch(rawTitle)) {
          order++;
          continue;
        }
        final candidateTitle = _normaliseVideoText(rawTitle);
        final candidateWords = candidateTitle.split(' ')
            .where((word) => word.length > 1).toSet();
        final overlap = wantedWords.isEmpty ? 1.0 :
            wantedWords.intersection(candidateWords).length / wantedWords.length;
        // A pesquisa global não deve misturar faixas com títulos apenas vagamente relacionados.
        if (strictSearch && wantedWords.length >= 2 && overlap < 0.60) {
          order++;
          continue;
        }
        final author = _normaliseVideoText(rawAuthor);
        final officialArtistChannel =
            RegExp(r'\b(official|vevo)\\b', caseSensitive: false).hasMatch(rawAuthor) ||
            author.endsWith(' topic') ||
            (author.length > 3 && candidateTitle.contains(author));
        var score = (overlap * 100).round();
        if (officialArtistChannel) score += 45;
        if (RegExp(r'\b(official audio|official music video|audio oficial|video oficial)\\b',
            caseSensitive: false).hasMatch(rawTitle)) score += 25;
        final cover = v.thumbnails.highResUrl.isNotEmpty
            ? v.thumbnails.highResUrl
            : (v.thumbnails.mediumResUrl.isNotEmpty
                ? v.thumbnails.mediumResUrl
                : 'https://i.ytimg.com/vi/$vid/hqdefault.jpg');
        ranked.add(MapEntry(score * 1000 - order, KMTrack(
          title: _cleanVideoTitle(rawTitle),
          artist: _splitArtistFromTitle(rawTitle, rawAuthor),
          coverUrl: cover,
          category: 'YouTube Music',
          youtubeVideoId: vid,
        )));
        order++;
      }
      ranked.sort((a, b) => b.key.compareTo(a.key));
      return ranked.take(limit).map((entry) => entry.value).toList();
    } catch (_) {
      return [];
    }
  }

  // O catálogo musical, a pesquisa e as coleções são obtidos exclusivamente através do YouTube Music.

  Future<void> _fetchCharts({bool save = true}) async {
    if (_refreshing) return;
    if (mounted) setState(() => _refreshing = true);
    try {
      // Separar Portugal e catálogo global. A pesquisa é feita no YouTube Music;
      // álbuns, artistas e playlists mantêm as respetivas capas e páginas.
      final results = await Future.wait<dynamic>([
        _searchYtMusicTracks('hits Portugal música oficial', limit: 30),
        _searchYtMusicCollections('álbuns populares Portugal', KMCollectionType.album, limit: 18),
        _searchYtMusicCollections('artistas populares Portugal', KMCollectionType.artist, limit: 18),
        _searchYtMusicCollections('playlists populares Portugal', KMCollectionType.playlist, limit: 18),
        _searchYtMusicTracks('global top hits official audio', limit: 30),
        _searchYtMusicCollections('top global albums new releases', KMCollectionType.album, limit: 18),
        _searchYtMusicCollections('popular global music artists', KMCollectionType.artist, limit: 18),
        _searchYtMusicCollections('global hits music playlists', KMCollectionType.playlist, limit: 18),
        _searchYtMusicCollections('new music albums 2026', KMCollectionType.album, limit: 18),
      ]);
      final ptTracks = results[0] as List<KMTrack>;
      final ptAlbums = results[1] as List<KMCollectionItem>;
      final ptArtists = results[2] as List<KMCollectionItem>;
      final ptPlaylists = results[3] as List<KMCollectionItem>;
      final worldTracks = results[4] as List<KMTrack>;
      final worldAlbums = results[5] as List<KMCollectionItem>;
      final worldArtists = results[6] as List<KMCollectionItem>;
      final worldPlaylists = results[7] as List<KMCollectionItem>;
      final releases = results[8] as List<KMCollectionItem>;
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
          _trendingTracks = worldTracks.isNotEmpty ? worldTracks : _trendingTracks;
          _featuredAlbums = worldAlbums.isNotEmpty ? worldAlbums : _featuredAlbums;
          _featuredArtists = worldArtists.isNotEmpty ? worldArtists : _featuredArtists;
          _featuredPlaylists = worldPlaylists.isNotEmpty ? worldPlaylists : _featuredPlaylists;
          _blocks = [
            if (ptTracks.isNotEmpty) KMTopicBlock(
              id: 'ytmusic-portugal', name: 'Destaques Portugal',
              tracks: ptTracks, collections: ptPlaylists),
            if (worldTracks.isNotEmpty) KMTopicBlock(
              id: 'ytmusic-global', name: 'Êxitos globais',
              tracks: worldTracks, collections: worldPlaylists),
          ];
          _refreshing = false;
        });
      }
      if (save) await _saveCatalog();
    } catch (_) {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _saveCatalog() => _cache.write({
        'musicCatalogSource': 'youtube-music-v1',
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
        'favPlaylists': _favPlaylists.map((e) => e.toJson()).toList(),
        'favArtists': _favArtists.map((e) => e.toJson()).toList(),
        'favMovies': _favMovies.map((e) => e.toStoredJson()).toList(),
        'favSeries': _favSeries.map((e) => e.toStoredJson()).toList(),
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


  Future<void> _showStremioAddonSettings() async {
    final entries = (await KmStremioAddonSettings.loadEntries()).toList();
    final urls = entries.map((entry) => entry.url).toList();
    final enabledByUrl = <String, bool>{for (final entry in entries) entry.url: entry.enabled};
    final controller = TextEditingController();
    if (!mounted) { controller.dispose(); return; }
    var installing = false;
    String? message;
    bool messageIsError = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF111111),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: const Row(children: [
            Icon(Icons.extension_rounded, color: kBlueSoft),
            SizedBox(width: 10),
            Text('Addons Stremio', style: TextStyle(color: Colors.white)),
          ]),
          content: SizedBox(
            width: 520,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Adiciona o endereço manifest.json do addon. A KM verifica o manifesto antes de o guardar. Os addons instalados ficam disponíveis para filmes e séries quando disponibilizam fontes compatíveis.',
                    style: TextStyle(color: Colors.white70, fontSize: 12, height: 1.4),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => launchUrl(
                        Uri.parse('https://stremio-addons.net/addons?sort=popular'),
                        mode: LaunchMode.externalApplication,
                      ),
                      icon: const Icon(Icons.storefront_outlined, color: kBlueSoft),
                      label: const Text('Explorar catálogo de addons', style: TextStyle(color: kBlueSoft)),
                    ),
                  ),
                  const SizedBox(height: 5),
                  TextField(
                    controller: controller,
                    keyboardType: TextInputType.url,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'https://servidor-do-addon/manifest.json',
                      hintStyle: const TextStyle(color: Colors.white30),
                      filled: true,
                      fillColor: const Color(0xFF202020),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      suffixIcon: IconButton(
                        tooltip: 'Validar e instalar',
                        onPressed: installing ? null : () async {
                          final url = controller.text.trim();
                          if (url.isEmpty) return;
                          setDialogState(() { installing = true; message = null; });
                          final client = KmStremioAddonClient();
                          try {
                            final manifest = await client.inspectManifest(url);
                            if (!manifest.supportsStreams) {
                              throw Exception('O manifesto não declara suporte a streams de filmes ou séries.');
                            }
                            if (!urls.contains(url)) {
                              urls.add(url);
                              await KmStremioAddonSettings.save(urls);
                            }
                            controller.clear();
                            setDialogState(() {
                              message = 'Addon validado e instalado: ${manifest.name}';
                              messageIsError = false;
                            });
                          } catch (error) {
                            setDialogState(() {
                              message = error.toString().replaceFirst('Exception: ', '');
                              messageIsError = true;
                            });
                          } finally {
                            client.dispose();
                            setDialogState(() => installing = false);
                          }
                        },
                        icon: installing
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: kBlueSoft))
                            : const Icon(Icons.add_circle_rounded, color: kBlueSoft),
                      ),
                    ),
                    onSubmitted: (_) {},
                  ),
                  if (message != null) ...[
                    const SizedBox(height: 7),
                    Text(message!, style: TextStyle(
                      color: messageIsError ? Colors.orangeAccent : Colors.greenAccent,
                      fontSize: 11,
                    )),
                  ],
                  const SizedBox(height: 14),
                  const Text('Instalados', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Expanded(
                    child: urls.isEmpty
                        ? const Center(child: Text('Ainda não instalaste addons.', style: TextStyle(color: Colors.white38, fontSize: 12)))
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: urls.length,
                            separatorBuilder: (_, __) => const Divider(color: Colors.white10, height: 1),
                            itemBuilder: (_, index) => ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.extension_outlined, color: kBlueSoft, size: 20),
                              title: Text(
                                urls[index] == KmStremioAddonSettings.hdhubManifest
                                    ? 'HDHUB'
                                    : urls[index] == KmStremioAddonSettings.torrentioManifest
                                        ? 'Torrentio'
                                        : (Uri.tryParse(urls[index])?.host ?? urls[index]),
                                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                              subtitle: Text(urls[index], maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white38, fontSize: 10)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (urls[index] == KmStremioAddonSettings.hdhubManifest ||
                                      urls[index] == KmStremioAddonSettings.torrentioManifest)
                                    Row(mainAxisSize: MainAxisSize.min, children: [
                                      Text(
                                        urls[index] == KmStremioAddonSettings.hdhubManifest
                                            ? 'Integrado · 1.º'
                                            : 'Integrado · 2.º',
                                        style: const TextStyle(color: Colors.greenAccent, fontSize: 10, fontWeight: FontWeight.w700),
                                      ),
                                      Switch(
                                        value: enabledByUrl[urls[index]] ?? true,
                                        activeColor: kBlueSoft,
                                        onChanged: (enabled) async {
                                          await KmStremioAddonSettings.setEnabled(urls[index], enabled);
                                          setDialogState(() => enabledByUrl[urls[index]] = enabled);
                                        },
                                      ),
                                    ])
                                  else ...[
                                    Switch(
                                      value: enabledByUrl[urls[index]] ?? true,
                                      activeColor: kBlueSoft,
                                      onChanged: (enabled) async {
                                        await KmStremioAddonSettings.setEnabled(urls[index], enabled);
                                        setDialogState(() => enabledByUrl[urls[index]] = enabled);
                                      },
                                    ),
                                    IconButton(
                                      tooltip: 'Remover addon',
                                      onPressed: () async {
                                        urls.removeAt(index);
                                        enabledByUrl.removeWhere((key, _) => !urls.contains(key));
                                        await KmStremioAddonSettings.save(urls);
                                        setDialogState(() {});
                                      },
                                      icon: const Icon(Icons.delete_outline_rounded, color: Colors.white54),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 6),
                  const Row(children: [
                    Icon(Icons.closed_caption_rounded, color: Colors.greenAccent, size: 17),
                    SizedBox(width: 7),
                    Expanded(child: Text('OpenSubtitles incluído · Português prioritário · sempre ativo',
                      style: TextStyle(color: Colors.white70, fontSize: 11))),
                  ]),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Fechar', style: TextStyle(color: Colors.white54)),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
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
                const Text('Addons Stremio', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _showStremioAddonSettings,
                    icon: const Icon(Icons.extension_outlined, color: kBlueSoft),
                    label: const Text('Gerir addons Stremio', style: TextStyle(color: kBlueSoft)),
                  ),
                ),
                const SizedBox(height: 10),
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
    if (mounted) {
      setState(() {
        _lyricsLoading = true;
        _lyricsError = null;
        _syncedLyrics.clear();
        _activeLyricIndex = -1;
      });
    }
    try {
      // Esperar brevemente pela duração real do stream iniciado. A duração
      // do áudio reproduzido é a melhor pista para distinguir edições.
      final durationDeadline = DateTime.now().add(const Duration(seconds: 5));
      while (mounted && _cur?.favKey == track.favKey &&
          _nativeDurationMs <= 0 && DateTime.now().isBefore(durationDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (!mounted || _cur?.favKey != track.favKey) return;
      final playbackDuration = _nativeDurationMs > 0
          ? _nativeDurationMs / 1000.0 : 0.0;

      String normalize(String value) => value
          .toLowerCase()
          .replaceAll(RegExp(r'\([^)]*\)|\[[^]]*\]'), ' ')
          .replaceAll(RegExp(r'\b(feat|featuring|ft)\.?\b.*$'), '')
          .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .trim()
          .replaceAll(RegExp(r'\s+'), ' ');

      final wantedTitle = normalize(track.title);
      final wantedArtist = normalize(track.artist);
      final query = <String, String>{
        'artist_name': track.artist,
        'track_name': track.title,
      };
      final response = await http.get(
        Uri.https('lrclib.net', '/api/search', query),
        headers: const {
          'Accept': 'application/json',
          'User-Agent': 'KM Music/1.0 (Android)',
        },
      ).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200) {
        throw Exception('LRCLIB indisponível (${response.statusCode}).');
      }
      final decoded = json.decode(response.body);
      if (decoded is! List) {
        throw Exception('Resposta inválida da LRCLIB.');
      }

      final candidates = decoded.whereType<Map>().where((candidate) =>
          (candidate['syncedLyrics'] ?? '').toString().trim().isNotEmpty
      ).toList();

      int scoreCandidate(Map candidate) {
        final title = normalize((candidate['trackName'] ?? '').toString());
        final artist = normalize((candidate['artistName'] ?? '').toString());
        var score = 0;
        if (title == wantedTitle) score += 100;
        else if (title.contains(wantedTitle) || wantedTitle.contains(title)) score += 35;
        if (artist == wantedArtist) score += 100;
        else if (artist.contains(wantedArtist) || wantedArtist.contains(artist)) score += 35;

        final candidateDuration = (candidate['duration'] as num?)?.toDouble();
        if (playbackDuration > 0 && candidateDuration != null) {
          final difference = (candidateDuration - playbackDuration).abs();
          if (difference <= 2) score += 100;
          else if (difference <= 5) score += 75;
          else if (difference <= 10) score += 45;
          else if (difference <= 15) score += 10;
          else score -= 100;
        } else if (candidateDuration != null) {
          score += 5;
        }

        final versionText = '${candidate['trackName'] ?? ''} ${candidate['albumName'] ?? ''}'.toLowerCase();
        if (RegExp(r'\b(live|remix|karaoke|cover|demo|acoustic|sped up|slowed|reverb)\b').hasMatch(versionText)) {
          score -= 35;
        }
        return score;
      }

      candidates.sort((a, b) => scoreCandidate(b).compareTo(scoreCandidate(a)));
      Map<String, dynamic>? lyricData;
      for (final candidate in candidates) {
        final title = normalize((candidate['trackName'] ?? '').toString());
        final artist = normalize((candidate['artistName'] ?? '').toString());
        final titleMatches = title == wantedTitle ||
            (title.isNotEmpty && wantedTitle.isNotEmpty &&
             (title.contains(wantedTitle) || wantedTitle.contains(title)));
        final artistMatches = artist == wantedArtist ||
            (artist.isNotEmpty && wantedArtist.isNotEmpty &&
             (artist.contains(wantedArtist) || wantedArtist.contains(artist)));
        if (!titleMatches || !artistMatches) continue;

        final candidateDuration = (candidate['duration'] as num?)?.toDouble();
        if (playbackDuration > 0 && candidateDuration != null &&
            (candidateDuration - playbackDuration).abs() > 15) {
          continue;
        }
        if (scoreCandidate(candidate) < 150) continue;
        lyricData = Map<String, dynamic>.from(candidate);
        break;
      }

      if (lyricData == null) {
        throw Exception('Não encontrei uma letra sincronizada suficientemente próxima desta versão.');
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
        _lyricsLoading = false;
        _lyricsError = e.toString();
        _syncedLyrics.clear();
        _activeLyricIndex = -1;
      });
    }
  }

  void _startLyricsTicker() {
    _lyricsTicker?.cancel();
    _lyricsTicker = Timer.periodic(const Duration(milliseconds: 180), (_) {
      if (!mounted || !_lyricsEnabled || _syncedLyrics.isEmpty) return;
      final seconds = _nativePositionMs / 1000.0;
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
    // No ecrã completo horizontal, os controlos reaparecem ao toque e
    // desaparecem novamente após cinco segundos de reprodução.
    _playerControlsHideTimer?.cancel();
    if (!_musicVideoFullscreen || !_nativePlaying) return;
    _playerControlsHideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || !_musicVideoFullscreen || !_nativePlaying ||
          !_playerControlsVisible) return;
      setState(() => _playerControlsVisible = false);
    });
  }

  void _revealPlayerControls({bool focusPlay = false}) {
    if (!mounted) return;
    if (!_playerControlsVisible) setState(() => _playerControlsVisible = true);
    _schedulePlayerControlsHide();
    if (focusPlay) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _playerControlsVisible) {
          (_musicVideoFullscreen
                  ? _fullscreenPlayerControlsFocusNode
                  : _playerControlsFocusNode)
              .requestFocus();
        }
      });
    }
  }

  void _scheduleMiniPlayerControlsHide() {
    _miniPlayerControlsHideTimer?.cancel();
    // Keep remote-operated mini-player controls visible on Android TV.
    if (_isTvDevice) return;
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

  Future<void> _toggleLyrics() async {
    final enable = !_lyricsEnabled;
    if (enable) {
      // As letras substituem apenas a imagem da capa/vídeo; o som e a
      // reprodução mantêm-se ativos para acompanhar a sincronização.
      setState(() {
        _lyricsEnabled = true;
        _nextLyricsEnabled = true;
      });
      if (_cur != null) unawaited(_loadSyncedLyrics(_cur!));
    } else {
      _lyricsTicker?.cancel();
      if (mounted) setState(() {
        _lyricsEnabled = false;
        _nextLyricsEnabled = false;
      });
    }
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
      _searchArtists = [];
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

  void _jumpFavoritesToTopAfterUpdate() {
    if (_tab != 7) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tab == 7 && _scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0);
      }
    });
  }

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
    _jumpFavoritesToTopAfterUpdate();
  }

  bool _isFavAlbum(KMCollectionItem a) {
    final collection = a.type == KMCollectionType.playlist ? _favPlaylists : _favAlbums;
    return collection.any((x) => x.favKey == a.favKey);
  }

  bool _isFavArtist(KMCollectionItem a) =>
      _favArtists.any((x) => x.favKey == a.favKey);

  void _toggleFavArtist(KMCollectionItem artist) {
    if (artist.type != KMCollectionType.artist) return;
    setState(() {
      final index = _favArtists.indexWhere((x) => x.favKey == artist.favKey);
      if (index >= 0) {
        _favArtists.removeAt(index);
      } else {
        _favArtists.insert(0, artist);
      }
    });
    _saveFavs();
    _jumpFavoritesToTopAfterUpdate();
  }

  void _toggleFavAlbum(KMCollectionItem a) {
    final collection = a.type == KMCollectionType.playlist ? _favPlaylists : _favAlbums;
    setState(() {
      final i = collection.indexWhere((x) => x.favKey == a.favKey);
      if (i >= 0) {
        collection.removeAt(i);
      } else {
        collection.insert(0, a);
      }
    });
    _saveFavs();
    _jumpFavoritesToTopAfterUpdate();
  }

  Future<void> _pauseMusicForTv() async {
    _miniPlayerControlsHideTimer?.cancel();
    if (mounted) setState(() {
      // Na aba TV não existe miniplayer de música: a emissão ocupa o ecrã.
      _minimized = false;
      _miniPlayerControlsVisible = false;
      _lastMiniPlayer = 'none';
    });
    // The TV and music players share one native ExoPlayer. Save the exact
    // music position before TV replaces its media item.
    _musicSessionBeforeTv = _cur != null && _nativeReady;
    _musicWasPlayingBeforeTv = _nativePlaying;
    _musicVideoBeforeTv = _musicVideoMode;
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
    // Pause the shared ExoPlayer even while buffering so the TV stream
    // never overlaps with music audio.
    if (_cur != null) {
      await _newPipeChannel.invokeMethod('pauseNative').catchError((_) {});
      _nativePlaying = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _pauseMusicForMedia() async {
    // Movies and series must not leave audio or a radio/TV decoder running
    // underneath the catalogue. Keep the music identity in the mini-player,
    // but release its native media item; Play will resolve a fresh stream.
    final keepMiniPlayer = _cur != null && _lastMiniPlayer == 'music';
    await _newPipeChannel.invokeMethod('stopNative').catchError((_) {});
    if (mounted) {
      setState(() {
        _nativeReady = false;
        _nativePlaying = false;
        _nativeBuffering = false;
        _nativePositionMs = 0;
        _nativeDurationMs = 0;
        _nativeErrorSince = null;
        _nativeBufferingSince = null;
        if (keepMiniPlayer) {
          _minimized = true;
          _miniPlayerControlsVisible = true;
          _lastMiniPlayer = 'music';
        }
      });
      if (keepMiniPlayer) _scheduleMiniPlayerControlsHide();
    }
    // TV and radio use a separate Flutter player; dispose it instead of
    // merely pausing it so it cannot remain alive in the background.
    await _tvScreenKey.currentState?.stopPlayback();
  }

  Future<void> _syncPlaybackForTab(int idx, int previousTab) async {
    if (idx == 3) {
      await _pauseMusicForTv();
      // The TV page is created lazily on first entry; wait for its first frame
      // before asking it to select the default channel.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      // The TV tab always opens on CNN Portugal. Radio mode is entered only
      // through the separate radio action, never inherited from the last view.
      await _tvScreenKey.currentState?.showTv();
      return;
    }
    if (idx == 5 || idx == 6) {
      // Films and series are quiet viewing areas: pause any music or radio
      // session before entering, without discarding its current position.
      await _pauseMusicForMedia();
      return;
    }
    if (previousTab == 3) {
      if (_tvScreenKey.currentState?.hasPlayer == true) {
        if (mounted) setState(() => _lastMiniPlayer = 'tv');
      } else if (_cur != null) {
        if (mounted) setState(() => _lastMiniPlayer = 'music');
      }
    }
  }

  void _selectTab(int idx, {bool preserveTvSelection = false}) {
    if (idx < 0 || idx > 7) return;
    final openRadios = idx == 4;
    if (openRadios) idx = 3;
    if (idx == 3) {
      _initializedPages.add(1);
    } else if (idx == 5) {
      _initializedPages.add(2);
    } else if (idx == 6) {
      _initializedPages.add(3);
    } else {
      _initializedPages.add(0);
    }
    final previousTab = _tab;
    if (idx != previousTab) {
      _tabHistory.removeWhere((tab) => tab == idx);
      _tabHistory.add(previousTab);
      if (_tabHistory.length > 20) _tabHistory.removeAt(0);
    }
    setState(() {
      _tab = idx;
      if (idx == 3) {
        _minimized = false;
        _miniPlayerControlsVisible = false;
        _lastMiniPlayer = 'none';
      } else if (_cur != null && _nativeReady) {
        _minimized = true;
        _miniPlayerControlsVisible = true;
      }
    });
    if (idx != 3 && _cur != null && _nativeReady) _scheduleMiniPlayerControlsHide();
    if (openRadios) {
      // Radio entry is handled after the frame by showRadios().
      unawaited(_pauseMusicForTv());
    } else if (!preserveTvSelection) {
      unawaited(_syncPlaybackForTab(idx, previousTab));
    }
    if (openRadios) WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tab == 3) unawaited(_tvScreenKey.currentState?.showRadios());
    });
    if (idx == 1 && _isTvDevice) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tab == 1) _searchFocus.requestFocus();
      });
    }
    if (idx == 7) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _tab != 7) return;
        if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
        if (_favAlbums.isNotEmpty || _favPlaylists.isNotEmpty) {
          _favAlbumFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _toggleMusicFromMiniPlayer() async {
    if (_tab == 3) {
      // Mudar o foco para Música primeiro: a sessão TV pausa e a sessão
      // musical é restaurada na posição e no estado em que ficou.
      final previousTab = _tab;
      setState(() {
        _tab = 0;
        _minimized = false;
        _miniPlayerControlsVisible = true;
      });
      await _syncPlaybackForTab(0, previousTab);
      // Se a música estava pausada antes de abrir TV, o botão Play deve
      // retomá-la; se já estava a tocar, a restauração já o fez.
      if (mounted && !_nativePlaying) await _musicPauseOrResume();
    } else {
      await _musicPauseOrResume();
    }
    if (mounted) setState(() {});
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
    if (_lyricsEnabled) {
      await _toggleLyrics();
      return false;
    }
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
      while (_tabHistory.isNotEmpty && _tabHistory.last == previousTab) {
        _tabHistory.removeLast();
      }
      final targetTab = _tabHistory.isNotEmpty ? _tabHistory.removeLast() : 0;
      setState(() => _tab = targetTab);
      unawaited(_syncPlaybackForTab(targetTab, previousTab));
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

  Future<void> _openCollection(KMCollectionItem item) async {
    var tracks = <KMTrack>[];
    try {
      // YouTube Music album/artist browse IDs não são playlist IDs.
      // Para playlists PL, carregar a lista original; nos restantes casos,
      // procurar as faixas pela coleção sem recorrer a um catálogo externo.
      if (item.type == KMCollectionType.playlist &&
          item.id.startsWith('PL')) {
        tracks = await _fetchYtPlaylistTracks(item.id, item.title, limit: 40);
      } else {
        tracks = await _fetchYtMusicBrowseTracks(
          item.id, item.title, limit: 40);
      }
      if (tracks.isEmpty) {
        final query = item.type == KMCollectionType.artist
            ? '${item.title} official audio songs'
            : '${item.title} ${item.subtitle} official audio';
        tracks = await _searchYtMusicTracks(query, limit: 24);
      }
    } catch (_) {}
    if (tracks.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Não foi possível carregar as músicas desta coleção. Tenta novamente.'),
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

  Map<String, String> _parseSearchFilters(String raw) {
    final year = RegExp(r'(?:year|ano):([0-9]{4})', caseSensitive: false)
        .firstMatch(raw)?.group(1);
    final genreMatch = RegExp(
      r'(?:genre|genero|género):(?:"([^"]+)"|([a-zA-ZÀ-ÿ-]+))',
      caseSensitive: false,
    ).firstMatch(raw);
    final genre = genreMatch?.group(1) ?? genreMatch?.group(2);
    return {
      if (year != null) 'year': year,
      if (genre != null)
        'genre': genre.toLowerCase().replaceAll(RegExp(r'\s+'), '-'),
    };
  }

  String _searchTextWithoutFilters(String raw) => raw
      .replaceAll(RegExp(r'(?:year|ano):[0-9]{4}', caseSensitive: false), '')
      .replaceAll(RegExp(
        r'(?:genre|genero|género):(?:"[^"]+"|[a-zA-ZÀ-ÿ-]+)',
        caseSensitive: false,
      ), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  Future<void> _searchGlobalMedia(String query, int requestId) async {
    if (!_globalMediaApi.configured) {
      if (mounted && requestId == _searchRequestId) {
        setState(() {
          _searchMovies = [];
          _searchSeries = [];
          _mediaSearchLoading = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _mediaSearchLoading = true);
    try {
      final filters = _parseSearchFilters(query);
      final textQuery = _searchTextWithoutFilters(query);
      final results = await Future.wait([
        _globalMediaApi.search(KmMediaKind.movie, textQuery,
          year: filters['year'], genre: filters['genre']),
        _globalMediaApi.search(KmMediaKind.series, textQuery,
          year: filters['year'], genre: filters['genre']),
      ]);
      if (!mounted || requestId != _searchRequestId || _searchCtrl.text.trim() != query) return;
      results[0].sort((a, b) => _searchMatchScore(textQuery, a.title)
          .compareTo(_searchMatchScore(textQuery, b.title)));
      results[1].sort((a, b) => _searchMatchScore(textQuery, a.title)
          .compareTo(_searchMatchScore(textQuery, b.title)));
      setState(() { _searchMovies = results[0]; _searchSeries = results[1]; _mediaSearchLoading = false; });
    } catch (_) {
      if (mounted && requestId == _searchRequestId) setState(() { _searchMovies = []; _searchSeries = []; _mediaSearchLoading = false; });
    }
  }

  Future<void> _openGlobalChannel(_KMTvChannel channel, {required bool radios}) async {
    if (!mounted) return;
    _selectTab(3, preserveTvSelection: true);
    await _pauseMusicForTv();
    await _tvScreenKey.currentState?.playSearchChannel(channel, radios: radios);
  }

  Widget _searchChannelCarousel(String title, List<_KMTvChannel> items, bool tv, {required bool radios}) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 18),
      Text(title, style: TextStyle(color: Colors.white, fontSize: tv ? 21 : 16.5, fontWeight: FontWeight.w800)),
      const SizedBox(height: 9),
      SizedBox(height: tv ? 86 : 76, child: ListView.separated(
        scrollDirection: Axis.horizontal, itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 9),
        itemBuilder: (_, i) => _CardBtn(radius: 12, onTap: () => _openGlobalChannel(items[i], radios: radios),
          child: Container(width: tv ? 220 : 175, padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              ClipRRect(borderRadius: BorderRadius.circular(8), child: SizedBox(width: tv ? 56 : 48, height: tv ? 56 : 48,
                child: items[i].logo.isEmpty ? Icon(radios ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white54)
                  : CachedNetworkImage(imageUrl: items[i].logo, fit: BoxFit.contain,
                    errorWidget: (_, __, ___) => Icon(radios ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white54)))),
              const SizedBox(width: 8),
              Expanded(child: Text(items[i].name, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800))),
            ]),
          )),
      )),
    ]);
  }

  void _navigateFromMediaDetail(int tab) {
    final navigator = Navigator.of(context, rootNavigator: true);
    navigator.popUntil((route) => route.isFirst);
    _selectTab(tab);
  }

  Future<void> _openGlobalMedia(KmMediaItem item) async {
    _selectTab(item.kind == KmMediaKind.movie ? 5 : 6);
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KmMediaDetailsScreen(
      item: item, api: _globalMediaApi,
      wideLayout: _isTvDevice || (MediaQuery.sizeOf(context).width >= 700 && MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height),
      isFavorite: _isFavMedia, onToggleFavorite: _toggleFavMedia,
      onNavigate: _navigateFromMediaDetail,
    )));
    // Do not leave an old global query and stale results behind after the
    // user returns from a movie or series detail page.
    if (!mounted) return;
    setState(() {
      _searchCtrl.clear();
      _searchTracks = [];
      _searchArtists = [];
      _searchAlbums = [];
      _searchMovies = [];
      _searchSeries = [];
      _searching = false;
      _mediaSearchLoading = false;
    });
  }

  Widget _searchMediaCarousel(String title, List<KmMediaItem> items, bool tv) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 18),
      Text(title, style: TextStyle(color: Colors.white, fontSize: tv ? 19 : 16.5, fontWeight: FontWeight.w800)),
      const SizedBox(height: 10),
      SizedBox(height: tv ? 255 : 220, child: ListView.separated(
        scrollDirection: Axis.horizontal, itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 11),
        itemBuilder: (_, i) => KmMediaPoster(item: items[i], tv: tv, landscape: false,
          onTap: () => _openGlobalMedia(items[i]), isFavorite: _isFavMedia(items[i]),
          onToggleFavorite: () => _toggleFavMedia(items[i])),
      )),
    ]);
  }

  int _searchMatchScore(String query, String primary, [String secondary = '']) {
    final q = query.toLowerCase().trim();
    final a = primary.toLowerCase().trim();
    final b = secondary.toLowerCase().trim();
    if (q.isEmpty) return 5;
    if (a == q) return 0;
    if (a.startsWith(q)) return 1;
    if (a.contains(q)) return 2;
    if (b == q) return 3;
    if (b.startsWith(q) || b.contains(q)) return 4;
    return 5;
  }

  bool _searchPrefersMusic() {
    final query = _searchTextWithoutFilters(_searchCtrl.text).toLowerCase().trim();
    if (query.isEmpty) return false;

    final exactMedia = [..._searchMovies, ..._searchSeries]
        .where((item) => item.title.toLowerCase().trim() == query)
        .toList();
    final exactArtists = _searchArtists.where((item) =>
        item.title.toLowerCase().trim() == query ||
        item.subtitle.toLowerCase().trim() == query).toList();
    final exactAlbum = _searchAlbums.any((item) =>
        item.title.toLowerCase().trim() == query);
    final exactTrackTitle = _searchTracks.any((item) =>
        item.title.toLowerCase().trim() == query);

    // A precise song or album title is a strong music intent, even if a film
    // happens to share its name.
    if (exactTrackTitle || exactAlbum) return true;

    // An exact artist name should lead with music when the search actually
    // returned a meaningful set of that artist's tracks. This avoids making
    // an unrelated one-off artist match outrank a clear film such as Avatar.
    final exactArtistNames = exactArtists
        .map((artist) => artist.title.toLowerCase().trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final tracksByExactArtist = _searchTracks.where((track) {
      final artist = track.artist.toLowerCase().trim();
      return exactArtistNames.any((name) => artist.contains(name)) ||
          artist == query;
    }).length;
    final strongArtistIntent = exactArtists.isNotEmpty && tracksByExactArtist >= 3;

    if (exactMedia.isNotEmpty) {
      final highlyRatedExactMedia = exactMedia.any((item) => item.rating >= 7.4);
      if (highlyRatedExactMedia || !strongArtistIntent) return false;
    }
    return strongArtistIntent || (exactMedia.isEmpty && exactArtists.isNotEmpty);
  }

  Widget _searchMusicResults(bool tv) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_searchTracks.isNotEmpty) ...[
        const SizedBox(height: 20),
        _trackList(title: 'Músicas', tracks: _searchTracks,
          tv: tv, queueTitle: 'Pesquisa',
          firstItemFocusNode: tv ? _searchTrackResultFocus : null),
      ],
      if (_searchAlbums.isNotEmpty) ...[
        const SizedBox(height: 18),
        _carouselItems(title: 'Álbuns', items: _searchAlbums,
          tv: tv, favAlbum: true,
          firstItemFocusNode: tv ? _searchAlbumResultFocus : null),
      ],
      if (_searchArtists.isNotEmpty) ...[
        const SizedBox(height: 18),
        _carouselItems(title: 'Artistas', items: _searchArtists,
          tv: tv, circle: true,
          firstItemFocusNode: tv ? _searchArtistResultFocus : null),
      ],
      if (_searchPlaylists.isNotEmpty) ...[
        const SizedBox(height: 18),
        _carouselItems(title: 'Playlists YouTube Music', items: _searchPlaylists,
          tv: tv, favAlbum: true),
      ],
    ],
  );

  Widget _searchMediaResults(bool tv) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_searchMovies.isNotEmpty)
        _searchMediaCarousel('Filmes', _searchMovies, tv),
      if (_searchSeries.isNotEmpty)
        _searchMediaCarousel('Séries', _searchSeries, tv),
    ],
  );

  void _focusSearchResult() {
    if (!mounted || !_focusSearchResultsWhenReady) return;
    _focusSearchResultsWhenReady = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tab != 1) return;
      if (_searchTracks.isNotEmpty) {
        _searchTrackResultFocus.requestFocus();
      } else if (_searchAlbums.isNotEmpty) {
        _searchAlbumResultFocus.requestFocus();
      } else if (_searchArtists.isNotEmpty) {
        _searchArtistResultFocus.requestFocus();
      } else {
        _searchFocus.requestFocus();
      }
    });
  }

  void _onSearch(String q) {
    _searchTimer?.cancel();
    final requestId = ++_searchRequestId;
    _searchTimer = Timer(const Duration(milliseconds: 320), () async {
      final clean = q.trim();
      if (clean.isEmpty) {
        if (mounted) {
          setState(() {
            _searchTracks = [];
            _searchArtists = [];
            _searchAlbums = [];
            _searchPlaylists = [];
            _searchMovies = [];
            _searchSeries = [];
            _mediaSearchLoading = false;
            _searching = false;
          });
          _focusSearchResult();
        }
        return;
      }

      unawaited(_searchGlobalMedia(clean, requestId));
      // Os filtros ano:/género: são removidos do termo musical e usados
      // como contexto extra na pesquisa do catálogo de música.
      final filters = _parseSearchFilters(clean);
      final musicQuery = _searchTextWithoutFilters(clean);
      final musicQualifiers = [filters['genre'], filters['year']]
          .whereType<String>().where((value) => value.isNotEmpty).join(' ');
      final musicSearch = [musicQuery, musicQualifiers]
          .where((value) => value.isNotEmpty).join(' ').trim();
      if (musicQuery.isEmpty) {
        if (mounted) setState(() {
          _searchTracks = [];
          _searchArtists = [];
          _searchAlbums = [];
          _searchPlaylists = [];
          _searching = false;
        });
        return;
      }
      // Correspondência imediata com as faixas e coleções já carregadas nos Charts
      final lower = musicQuery.toLowerCase();
      final localTracks = _catalogTracksPool()
          .where((t) =>
              t.title.toLowerCase().contains(lower) ||
              t.artist.toLowerCase().contains(lower) ||
              t.category.toLowerCase().contains(lower))
          .toList();
      final localArtists = _catalogCollectionsPool()
          .where((c) => c.type == KMCollectionType.artist &&
              (c.title.toLowerCase().contains(lower) ||
               c.subtitle.toLowerCase().contains(lower)))
          .toList();
      final localCollections = _catalogCollectionsPool()
          .where((c) => c.type == KMCollectionType.album &&
              (c.title.toLowerCase().contains(lower) ||
               c.subtitle.toLowerCase().contains(lower)))
          .toList();

      if (mounted) {
        setState(() {
          _searchTracks = localTracks;
          _searchArtists = localArtists;
          _searchAlbums = localCollections;
          _searching = true;
        });
      }

      try {
        final res = await Future.wait([
          _searchYtMusicTracks('$musicSearch official audio', limit: 14, strictSearch: true),
          _searchYtMusicTracks('$musicSearch official music video', limit: 14, strictSearch: true),
          _searchYtMusicCollections(musicQuery, KMCollectionType.album, limit: 12),
          _searchYtMusicCollections(musicQuery, KMCollectionType.artist, limit: 12),
          _searchYtMusicCollections(musicQuery, KMCollectionType.playlist, limit: 10),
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
        ]) {
          final key = c.favKey.trim();
          if (key.isNotEmpty && seenCols.add(key)) {
            mergedCollections.add(c);
          }
        }

        final mergedPlaylists = <KMCollectionItem>[];
        final seenPlaylists = <String>{};
        for (final playlist in (res[4] as List<KMCollectionItem>)) {
          final key = playlist.favKey.trim();
          if (key.isNotEmpty && seenPlaylists.add(key)) mergedPlaylists.add(playlist);
        }

        final mergedArtists = <KMCollectionItem>[];
        final seenArtists = <String>{};
        for (final artist in [
          ...localArtists,
          ...(res[3] as List<KMCollectionItem>),
        ]) {
          final key = artist.favKey.trim();
          if (key.isNotEmpty && seenArtists.add(key)) mergedArtists.add(artist);
        }

        mergedTracks.sort((a, b) => _searchMatchScore(
            lower, a.title, a.artist).compareTo(
            _searchMatchScore(lower, b.title, b.artist)));
        mergedArtists.sort((a, b) => _searchMatchScore(
            lower, a.title, a.subtitle).compareTo(
            _searchMatchScore(lower, b.title, b.subtitle)));
        mergedCollections.sort((a, b) => _searchMatchScore(
            lower, a.title, a.subtitle).compareTo(
            _searchMatchScore(lower, b.title, b.subtitle)));
        setState(() {
          _searchTracks = mergedTracks;
          _searchArtists = mergedArtists;
          _searchAlbums = mergedCollections;
          _searchPlaylists = mergedPlaylists;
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
    // Os metadados da faixa vêm do YouTube Music; pesquisar artista + título
    // no NewPipe para resolver o vídeo oficial quando necessário.
    final artist = _cleanQuery(track.artist);
    final title = _cleanQuery(track.title);
    if (artist.isEmpty || title.isEmpty) return <String>[];

    final allQueries = [
      '$artist $title official music video',
      '$artist $title official video',
      '$artist $title music video',
      '$artist $title',
    ];
    final queries = broadSearch ? allQueries : allQueries.take(2).toList();

    Future<List<Map<String, dynamic>>> search(String query) async {
      try {
        final raw = await _newPipeChannel.invokeMethod<List<dynamic>>(
          'searchYouTube',
          {'query': query, 'limit': 20},
        ).timeout(const Duration(seconds: 12));
        return (raw ?? const <dynamic>[])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }

    final resultSets = <List<Map<String, dynamic>>>[];
    for (final query in queries) {
      resultSets.add(await search(query));
    }
    final ranked = <String, MapEntry<int, int>>{};
    var order = 0;
    for (final results in resultSets) {
      for (final item in results) {
        final id = (item['id'] ?? '').toString().trim();
        final candidateTitle = _cleanQuery((item['title'] ?? '').toString());
        final uploader = _cleanQuery((item['uploader'] ?? '').toString());
        if (id.length != 11 || candidateTitle.isEmpty) {
          order++;
          continue;
        }
        // Não rejeitar resultados por duração desconhecida ou por serem
        // ligeiramente mais longos: o extractor pode obter áudio na mesma.
        final wantedWords = title.toLowerCase().split(RegExp(r'\s+'))
            .where((word) => word.length > 1).toSet();
        final foundWords = candidateTitle.toLowerCase().split(RegExp(r'\s+'))
            .where((word) => word.length > 1).toSet();
        final titleRatio = wantedWords.isEmpty ? 0.0
            : wantedWords.intersection(foundWords).length / wantedWords.length;
        final artistWords = artist.toLowerCase().split(RegExp(r'\s+'))
            .where((word) => word.length > 1).toList();
        final artistMatches = artistWords.where((word) =>
            candidateTitle.toLowerCase().contains(word) ||
            uploader.toLowerCase().contains(word)).length;
        if (titleRatio < 0.60 || artistMatches == 0) {
          order++;
          continue;
        }
        final artistInTitle = artistWords.isNotEmpty &&
            artistWords.every((word) => candidateTitle.toLowerCase().contains(word));
        final artistInUploader = artistWords.isNotEmpty &&
            artistWords.every((word) => uploader.toLowerCase().contains(word));
        var score = (titleRatio * 70).round();
        if (artistInTitle) score += 22;
        if (artistInUploader) score += 35;
        if (RegExp(r'official music video|official video|music video|video oficial',
            caseSensitive: false).hasMatch(candidateTitle)) {
          score += 30;
        }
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

    final sets = <List<Map<String, dynamic>>>[];
    for (final query in queries) {
      sets.add(await search(query));
    }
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
    final resultSets = <List<Map<String, dynamic>>>[];
    for (final query in queries) {
      resultSets.add(await search(query));
    }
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

  Future<List<String>> _findMatchingAudioIds(KMTrack track) async {
    final cacheKey = '${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}';
    final cached = _audioIdCache[cacheKey];
    if (cached != null && cached.isNotEmpty) return List<String>.from(cached);

    final artist = _cleanQuery(track.artist);
    final title = _cleanQuery(track.title);
    if (artist.isEmpty || title.isEmpty) return <String>[];

    final queries = [
      // "lyrics" costuma encontrar uploads de áudio com a letra, antes
      // de procurar versões genéricas de áudio/Topic.
      '$artist $title lyrics',
      '$artist $title official audio',
      '$artist $title audio',
      '$artist $title topic',
    ];
    final results = <Map<String, dynamic>>[];

    Future<void> searchYoutubeExplode(String query) async {
      try {
        final found = await _yt.search.search(query)
            .timeout(const Duration(seconds: 8));
        results.addAll(found.take(20).map((video) => <String, dynamic>{
          'id': video.id.value,
          'title': video.title,
          'uploader': video.author,
          'durationSeconds': video.duration?.inSeconds ?? 0,
        }));
      } catch (_) {}
    }

    Future<void> searchNewPipe(String query) async {
      try {
        final raw = await _newPipeChannel.invokeMethod<List<dynamic>>(
          'searchYouTube', {'query': query, 'limit': 20},
        ).timeout(const Duration(seconds: 7));
        results.addAll((raw ?? const <dynamic>[])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item)));
      } catch (_) {}
    }

    // Começar pela biblioteca Dart, que não depende do serviço NewPipe.
    // Só consultar NewPipe se não houver resultados válidos da primeira fonte.
    for (final query in queries) {
      await searchYoutubeExplode(query);
      if (results.isNotEmpty) break;
    }

    List<String> rankResults() {
      final wantedWords = title.toLowerCase().split(RegExp(r'\s+'))
          .where((word) => word.length > 1).toSet();
      final artistWords = artist.toLowerCase().split(RegExp(r'\s+'))
          .where((word) => word.length > 1).toList();
      final ranked = <String, MapEntry<int, int>>{};
      var order = 0;
      for (final item in results) {
        final id = (item['id'] ?? '').toString().trim();
        final rawTitle = (item['title'] ?? '').toString();
        final rawUploader = (item['uploader'] ?? '').toString();
        final candidate = _cleanQuery(rawTitle).toLowerCase();
        final uploader = _cleanQuery(rawUploader).toLowerCase();
        final duration = (item['durationSeconds'] as num?)?.toInt() ?? 0;
        if (id.length != 11 || candidate.isEmpty ||
            (duration > 0 && (duration < 30 || duration > 600)) ||
            RegExp(r'\b(live|concert|karaoke|cover|remix|nightcore|slowed|reverb|reaction|compilation|fan.?made|lyric video|visualizer|official music video|music video)\b',
                caseSensitive: false).hasMatch(rawTitle)) {
          order++;
          continue;
        }
        final foundWords = candidate.split(RegExp(r'\s+'))
            .where((word) => word.length > 1).toSet();
        final titleRatio = wantedWords.isEmpty ? 0.0
            : wantedWords.intersection(foundWords).length / wantedWords.length;
        final artistMatches = artistWords.where((word) =>
            candidate.split(RegExp(r'\s+')).contains(word) ||
            uploader.split(RegExp(r'\s+')).contains(word)).length;
        // Reject loose matches: every meaningful artist token and at least
        // 75% of the title words must match the candidate.
        if (titleRatio < 0.75 ||
            (artistWords.isNotEmpty && artistMatches < artistWords.length)) {
          order++;
          continue;
        }
        final officialAudio = RegExp(r'\b(official audio|audio oficial|official song|áudio oficial)\b',
            caseSensitive: false).hasMatch(rawTitle);
        final topicChannel = uploader.contains(' - topic') || uploader.endsWith('topic');
        final officialChannel = RegExp(r'\b(official|vevo)\b',
            caseSensitive: false).hasMatch(rawUploader);
        var score = (titleRatio * 70).round() + artistMatches * 8;
        if (officialAudio) score += 65;
        if (RegExp(r'\blyrics?\b', caseSensitive: false).hasMatch(rawTitle)) score += 35;
        if (topicChannel) score += 45;
        if (officialChannel) score += 25;
        if (artistWords.isNotEmpty && artistMatches == artistWords.length) score += 18;
        final previous = ranked[id];
        if (previous == null || score > previous.key) {
          ranked[id] = MapEntry(score, order);
        }
        order++;
      }
      final ordered = ranked.entries.toList()
        ..sort((a, b) {
          final byScore = b.value.key.compareTo(a.value.key);
          return byScore != 0 ? byScore : a.value.value.compareTo(b.value.value);
        });
      return ordered.take(8).map((entry) => entry.key).toList();
    }

    var matches = rankResults();
    if (matches.isEmpty) {
      results.clear();
      for (final query in queries) {
        await searchNewPipe(query);
        if (results.isNotEmpty) break;
      }
      matches = rankResults();
    }

    if (matches.isNotEmpty) _audioIdCache[cacheKey] = matches;
    return matches;
  }

  Future<List<String>> _findMatchingVideoIds(KMTrack track, {bool broadSearch = true}) async {
    final artist = _cleanQuery(track.artist);
    final title = _cleanQuery(track.title);
    if (artist.isEmpty || title.isEmpty) return <String>[];

    Future<List<yt.Video>> searchQuery(String query) async {
      try {
        final results = await _yt.search.search(query)
            .timeout(const Duration(seconds: 8));
        return results.take(20).toList();
      } catch (_) {
        return <yt.Video>[];
      }
    }

    final allQueries = [
      '$artist $title official music video',
      '$artist $title official video',
      '$artist $title music video',
      '$artist $title',
    ];
    final queries = broadSearch ? allQueries : allQueries.take(2).toList();
    final resultSets = <List<yt.Video>>[];
    for (final query in queries) {
      final found = await searchQuery(query);
      resultSets.add(found);
      if (found.isNotEmpty) break;
    }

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
    final matches = candidates.take(8).map((entry) => entry.key).toList();
    if (matches.isNotEmpty) return matches;
    return _findMatchingVideoIdsWithNewPipe(track, broadSearch: broadSearch);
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
        .timeout(const Duration(seconds: 12));

    // Keep every fallback within the requested quality ceiling (1080p).
    final hlsStreams = manifest.streams
        .whereType<yt.HlsMuxedStreamInfo>()
        .where((stream) =>
            stream.videoQuality.index <= maxQuality.index)
        .toList();
    final bestHls = hlsStreams.isEmpty
        ? null
        : hlsStreams.reduce((a, b) =>
            a.videoQuality.index >= b.videoQuality.index ? a : b);
    if (bestHls != null) return bestHls.url.toString();

    final muxed = manifest.muxed
        .where((stream) =>
            stream.videoQuality.index <= maxQuality.index)
        .toList();
    final bestMuxed = muxed.isEmpty
        ? null
        : muxed.reduce((a, b) =>
            a.videoQuality.index >= b.videoQuality.index ? a : b);
    return bestMuxed?.url.toString();
  }

  Future<String?> _resolveStreamUrlInternal(KMTrack t,
      {bool forceRefresh = false,
      yt.VideoQuality maxQuality = yt.VideoQuality.high720}) async {
    var vid = t.youtubeVideoId;
    final queryKey =
        '${t.title.toLowerCase().trim()}__${t.artist.toLowerCase().trim()}';
    if (forceRefresh && t.youtubeVideoId != null) {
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

    // Primeira tentativa: youtube_explode_dart. O NewPipe fica como reserva.
    try {
      final url = await _resolveYoutubeExplodeStreamUrl(
        vid,
        maxQuality: maxQuality,
      ).timeout(const Duration(seconds: 12));
      if (url != null && url.startsWith('http')) {
        _streamCache[vid] = url;
        _streamCacheAt[vid] = DateTime.now();
        return url;
      }
    } catch (_) {}

    // Reserva de compatibilidade: NewPipe Extractor.
    try {
      final maxHeight = maxQuality == yt.VideoQuality.medium480 ? 480 : 4320;
      final extracted = await _newPipeChannel.invokeMapMethod<String, dynamic>(
        'extractYouTubeStream',
        {
          'videoId': vid,
          'maxHeight': maxHeight,
          'preferHls': false,
        },
      ).timeout(const Duration(seconds: 9));
      final newPipeUrl = (extracted?['url'] ?? '').toString().trim();
      if (newPipeUrl.startsWith('https://') || newPipeUrl.startsWith('http://')) {
        _streamCache[vid] = newPipeUrl;
        _streamCacheAt[vid] = DateTime.now();
        return newPipeUrl;
      }
    } catch (_) {}

    _streamCache.remove(vid);
    _streamCacheAt.remove(vid);
    return null;
  }


  void _startNativeStatePolling() {
    _nativeStateTimer?.cancel();
    _nativeStateTimer = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      if (!mounted || _nativePollingInFlight) return;
      _nativePollingInFlight = true;
      try {
        final s = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState')
            .timeout(const Duration(seconds: 2));
        if (s == null || !mounted) return;
        final now = DateTime.now();
        final ready = s['ready'] == true;
        final buffering = s['buffering'] == true;
        final wantsPlayback = s['playWhenReady'] == true;
        final playing = s['playing'] == true;
        final positionMs = (s['positionMs'] as num?)?.toDouble() ?? 0;
        final durationMs = (s['durationMs'] as num?)?.toDouble() ?? 0;
        final nativeError = (s['error'] ?? '').toString().trim();

        if (_nativeLastObservedPositionMs < 0 ||
            positionMs > _nativeLastObservedPositionMs + 350) {
          _nativeLastProgressAt = now;
          _nativeLastObservedPositionMs = positionMs;
          _nativeLastGoodPositionMs = positionMs;
          if (playing) {
            _nativeRecoveryAttempts = 0;
            _nativeErrorSince = null;
          }
        } else if (positionMs < _nativeLastObservedPositionMs - 1500) {
          // A seek or a new media item resets the progress watchdog.
          _nativeLastProgressAt = now;
          _nativeLastObservedPositionMs = positionMs;
          _nativeLastGoodPositionMs = positionMs;
        }

        // Evitar reconstruir toda a interface duas vezes por segundo. O
        // estado continua a ser consultado frequentemente, mas só redesenha
        // quando muda um estado real ou a posição avançou ~0,8 segundos.
        final visibleStateChanged = ready != _nativeReady ||
            playing != _nativePlaying ||
            buffering != _nativeBuffering ||
            (positionMs - _nativePositionMs).abs() >= 800 ||
            (durationMs - _nativeDurationMs).abs() >= 500;
        if (visibleStateChanged) {
          setState(() {
            _nativeReady = ready;
            _nativePlaying = playing;
            _nativeBuffering = buffering;
            _nativePositionMs = positionMs;
            _nativeDurationMs = durationMs;
            if (ready) _loadingPlayer = false;
          });
        }

        if (ready && durationMs > 0 &&
            durationMs - positionMs <= 60000 &&
            !_nextPrefetchNearEndTriggered) {
          _nextPrefetchNearEndTriggered = true;
          if (_qIdx >= 0 && _qIdx + 1 < _queue.length) {
            _prefetchNext(_queue, _qIdx);
          } else if (_cur != null &&
              !_relatedQueuePreparing && !_relatedQueuePrepared) {
            // Prefetch a fresh batch before any final queue item ends,
            // including queues that already contain a single related track.
            unawaited(_continueWithRelated(_cur!, _playSeq, startPlayback: false));
          }
        }

        if (nativeError.isNotEmpty) {
          _nativeErrorSince ??= now;
        } else {
          _nativeErrorSince = null;
        }
        if (!buffering || !wantsPlayback) {
          _nativeBufferingSince = null;
        } else {
          _nativeBufferingSince ??= now;
        }

        // Detecta três tipos de falha: erro fatal do ExoPlayer, buffering
        // prolongado ou player READY que deixou de avançar apesar de continuar
        // com playWhenReady=true. Pausa voluntária nunca dispara recuperação.
        final bufferingStalled = wantsPlayback &&
            _nativeBufferingSince != null &&
            now.difference(_nativeBufferingSince!) >= const Duration(seconds: 8);
        final playbackStalled = wantsPlayback && ready && durationMs > 0 &&
            _nativeLastProgressAt != null &&
            now.difference(_nativeLastProgressAt!) >= const Duration(seconds: 15);
        final fatalError = wantsPlayback && nativeError.isNotEmpty &&
            _nativeErrorSince != null &&
            now.difference(_nativeErrorSince!) >= const Duration(seconds: 2);
        final shouldRecover = _cur != null && wantsPlayback &&
            (bufferingStalled || playbackStalled || fatalError) &&
            !_nativeBufferRecoveryRunning;

        if (shouldRecover) {
          final lastRecovery = _nativeLastRecoveryAt;
          final retryExponent = _nativeRecoveryAttempts.clamp(0, 2).toInt();
          final backoffSeconds = math.min(30, 5 * (1 << retryExponent)).toInt();
          final cooldownPassed = lastRecovery == null ||
              now.difference(lastRecovery) >= Duration(seconds: backoffSeconds);
          if (cooldownPassed) {
            final track = _cur!;
            final seq = _playSeq;
            _nativeBufferRecoveryRunning = true;
            _nativeRecoveryAttempts++;
            unawaited(_recoverNativeBuffer(track, seq, positionMs.round()));
          }
        }

        if (s['ended'] == true && !_advancingOnEnd && _qIdx >= 0) {
          if (_qIdx + 1 < _queue.length) {
            _advancingOnEnd = true;
            final q = _queue; final next = _qIdx + 1; final title = _qTitle;
            scheduleMicrotask(() { if (mounted) _playAt(q, next, title: title); });
          } else if (_cur != null && !_relatedQueuePreparing) {
            _advancingOnEnd = true;
            // Refill at every queue end, including short related queues.
            _relatedQueuePrepared = false;
            final endedTrack = _cur!;
            final seq = _playSeq;
            scheduleMicrotask(() => _continueWithRelated(endedTrack, seq));
          }
        }
      } catch (_) {
        // Uma falha isolada na consulta de estado não deve parar o ticker.
      } finally {
        _nativePollingInFlight = false;
      }
    });
  }

  Future<void> _continueWithRelated(KMTrack track, int seq,
      {bool startPlayback = true}) async {
    if (!mounted || seq != _playSeq || _cur?.favKey != track.favKey ||
        _relatedQueuePreparing || _relatedQueuePrepared) return;
    _relatedQueuePreparing = true;
    try {
      final artist = track.artist.trim();
      final queries = <String>[
        if (artist.isNotEmpty) '$artist songs',
        if (artist.isNotEmpty) '$artist similar artists music',
        if (artist.isNotEmpty) '${track.title} ${track.artist} similar songs',
      ];
      final seen = <String>{for (final queued in _queue) queued.favKey};
      seen.add(track.favKey);
      final related = <KMTrack>[];
      for (final query in queries) {
        final matches = await _searchYtMusicTracks(query, limit: 18, strictSearch: false);
        if (!mounted || seq != _playSeq) return;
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
        _relatedQueuePrepared = false;
        if (startPlayback) {
          // Replay the current item without discarding the listening history.
          await _playAt(_queue, _qIdx, title: 'A continuar música');
        } else {
          try {
            final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
            if (mounted && seq == _playSeq && state?['ended'] == true) {
              await _playAt(_queue, _qIdx, title: 'A continuar música');
            }
          } catch (_) {}
        }
        return;
      }
      // Preserve the existing queue and append fresh related tracks. The
      // current song stays highlighted at its actual position in the list.
      final nextQueue = <KMTrack>[..._queue, ...ordered];
      final nextIndex = _qIdx + 1;
      setState(() {
        _queue = nextQueue;
        _relatedQueuePrepared = true;
      });
      _prefetchNext(nextQueue, _qIdx);
      if (startPlayback) {
        await _playAt(nextQueue, nextIndex, title: 'A seguir · $artist');
      } else {
        try {
          final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
          if (mounted && seq == _playSeq && state?['ended'] == true) {
            await _playAt(nextQueue, nextIndex, title: 'A seguir · $artist');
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
      // _playAt changes _playSeq when a related track is started. Always
      // release this preparation lock, otherwise a short queue can never
      // request another batch of related songs after the next track ends.
      _relatedQueuePreparing = false;
    }
  }

  Future<void> _recoverNativeBuffer(KMTrack track, int seq, int resumeAtMs) async {
    final videoId = (track.youtubeVideoId ?? '').trim();
    final safeResumeAtMs = math.max(resumeAtMs, _nativeLastGoodPositionMs.round()).toInt();
    try {
      // Os URLs assinados podem expirar durante a reprodução. Forçar nova
      // extração e retomar perto da posição anterior, sem trocar de faixa.
      if (!mounted || seq != _playSeq) return;

      var recovered = false;
      if (_musicVideoMode && videoId.length == 11) {
        _musicVideoStreamCache.remove(videoId);
        _musicVideoStreamCacheAt.remove(videoId);
        final streams = await _resolveMusicVideoStreams(videoId, forceRefresh: true);
        final videoUrl = (streams?['videoUrl'] ?? '').toString().trim();
        final audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
        if (videoUrl.startsWith('http') && mounted && seq == _playSeq) {
          await _newPipeChannel.invokeMethod('playNative', {
            'videoUrl': videoUrl,
            'audioUrl': audioUrl,
            'videoMimeType': (streams?['videoMimeType'] ?? '').toString(),
            'audioMimeType': (streams?['audioMimeType'] ?? '').toString(),
            'startPositionMs': safeResumeAtMs,
            'playWhenReady': true,
          }).timeout(const Duration(seconds: 12));
          recovered = await _waitForNativeReady(seq);
          // A READY state alone is not enough for video: after a network
          // recovery ExoPlayer can be ready while the surface is still black.
          // Require a rendered frame, valid dimensions and advancing position
          // before keeping video mode; otherwise continue to the audio fallback.
          if (recovered) {
            recovered = await _waitForNativeVideoFrame(seq);
          }
          if (recovered && mounted && seq == _playSeq) {
            final width = (streams?['width'] as num?)?.toDouble() ?? 16;
            final height = (streams?['height'] as num?)?.toDouble() ?? 9;
            setState(() {
              _musicVideoMode = true;
              _musicVideoAspectRatio = height > 0 ? (width / height).clamp(0.5, 2.5).toDouble() : 16 / 9;
              _loadingPlayer = false;
            });
          }
        }
      }

      if (!recovered && videoId.length == 11 && mounted && seq == _playSeq) {
        // Invalidar o áudio antigo antes de pedir um URL novo ao extractor.
        _nativeAudioCache.remove(videoId);
        _streamCache.remove(videoId);
        _streamCacheAt.remove(videoId);
        recovered = await _startAudioOnly(videoId, seq,
            startPositionMs: safeResumeAtMs, playWhenReady: true,
            preservePlaybackOnFailure: true);
        if (recovered && mounted && seq == _playSeq) {
          setState(() {
            _musicVideoMode = false;
            _loadingPlayer = false;
          });
        }
      }

      if (!recovered && mounted && seq == _playSeq) {
        // Depois de uma tentativa falhada, procurar outra versão compatível
        // da mesma música em vez de deixar o leitor permanentemente parado.
        final queryKey = '${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}';
        _idCache.remove(queryKey);
        _audioIdCache.remove(queryKey);
        var alternatives = await _findMatchingAudioIds(track)
            .timeout(const Duration(seconds: 14), onTimeout: () => <String>[]);
        if (alternatives.isEmpty) {
          alternatives = await _findMatchingVideoIds(track, broadSearch: true)
              .timeout(const Duration(seconds: 12), onTimeout: () => <String>[]);
        }
        for (final alternativeId in alternatives.take(5)) {
          if (!mounted || seq != _playSeq || alternativeId == videoId) continue;
          _nativeAudioCache.remove(alternativeId);
          if (await _startAudioOnly(alternativeId, seq,
              startPositionMs: safeResumeAtMs, playWhenReady: true,
              preservePlaybackOnFailure: true)) {
            track.youtubeVideoId = alternativeId;
            _idCache[queryKey] = alternativeId;
            _audioIdCache[queryKey] = <String>[alternativeId];
            recovered = true;
            if (mounted && seq == _playSeq) {
              setState(() {
                _musicVideoMode = false;
                _loadingPlayer = false;
              });
            }
            break;
          }
        }
      }

      if (!recovered && mounted && seq == _playSeq) {
        setState(() => _loadingPlayer = false);
      }
    } catch (_) {
      if (mounted && seq == _playSeq) setState(() => _loadingPlayer = false);
    } finally {
      _nativeBufferRecoveryRunning = false;
      _nativeBufferingSince = null;
      _nativeLastProgressAt = DateTime.now();
      _nativeLastObservedPositionMs = -1;
      _nativeLastRecoveryAt = DateTime.now();
    }
  }

  Map<String, String> _headersFrom(dynamic raw) {
    if (raw is! Map) return <String, String>{};
    return raw.map((key, value) => MapEntry(key.toString(), value.toString()));
  }

  Future<bool> _startAudioOnly(
    String videoId,
    int seq, {
    int startPositionMs = 0,
    bool playWhenReady = true,
    bool preservePlaybackOnFailure = false,
  }) async {
    // Se a extração da próxima faixa ainda estiver em curso, aguardar
    // esse resultado em vez de iniciar uma segunda extração em paralelo.
    final cached = _nativeAudioCache.remove(videoId);
    final prefetched = cached ?? await _nativeAudioPrefetchJobs[videoId];
    // O job também guarda o resultado na cache; removê-lo aqui evita
    // reutilizar um URL de áudio já consumido numa reprodução futura.
    if (cached == null && prefetched != null) {
      _nativeAudioCache.remove(videoId);
    }
    var audioUrl = (prefetched?['audioUrl'] ?? '').toString().trim();
    var audioMimeType = (prefetched?['audioMimeType'] ?? '').toString();
    var audioHeaders = _headersFrom(prefetched?['headers']);
    var newPipeSource = audioUrl.startsWith('http');

    if (!audioUrl.startsWith('http')) {
      try {
        final streams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
          'extractYouTubeAudio', {'videoId': videoId},
        ).timeout(const Duration(seconds: 14));
        audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
        audioMimeType = (streams?['audioMimeType'] ?? '').toString();
        audioHeaders = _headersFrom(streams?['headers']);
        newPipeSource = audioUrl.startsWith('http');
      } catch (_) {
        audioUrl = '';
      }
    }

    Future<bool> tryAudioUrl(String url, String mimeType,
        {Map<String, String> headers = const <String, String>{}}) async {
      if (!url.startsWith('http') || !mounted || seq != _playSeq) return false;
      try {
        await _newPipeChannel.invokeMethod('playAudioNative', {
          'audioUrl': url,
          'audioMimeType': mimeType,
          'headers': headers,
          'useYoutubeHeaders': true,
          'startPositionMs': startPositionMs,
          'playWhenReady': playWhenReady,
        }).timeout(const Duration(seconds: 8));
        if (!mounted || seq != _playSeq) return false;
        return await _waitForNativeReady(seq);
      } catch (_) {
        return false;
      }
    }

    if (await tryAudioUrl(audioUrl, audioMimeType, headers: audioHeaders)) {
      _currentAudioStream = {
        'audioUrl': audioUrl,
        'audioMimeType': audioMimeType,
        'headers': audioHeaders,
      };
      _musicVideoMode = false;
      _startNativeStatePolling();
      return true;
    }

    // Se o URL do NewPipe foi obtido mas não iniciou, libertar o leitor nativo
    // antes de tentar a segunda fonte para a mesma música.
    if (newPipeSource && !preservePlaybackOnFailure) {
      try {
        await _newPipeChannel.invokeMethod('stopNative');
      } catch (_) {}
    }

    // Fallback: procurar streams exclusivamente de áudio com youtube_explode_dart.
    // Tenta até três qualidades, começando pela mais alta, caso uma falhe.
    try {
      final manifest = await _yt.videos.streamsClient
          .getManifest(videoId)
          .timeout(const Duration(seconds: 12));
      final audioStreams = manifest.audioOnly.toList()
        ..sort((a, b) => a.bitrate.bitsPerSecond.compareTo(b.bitrate.bitsPerSecond));
      for (final stream in audioStreams.reversed.take(3)) {
        if (!mounted || seq != _playSeq) return false;
        final fallbackUrl = stream.url.toString();
        if (await tryAudioUrl(fallbackUrl, '')) {
          _currentAudioStream = {
            'audioUrl': fallbackUrl,
            'audioMimeType': '',
            'headers': <String, String>{},
          };
          _musicVideoMode = false;
          _startNativeStatePolling();
          return true;
        }
        if (!preservePlaybackOnFailure) {
          try {
            await _newPipeChannel.invokeMethod('stopNative');
          } catch (_) {}
        }
      }
    } catch (_) {}

    return false;
  }

  Future<bool> _waitForNativeVideoFrame(int seq) async {
    final deadline = DateTime.now().add(const Duration(seconds: 12));
    double? firstPosition;
    while (DateTime.now().isBefore(deadline)) {
      if (!mounted || seq != _playSeq) return false;
      final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState')
          .timeout(const Duration(milliseconds: 900));
      if (state == null) return false;
      final width = (state['videoWidth'] as num?)?.toInt() ?? 0;
      final height = (state['videoHeight'] as num?)?.toInt() ?? 0;
      final position = (state['positionMs'] as num?)?.toDouble() ?? 0;
      firstPosition ??= position;
      final hasFrame = state['renderedFirstFrame'] == true;
      final intentionallyPaused = state['playWhenReady'] != true;
      if (state['ready'] == true && hasFrame && width > 0 && height > 0 &&
          (position > firstPosition + 250 || intentionallyPaused)) return true;
      if ((state['error'] ?? '').toString().trim().isNotEmpty) return false;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  Future<bool> _waitForNativeReady(int seq) async {
    // Use one real deadline. The old 40 x 1.5s RPC loop could leave the UI
    // spinning for over a minute before it ever reached another source.
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    DateTime? firstNativeErrorAt;
    while (DateTime.now().isBefore(deadline)) {
      if (!mounted || seq != _playSeq) return false;
      final state = await _newPipeChannel
          .invokeMapMethod<String, dynamic>('nativeState')
          .timeout(const Duration(milliseconds: 900));
      // ExoPlayer pode reportar uma falha transitória enquanto troca o
      // item; não interromper o arranque antes de READY nem iniciar fallback
      // em paralelo com uma transmissão que ainda está a preparar.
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
      final nativeError = (state?['error'] ?? '').toString();
      if (nativeError.isNotEmpty) {
        firstNativeErrorAt ??= DateTime.now();
        // Dar uma janela curta para READY: algumas fontes reportam erro
        // transitório durante a substituição, mas começam logo a transmitir.
        if (DateTime.now().difference(firstNativeErrorAt) >
            const Duration(seconds: 4)) return false;
      } else {
        firstNativeErrorAt = null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  Future<Map<String, dynamic>?> _resolveMusicVideoStreams(String videoId,
      {bool forceRefresh = false}) async {
    if (videoId.length != 11) return null;
    if (forceRefresh) {
      _musicVideoStreamCache.remove(videoId);
      _musicVideoStreamCacheAt.remove(videoId);
    }
    final cached = forceRefresh ? null : _musicVideoStreamCache[videoId];
    final cachedAt = _musicVideoStreamCacheAt[videoId];
    if (cached != null && cachedAt != null &&
        DateTime.now().difference(cachedAt) < const Duration(minutes: 12)) {
      return cached;
    }
    final pending = forceRefresh ? null : _musicVideoStreamJobs[videoId];
    if (pending != null) return pending;
    final job = () async {
      try {
        final streams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
          'extractYouTubeStreams',
          {'videoId': videoId, 'maxHeight': 1080},
        ).timeout(const Duration(seconds: 12));
        final videoUrl = (streams?['videoUrl'] ?? '').toString().trim();
        if (!videoUrl.startsWith('http')) return null;
        final result = Map<String, dynamic>.from(streams!);
        _musicVideoStreamCache[videoId] = result;
        _musicVideoStreamCacheAt[videoId] = DateTime.now();
        return result;
      } catch (_) {
        return null;
      } finally {
        _musicVideoStreamJobs.remove(videoId);
      }
    }();
    _musicVideoStreamJobs[videoId] = job;
    return job;
  }

  Future<Map<String, dynamic>?> _prefetchNativeAudio(String videoId) {
    if (videoId.length != 11) return Future.value(null);
    final cached = _nativeAudioCache[videoId];
    if (cached != null) return Future.value(cached);
    final pending = _nativeAudioPrefetchJobs[videoId];
    if (pending != null) return pending;

    final job = () async {
      try {
        final streams = await _newPipeChannel.invokeMapMethod<String, dynamic>(
          'extractYouTubeAudio',
          {'videoId': videoId},
        ).timeout(const Duration(seconds: 14));
        final audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
        if (!audioUrl.startsWith('http')) return null;
        final result = <String, dynamic>{
          'audioUrl': audioUrl,
          'audioMimeType': (streams?['audioMimeType'] ?? '').toString(),
          'headers': _headersFrom(streams?['headers']),
        };
        _nativeAudioCache[videoId] = result;
        return result;
      } catch (_) {
        return null;
      } finally {
        _nativeAudioPrefetchJobs.remove(videoId);
      }
    }();
    _nativeAudioPrefetchJobs[videoId] = job;
    return job;
  }

  Future<void> _toggleMusicVideo() async {
    final track = _cur;
    if (track == null) return;
    final seq = _playSeq;
    Map<String, dynamic>? currentState;
    try {
      currentState = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
    } catch (_) {}
    if (!mounted || seq != _playSeq) return;
    var resumeAt = (currentState?['positionMs'] as num?)?.toInt() ??
        _nativePositionMs.round();
    var wasPlaying = (currentState?['playWhenReady'] as bool?) ?? _nativePlaying;

    Future<void> refreshAudioState() async {
      try {
        final state = await _newPipeChannel.invokeMapMethod<String, dynamic>('nativeState');
        final p = (state?['positionMs'] as num?)?.toInt();
        if (p != null) resumeAt = p;
        final playing = state?['playWhenReady'];
        if (playing is bool) wasPlaying = playing;
      } catch (_) {}
    }

    if (_musicVideoMode) {
      final audio = _currentAudioStream;
      if (audio == null) return;
      setState(() => _loadingPlayer = true);
      try {
        await _newPipeChannel.invokeMethod('playAudioNative', {
          'audioUrl': audio['audioUrl'],
          'audioMimeType': audio['audioMimeType'] ?? '',
          'headers': audio['headers'] ?? const <String, String>{},
          'useYoutubeHeaders': true,
          'startPositionMs': resumeAt,
          'playWhenReady': wasPlaying,
        }).timeout(const Duration(seconds: 10));
        if (!mounted || seq != _playSeq) return;
        setState(() { _musicVideoMode = false; _loadingPlayer = false; });
        await _waitForNativeReady(seq);
      } catch (_) {
        if (mounted && seq == _playSeq) setState(() => _loadingPlayer = false);
      }
      return;
    }

    setState(() => _loadingPlayer = true);
    var videoReplacedAudio = false;
    Future<void> restoreAudio() async {
      if (!videoReplacedAudio) return;
      await refreshAudioState();
      final audio = _currentAudioStream;
      if (audio != null) {
        try {
          await _newPipeChannel.invokeMethod('playAudioNative', {
            'audioUrl': audio['audioUrl'],
            'audioMimeType': audio['audioMimeType'] ?? '',
            'headers': audio['headers'] ?? const <String, String>{},
            'useYoutubeHeaders': true,
            'startPositionMs': resumeAt,
            'playWhenReady': wasPlaying,
          }).timeout(const Duration(seconds: 10));
          await _waitForNativeReady(seq);
        } catch (_) {}
      }
      videoReplacedAudio = false;
    }

    Future<bool> startVideoStreams(String videoUrl, {
      String audioUrl = '',
      String videoMimeType = '',
      String audioMimeType = '',
      double aspectRatio = 16 / 9,
    }) async {
      if (!videoUrl.startsWith('http') || !mounted || seq != _playSeq) return false;
      await refreshAudioState();
      try {
        await _newPipeChannel.invokeMethod('playNative', {
          'videoUrl': videoUrl,
          'audioUrl': audioUrl,
          'videoMimeType': videoMimeType,
          'audioMimeType': audioMimeType,
          'startPositionMs': resumeAt,
          'playWhenReady': wasPlaying,
        }).timeout(const Duration(seconds: 12));
        videoReplacedAudio = true;
        final ready = await _waitForNativeReady(seq);
        if (!ready || !mounted || seq != _playSeq) return false;
        final frameReady = await _waitForNativeVideoFrame(seq);
        if (!frameReady || !mounted || seq != _playSeq) return false;
        setState(() {
          _musicVideoMode = true;
          _musicVideoAspectRatio = aspectRatio.isFinite && aspectRatio > 0
              ? aspectRatio.clamp(0.5, 2.5).toDouble() : 16 / 9;
          _loadingPlayer = false;
          _playerControlsVisible = true;
        });
        _schedulePlayerControlsHide();
        videoReplacedAudio = false;
        return true;
      } catch (_) {
        return false;
      }
    }

    try {
      Future<bool> tryVideoId(String videoId) async {
        if (videoId.length != 11 || !mounted || seq != _playSeq) return false;

        // Uma única extração NewPipe obtém o melhor formato disponível:
        // muxed quando existe ou vídeo+áudio separados, preferindo 1080p/720p.
        // Evita pedir duas vezes StreamInfo para o mesmo vídeo.
        try {
          final streams = await _resolveMusicVideoStreams(videoId);
          final videoUrl = (streams?['videoUrl'] ?? '').toString().trim();
          final audioUrl = (streams?['audioUrl'] ?? '').toString().trim();
          if (videoUrl.startsWith('http') &&
              await startVideoStreams(
                videoUrl,
                audioUrl: audioUrl,
                videoMimeType: (streams?['videoMimeType'] ?? '').toString(),
                audioMimeType: (streams?['audioMimeType'] ?? '').toString(),
                aspectRatio: ((streams?['width'] as num?)?.toDouble() ?? 16) /
                    (((streams?['height'] as num?)?.toDouble() ?? 9).clamp(1, 10000)),
              )) return true;
        } catch (_) {}

        if (!mounted || seq != _playSeq) return false;

        // Último recurso de compatibilidade; NewPipe já tentou a maior resolução.
        try {
          final url = await _resolveYoutubeExplodeStreamUrl(
            videoId,
            maxQuality: yt.VideoQuality.high1080,
          ).timeout(const Duration(seconds: 18));
          if (url != null && url.startsWith('http') &&
              await startVideoStreams(url)) return true;
        } catch (_) {}
        return false;
      }

      // Prefer the artist's official music video; do not reuse the audio ID.
      final officialId = await _findOfficialArtistVideoId(track)
          .timeout(const Duration(seconds: 22), onTimeout: () => null);
      if (!mounted || seq != _playSeq) return;
      if (officialId != null && await tryVideoId(officialId)) return;

      // If no official clip exists, try a strict matching music-video result.
      // Audio-only, lyric, fan-made and unrelated uploads are excluded.
      final fallbackId = await _findFallbackMusicVideoId(track)
          .timeout(const Duration(seconds: 22), onTimeout: () => null);
      if (!mounted || seq != _playSeq) return;
      if (fallbackId != null && await tryVideoId(fallbackId)) return;

      throw StateError('Não foi encontrado um videoclipe oficial ou uma alternativa compatível.');
    } catch (_) {
      await restoreAudio();
      if (mounted && seq == _playSeq) {
        setState(() {
          _musicVideoMode = false;
          _loadingPlayer = false;
          _playerControlsVisible = false;
        });
        _playerControlsHideTimer?.cancel();
        // Falhas de vídeo ao alternar de modo são silenciosas; o áudio
        // é restaurado sem interromper a experiência.
      }
    }
  }

  void _handleMusicMediaTap() {
    // Tocar na capa/vídeo não altera o modo nem abre outro ecrã.
    _revealPlayerControls(focusPlay: true);
  }

  Widget _musicVideoControlsOverlay(
    BuildContext overlayContext, {
    bool fullscreen = false,
  }) {
    // Na Android TV, todos os controlos ficam na barra fixa por baixo do
    // vídeo. Não mostramos uma segunda camada por cima da imagem nem
    // obrigamos o utilizador a abrir o ecrã completo.
    final overlaySize = MediaQuery.sizeOf(overlayContext);
    final overlayOrientation = MediaQuery.orientationOf(overlayContext);
    final wideScreen = _isTvDevice ||
        (overlaySize.width >= 700 && overlaySize.width > overlaySize.height);
    // Em ecrã completo horizontal, os controlos ficam disponíveis por toque,
    // mas começam ocultos e desaparecem novamente durante a reprodução.
    if (wideScreen && !fullscreen) {
      return const SizedBox.shrink();
    }
    final duration = _nativeDurationMs > 0 ? _nativeDurationMs : 1.0;
    final position = (_dragging ? _dragMs : _nativePositionMs)
        .clamp(0.0, duration);
    final compact = !fullscreen;
    return ExcludeFocus(
      excluding: !_playerControlsVisible,
      child: IgnorePointer(
        ignoring: !_playerControlsVisible,
        child: AnimatedOpacity(
        opacity: _playerControlsVisible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.58),
                    Colors.transparent,
                    Colors.transparent,
                    Colors.black.withOpacity(0.78),
                  ],
                  stops: const [0, 0.24, 0.52, 1],
                ),
              ),
            ),
            Positioned(
              top: fullscreen ? 22 : 7,
              left: fullscreen ? 28 : 10,
              right: fullscreen ? 28 : 10,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _cur?.title ?? 'KM',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: fullscreen ? 17 : 11,
                        fontWeight: FontWeight.w800,
                        shadows: const [Shadow(color: Colors.black, blurRadius: 8)],
                      ),
                    ),
                  ),
                  if (!_isTvDevice || fullscreen)
                    IconButton(
                      tooltip: fullscreen ? 'Sair do ecrã inteiro' : 'Ecrã inteiro',
                      visualDensity: VisualDensity.compact,
                      constraints: BoxConstraints.tightFor(
                        width: fullscreen ? 48 : 34,
                        height: fullscreen ? 48 : 34,
                      ),
                      padding: EdgeInsets.zero,
                      onPressed: () {
                        if (fullscreen) {
                          Navigator.of(overlayContext).maybePop();
                        } else {
                          unawaited(_openMusicVideoFullscreen());
                        }
                      },
                      icon: Icon(
                        fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                        color: Colors.white,
                        size: fullscreen ? 29 : 21,
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              left: fullscreen ? 30 : 5,
              right: fullscreen ? 30 : 5,
              bottom: fullscreen ? 24 : 5,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Anterior',
                        visualDensity: VisualDensity.compact,
                        constraints: BoxConstraints.tightFor(
                          width: fullscreen ? 54 : 38,
                          height: fullscreen ? 54 : 38,
                        ),
                        onPressed: _qIdx > 0 ? () => _playAt(_queue, _qIdx - 1) : null,
                        icon: Icon(Icons.skip_previous_rounded,
                          color: Colors.white, size: fullscreen ? 34 : 24),
                      ),
                      IconButton(
                        focusNode: fullscreen
                            ? _fullscreenPlayerControlsFocusNode
                            : _playerControlsFocusNode,
                        autofocus: fullscreen && _isTvDevice,
                        tooltip: _nativePlaying ? 'Pausa' : 'Reproduzir',
                        visualDensity: VisualDensity.compact,
                        constraints: BoxConstraints.tightFor(
                          width: fullscreen ? 66 : 48,
                          height: fullscreen ? 66 : 48,
                        ),
                        onPressed: () async {
                          await _musicPauseOrResume();
                          _revealPlayerControls();
                        },
                        icon: Icon(
                          _nativePlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded,
                          color: Colors.white,
                          size: fullscreen ? 56 : 40,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Seguinte',
                        visualDensity: VisualDensity.compact,
                        constraints: BoxConstraints.tightFor(
                          width: fullscreen ? 54 : 38,
                          height: fullscreen ? 54 : 38,
                        ),
                        onPressed: _qIdx < _queue.length - 1
                            ? () => _playAt(_queue, _qIdx + 1) : null,
                        icon: Icon(Icons.skip_next_rounded,
                          color: Colors.white, size: fullscreen ? 34 : 24),
                      ),
                      IconButton(
                        tooltip: 'Mudar para áudio',
                        visualDensity: VisualDensity.compact,
                        constraints: BoxConstraints.tightFor(
                          width: fullscreen ? 54 : 38,
                          height: fullscreen ? 54 : 38,
                        ),
                        onPressed: () async {
                          await _toggleMusicVideo();
                          if (mounted && !_musicVideoMode && _musicVideoFullscreen) {
                            Navigator.of(context).maybePop();
                          }
                        },
                        icon: Icon(Icons.music_note_rounded,
                          color: Colors.white, size: fullscreen ? 28 : 21),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(overlayContext).copyWith(
                      trackHeight: fullscreen ? 3 : 2,
                      thumbShape: RoundSliderThumbShape(
                        enabledThumbRadius: fullscreen ? 5 : 3,
                      ),
                      overlayShape: SliderComponentShape.noOverlay,
                      activeTrackColor: Colors.white,
                      inactiveTrackColor: Colors.white38,
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      min: 0,
                      max: duration,
                      value: position,
                      onChangeStart: (value) => setState(() {
                        _dragging = true;
                        _dragMs = value;
                      }),
                      onChanged: (value) => setState(() {
                        _dragging = true;
                        _dragMs = value;
                      }),
                      onChangeEnd: (value) async {
                        try {
                          await _newPipeChannel.invokeMethod(
                            'seekNative', {'positionMs': value.round()});
                        } catch (_) {
                          // Ocultar falhas momentâneas de seek.
                        }
                        if (mounted) setState(() {
                          _dragging = false;
                          _dragMs = value;
                        });
                        _revealPlayerControls();
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_formatPlayerTime(position),
                          style: TextStyle(color: Colors.white70,
                            fontSize: fullscreen ? 11 : 8)),
                        Text(_formatPlayerTime(duration),
                          style: TextStyle(color: Colors.white70,
                            fontSize: fullscreen ? 11 : 8)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  Future<void> _openMusicVideoFullscreen() async {
    // O leitor musical da Android TV permanece sempre integrado no ecrã
    // dividido; o modo de ecrã completo fica reservado ao telemóvel.
    final size = MediaQuery.sizeOf(context);
    final wideScreen = _isTvDevice || (size.width >= 700 && size.width > size.height);
    if (!mounted || wideScreen || !_musicVideoMode || _musicVideoFullscreen) return;
    final mobile = !_isTvDevice;
    final tv = _isTvDevice;
    setState(() {
      _musicVideoFullscreen = true;
      _playerControlsVisible = true;
    });
    _schedulePlayerControlsHide();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // Só forçar rotação no telemóvel. A TV mantém a orientação nativa.
    if (mobile) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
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
              body: FocusTraversalGroup(
                policy: ReadingOrderTraversalPolicy(),
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) {
                    if (event is! KeyDownEvent) return KeyEventResult.ignored;
                    final key = event.logicalKey;
                    if (key == LogicalKeyboardKey.escape ||
                        key == LogicalKeyboardKey.goBack ||
                        key == LogicalKeyboardKey.browserBack) {
                      Navigator.of(routeContext).maybePop();
                      return KeyEventResult.handled;
                    }
                    if (tv &&
                        (key == LogicalKeyboardKey.arrowUp ||
                         key == LogicalKeyboardKey.arrowDown ||
                         key == LogicalKeyboardKey.arrowLeft ||
                         key == LogicalKeyboardKey.arrowRight)) {
                      final direction = key == LogicalKeyboardKey.arrowUp
                          ? TraversalDirection.up
                          : key == LogicalKeyboardKey.arrowDown
                              ? TraversalDirection.down
                              : key == LogicalKeyboardKey.arrowLeft
                                  ? TraversalDirection.left
                                  : TraversalDirection.right;
                      final moved = FocusManager.instance.primaryFocus
                              ?.focusInDirection(direction) ??
                          false;
                      if (!moved) {
                        if (direction == TraversalDirection.right ||
                            direction == TraversalDirection.down) {
                          FocusScope.of(routeContext).nextFocus();
                        } else {
                          FocusScope.of(routeContext).previousFocus();
                        }
                      }
                      return KeyEventResult.handled;
                    }
                    if (tv &&
                        (key == LogicalKeyboardKey.select ||
                         key == LogicalKeyboardKey.enter ||
                         key == LogicalKeyboardKey.numpadEnter ||
                         key == LogicalKeyboardKey.gameButtonA ||
                         key == LogicalKeyboardKey.space) &&
                        FocusManager.instance.primaryFocus == null) {
                      _fullscreenPlayerControlsFocusNode.requestFocus();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _revealPlayerControls,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const AndroidView(viewType: 'km.exoplayer/player'),
                        _musicVideoControlsOverlay(routeContext, fullscreen: true),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          transitionsBuilder: (_, animation, secondaryAnimation, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
    } finally {
      _playerControlsHideTimer?.cancel();
      if (mounted) {
        setState(() {
          _musicVideoFullscreen = false;
          _playerControlsVisible = false;
        });
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (mobile) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
      }
    }
  }

  Future<void> _musicPauseOrResume() async {
    if (_musicResumeInFlight) return;
    _musicResumeInFlight = true;
    try {
      Map<String, dynamic>? nativeState;
      try {
        nativeState = await _newPipeChannel
            .invokeMapMethod<String, dynamic>('nativeState')
            .timeout(const Duration(seconds: 2));
      } catch (_) {}
      final nativeError = (nativeState?['error'] ?? '').toString().trim();
      final actuallyPlaying = nativeState?['playing'] == true &&
          nativeState?['ended'] != true && nativeError.isEmpty;
      if (actuallyPlaying) {
        await _newPipeChannel.invokeMethod('pauseNative');
        _nativePlaying = false;
      } else {
        _nativeErrorSince = null;
        _nativeBufferingSince = null;
        _nativeLastRecoveryAt = null;
        _nativeLastProgressAt = DateTime.now();
        _nativeLastObservedPositionMs = -1;
        _nativePlaying = false;

        final needsFreshStream = nativeState == null ||
            nativeError.isNotEmpty ||
            nativeState['ready'] != true ||
            nativeState['ended'] == true;
        if (needsFreshStream && _cur != null &&
            _qIdx >= 0 && _qIdx < _queue.length) {
          // A stopped movie session or an expired YouTube URL may have
          // cleared the native item. Resolve the current song again instead
          // of asking ExoPlayer to resume an empty/failed source.
          await _playAt(_queue, _qIdx,
              title: _qTitle.isEmpty ? null : _qTitle);
        } else {
          var resumed = false;
          try {
            await _newPipeChannel.invokeMethod('resumeNative');
            final deadline = DateTime.now().add(const Duration(seconds: 2));
            while (mounted && DateTime.now().isBefore(deadline)) {
              await Future<void>.delayed(const Duration(milliseconds: 180));
              final state = await _newPipeChannel
                  .invokeMapMethod<String, dynamic>('nativeState')
                  .timeout(const Duration(seconds: 1));
              final error = (state?['error'] ?? '').toString().trim();
              if (error.isNotEmpty) break;
              if (state?['playing'] == true) {
                resumed = true;
                break;
              }
              if (state?['ready'] != true && state?['playbackState'] == 1) {
                break;
              }
            }
          } catch (_) {}
          if (!resumed && _cur != null &&
              _qIdx >= 0 && _qIdx < _queue.length) {
            await _playAt(_queue, _qIdx,
                title: _qTitle.isEmpty ? null : _qTitle);
          }
        }
      }
    } finally {
      _musicResumeInFlight = false;
      if (mounted) setState(() {});
    }
  }

  void _prefetchNext(List<KMTrack> list, int idx) {
    // Antecipar pesquisa e URL de stream das duas faixas seguintes.
    if (list.isEmpty) return;
    final upcoming = list.skip(idx + 1).take(1).toList();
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
            final ids = await _findMatchingAudioIds(next)
                .timeout(const Duration(seconds: 14), onTimeout: () => <String>[]);
            if (ids.isNotEmpty) {
              videoId = ids.first;
            } else {
              final fallbackIds = await _findMatchingVideoIds(next, broadSearch: false)
                  .timeout(const Duration(seconds: 8), onTimeout: () => <String>[]);
              if (fallbackIds.isNotEmpty) videoId = fallbackIds.first;
            }
          } catch (_) {}
        }
        if (videoId == null || videoId.isEmpty) continue;
        next.youtubeVideoId = videoId;
        _idCache[key] = videoId;
        unawaited(_savePlaybackCache());

        // Pré-carregar a mesma fonte de áudio em todos os dispositivos.
        // Limitar a preparação a uma faixa seguinte evita concorrência de rede
        // e deixa CPU/memória disponíveis para a música atual.
        if (!_nativeAudioCache.containsKey(videoId) &&
            !_nativeAudioPrefetchJobs.containsKey(videoId)) {
          unawaited(_prefetchNativeAudio(videoId));
        }
      }
    }());
  }

  Future<void> _shuffleRelatedTracks() async {
    if (_cur == null || _qIdx < 0 || _qIdx >= _queue.length) return;

    if (_queueShuffled && _originalQueue != null) {
      final restored = List<KMTrack>.from(_originalQueue!);
      final restoredIndex = restored.indexWhere((t) => t.favKey == _cur?.favKey);
      if (restoredIndex < 0) return;
      setState(() {
        _queue = restored;
        _qIdx = restoredIndex;
        _queueShuffled = false;
        _originalQueue = null;
      });
      _prefetchNext(_queue, _qIdx);
      _scrollRelatedToCurrent();
      return;
    }

    // Se ainda não há recomendações suficientes, tenta carregá-las antes
    // de misturar. A música atual nunca é substituída nem reiniciada.
    if (_queue.length < 3 && !_relatedQueuePrepared && !_relatedQueuePreparing) {
      await _continueWithRelated(_cur!, _playSeq, startPlayback: false);
      if (!mounted || _cur == null || _qIdx < 0 || _qIdx >= _queue.length) return;
    }

    final current = _cur!;
    final original = List<KMTrack>.from(_queue);
    final remaining = <KMTrack>[
      for (var i = 0; i < _queue.length; i++)
        if (i != _qIdx) _queue[i],
    ];
    if (remaining.length < 2) {
      // Mesmo com apenas uma recomendação, fixa a faixa atual no topo e
      // ativa o estado do botão; quando chegarem mais faixas serão misturadas.
      setState(() {
        _originalQueue = original;
        _queue = [current, ...remaining];
        _qIdx = 0;
        _queueShuffled = true;
      });
      _scrollRelatedToCurrent();
      return;
    }

    final random = math.Random();
    for (var i = remaining.length - 1; i > 0; i--) {
      final j = random.nextInt(i + 1);
      final item = remaining[i];
      remaining[i] = remaining[j];
      remaining[j] = item;
    }
    setState(() {
      _originalQueue = original;
      _queue = [current, ...remaining];
      _qIdx = 0;
      _queueShuffled = true;
    });
    _prefetchNext(_queue, _qIdx);
    _scrollRelatedToCurrent();
  }

  void _scrollRelatedToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _relatedTracksScroll.hasClients) {
        final target = (_qIdx * 62.0).clamp(
          0.0,
          _relatedTracksScroll.position.maxScrollExtent,
        ).toDouble();
        _relatedTracksScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _playAt(List<KMTrack> list, int idx,
      {String? title, KMCollectionItem? collection}) async {
    _lastMiniPlayer = 'music';
    if (idx < 0 || idx >= list.length) return;
    _playbackStartRetryTimer?.cancel();
    _playbackStartRetryTimer = null;
    final automaticRetry = _automaticPlaybackRetry;
    _automaticPlaybackRetry = false;
    if (!automaticRetry) _playbackStartRetryCount = 0;
    final keepShuffle = identical(list, _queue) && _queueShuffled;
    await _tvScreenKey.currentState?.pauseForTab();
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
    _nativeBufferingSince = null;
    _nativeLastProgressAt = DateTime.now();
    _nativeLastRecoveryAt = null;
    _nativeErrorSince = null;
    _nativeLastObservedPositionMs = -1;
    _nativeLastGoodPositionMs = 0;
    _nativeRecoveryAttempts = 0;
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
      _relatedExpanded = false;
      _playerControlsVisible = true;
      _dragMs = 0;
      _lyricsEnabled = _nextLyricsEnabled;
      _musicVideoMode = false;
      _musicVideoFullscreen = false;
      _musicVideoAspectRatio = 16 / 9;
      _currentAudioStream = null;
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
      _relatedTracksScroll.animateTo(0, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
    });

    try {
      final queryKey = '${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}';
      // Primeiro procurar uma publicação de áudio dedicada (Official Audio /
      // Topic). Só quando não existir uma correspondência válida é que se
      // reutiliza a pesquisa antiga, que também encontra videoclipes.
      List<String> ids = await _findMatchingAudioIds(track)
          .timeout(const Duration(seconds: 18), onTimeout: () => <String>[]);
      if (ids.isEmpty) {
        // Never start from a stale ID that may belong to a different song.
        final quickMatches = await _findMatchingVideoIds(track, broadSearch: false)
            .timeout(const Duration(seconds: 7), onTimeout: () => <String>[]);
        for (final id in quickMatches) {
          if (!ids.contains(id)) ids.add(id);
        }
        if (ids.isEmpty) {
          ids = await _findMatchingVideoIds(track, broadSearch: true)
              .timeout(const Duration(seconds: 9), onTimeout: () => <String>[]);
        }
      }
      if (!mounted || seq != _playSeq) return;
      if (ids.isEmpty) {
        throw StateError('Não foi encontrada uma versão de áudio correspondente no YouTube.');
      }
      track.youtubeVideoId = ids.first;
      _idCache[queryKey] = ids.first;
      unawaited(_savePlaybackCache());

      {
        Object? lastError;
        var started = false;
        final candidates = <String>[...ids.take(6)];
        for (final videoId in candidates) {
          if (!mounted || seq != _playSeq) return;
          track.youtubeVideoId = videoId;
          _idCache[queryKey] = videoId;
          try {
            final ok = await _startAudioOnly(videoId, seq);
            if (!ok) {
              throw StateError('Não foi possível iniciar o áudio desta música.');
            }
            if (!mounted || seq != _playSeq) return;
            setState(() {
              _nativeReady = true;
              _loadingPlayer = false;
              _playerControlsVisible = true;
            });
            if (_nextLyricsEnabled) {
              unawaited(_loadSyncedLyrics(track));
            }
            started = true;
            _audioIdCache[queryKey] = <String>[videoId];
            // Cada nova faixa começa em áudio; vídeo exige toque explícito.
            break;
          } catch (error) {
            lastError = error;
            await _newPipeChannel.invokeMethod('stopNative').catchError((_) {});
            _streamCache.remove(videoId);
            _streamCacheAt.remove(videoId);
          }
        }
        if (!started) {
          final broaderIds = await _findMatchingVideoIds(track, broadSearch: true)
              .timeout(const Duration(seconds: 16), onTimeout: () => <String>[]);
          final extraIds = broaderIds.where((id) => !ids.contains(id)).take(8);
          for (final videoId in extraIds) {
            if (!mounted || seq != _playSeq) return;
            track.youtubeVideoId = videoId;
            _idCache[queryKey] = videoId;
            try {
              if (await _startAudioOnly(videoId, seq)) {
                started = true;
                _audioIdCache[queryKey] = <String>[videoId];
                if (_nextLyricsEnabled) {
                  unawaited(_loadSyncedLyrics(track));
                }
                break;
              }
              lastError = StateError('A fonte alternativa não forneceu áudio reproduzível.');
            } catch (error) {
              lastError = error;
            }
          }
        }
        if (!started) {
          throw StateError(lastError?.toString() ??
              'Não foi possível iniciar o áudio desta música nas fontes disponíveis.');
        }
        // Preparar antecipadamente o áudio da próxima faixa para reduzir
        // o intervalo entre músicas; a pesquisa de vídeo fica sob pedido.
        _prefetchNext(_queue, _qIdx);
        // Cada faixa começa sempre em áudio. O vídeo só é extraído quando
        // o utilizador toca explicitamente no controlo Vídeo.
        _playbackStartRetryCount = 0;
        _playbackStartRetryTimer?.cancel();
        unawaited(_savePlaybackCache());
        return;
      }
    } catch (error) {
      if (mounted && seq == _playSeq) {
        setState(() {
          _loadingPlayer = false;
        });
        if (_playbackStartRetryCount == 0) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error is StateError ? error.message : 'A ligação falhou. A KM vai tentar novamente automaticamente.'),
            duration: const Duration(seconds: 4),
          ));
        }
        // Se a primeira extração falhou, renovar a pesquisa e voltar a tentar
        // a mesma faixa, com intervalo crescente até a ligação recuperar.
        _playbackStartRetryCount++;
        final retryExponent = (_playbackStartRetryCount - 1).clamp(0, 3).toInt();
        final retryDelaySeconds = math.min(30, 4 * (1 << retryExponent)).toInt();
        _playbackStartRetryTimer = Timer(Duration(seconds: retryDelaySeconds), () {
          if (!mounted || seq != _playSeq || _cur?.favKey != track.favKey) return;
          track.youtubeVideoId = null;
          _idCache.remove('${track.title.toLowerCase().trim()}__${track.artist.toLowerCase().trim()}');
          _automaticPlaybackRetry = true;
          unawaited(_playAt(list, idx, title: title, collection: collection));
        });
      }
    } finally {
      if (seq == _playSeq && mounted) setState(() => _loadingPlayer = false);
    }
  }

  void _closePlayer() {
    _playbackStartRetryTimer?.cancel();
    _playbackStartRetryTimer = null;
    _automaticPlaybackRetry = false;
    _playbackStartRetryCount = 0;
    _playSeq++;
    _playerControlsHideTimer?.cancel();
    _playerControlsHideTimer = null;
    _miniPlayerControlsHideTimer?.cancel();
    _miniPlayerControlsHideTimer = null;
    _nativeStateTimer?.cancel(); _nativeStateTimer = null;
    unawaited(_newPipeChannel.invokeMethod('stopNative').catchError((_) {}));
    _currentAudioStream = null;
    _musicVideoMode = false;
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
    _playbackStartRetryTimer?.cancel();
    _nativeStateTimer?.cancel();
    unawaited(_newPipeChannel.invokeMethod('stopNative').catchError((_) {}));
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
    _searchArtistResultFocus.dispose();
    _searchTrackResultFocus.dispose();
    _favAlbumFocus.dispose();
    _videoFocusNode.dispose();
    _playerControlsFocusNode.dispose();
    _fullscreenPlayerControlsFocusNode.dispose();
    _backResetTimer?.cancel();
    _scrollCtrl.dispose();
    _relatedTracksScroll.dispose();
    _searchTimer?.cancel();
    _spotlightTimer?.cancel();
    _spotlightController.dispose();
    _yt.close();
    _globalMediaApi.dispose();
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
    final w = tv ? 218.0 : 142.0;
    final art = tv ? 196.0 : 124.0;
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
              cacheExtent: w * 1.25, // Evita manter demasiados cartões/imagens vivos fora do ecrã.
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: items.length,
              itemBuilder: (context, i) {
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
                                      CachedNetworkImage(
                                        imageUrl: it.coverUrl,
                                        fit: BoxFit.cover,
                                        memCacheWidth: (art * MediaQuery.devicePixelRatioOf(context)).round(),
                                        memCacheHeight: (art * MediaQuery.devicePixelRatioOf(context)).round(),
                                        fadeInDuration: const Duration(milliseconds: 120),
                                        fadeOutDuration: const Duration(milliseconds: 80),
                                        filterQuality: FilterQuality.low,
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
                            if ((favAlbum && (it.type == KMCollectionType.album ||
                                    it.type == KMCollectionType.playlist)) ||
                                it.type == KMCollectionType.artist)
                              Positioned(
                                top: 6,
                                right: 6,
                                child: _heart(
                                  it.type == KMCollectionType.artist
                                      ? _isFavArtist(it)
                                      : _isFavAlbum(it),
                                  () => it.type == KMCollectionType.artist
                                      ? _toggleFavArtist(it)
                                      : _toggleFavAlbum(it),
                                  size: 16,
                                ),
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
                                fontSize: tv ? 12.5 : 10.5,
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
                    child: Text('Tocar tudo',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: tv ? 13 : 11.5,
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
              cacheExtent: w * 1.25,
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
                              fontSize: tv ? 14 : 12.5,
                              fontWeight: FontWeight.w700)),
                      Text(t.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Colors.white54, fontSize: tv ? 12.5 : 11)),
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
                              width: tv ? 62 : 46,
                              height: tv ? 62 : 46,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) => Container(
                                  width: tv ? 62 : 46, height: tv ? 62 : 46, color: Colors.white12)),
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
                                    playing: _nativePlaying,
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

  Widget _homeView(bool tv) {
    final hasContent = _portugalTracks.isNotEmpty || _worldTracks.isNotEmpty ||
        _homeBlocks.isNotEmpty || _homeAlbums.isNotEmpty || _newReleaseVideos.isNotEmpty ||
        _portugalArtists.isNotEmpty || _worldArtists.isNotEmpty ||
        _portugalAlbums.isNotEmpty || _worldAlbums.isNotEmpty ||
        _portugalPlaylists.isNotEmpty || _worldPlaylists.isNotEmpty ||
        _newReleaseAlbums.isNotEmpty;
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
                  Text('Música',
                    style: TextStyle(color: Colors.white,
                      fontSize: tv ? 25 : 22, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 4),
                  const Text('Descobre música, álbuns, artistas e playlists',
                    style: TextStyle(color: Colors.white54, fontSize: 11)),
                ],
              )),
              _CardBtn(
                radius: 18,
                onTap: () { unawaited(_fetchCharts()); },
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
        if (_homeAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Álbuns e descobertas YouTube Music', _homeAlbums, albums: true),
        ],
        if (_homeBlocks.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Mixes e playlists para ti',
            _homeBlocks.expand((block) => block.collections).toList()),
        ],
        if (_newReleaseVideos.isNotEmpty) ...[
          const SizedBox(height: 27),
          trackRow('Novidades musicais', _newReleaseVideos, 'Novidades YouTube Music'),
        ],
        if (_portugalAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Álbuns em destaque · Portugal', _portugalAlbums, albums: true),
        ],
        if (_portugalArtists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Artistas portugueses e populares', _portugalArtists, artists: true),
        ],
        if (_portugalPlaylists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Playlists · Portugal', _portugalPlaylists),
        ],
        if (_newReleaseAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Novos álbuns e lançamentos', _newReleaseAlbums, albums: true),
        ],
        if (_worldAlbums.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Álbuns populares no mundo', _worldAlbums, albums: true),
        ],
        if (_worldArtists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Artistas em destaque', _worldArtists, artists: true),
        ],
        if (_worldPlaylists.isNotEmpty) ...[
          const SizedBox(height: 27),
          collectionRow('Playlists para descobrir', _worldPlaylists),
        ],
        if (_worldTracks.isNotEmpty) ...[
          const SizedBox(height: 27),
          trackRow('Êxitos globais · Músicas', _worldTracks, 'Êxitos globais · YouTube Music'),
        ],
        if (_portugalTracks.isNotEmpty) ...[
          const SizedBox(height: 27),
          trackRow('Mais ouvidas · Portugal', _portugalTracks, 'Mais ouvidas · Portugal'),
        ],
        if (!hasContent)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 38),
            child: Center(child: Column(children: [
              const CircularProgressIndicator(color: kBluePrimary),
              const SizedBox(height: 12),
              const Text('A carregar álbuns, artistas e novidades do YouTube Music...',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
              const SizedBox(height: 12),
              TextButton(onPressed: () {
                unawaited(_fetchCharts());               }, child: const Text('Tentar novamente')),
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
                                          Text('YouTube Music · seleção',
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
                Expanded(
                  child: Text('EM DESTAQUE',
                    style: TextStyle(color: Colors.white70, fontSize: tv ? 13 : 11,
                      letterSpacing: 1.8, fontWeight: FontWeight.w900)),
                ),
                Text(playlist.title,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.white54, fontSize: tv ? 13 : 11,
                    fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              // Destaques panorâmicos para ecrãs largos, legíveis à distância.
              // Na Android TV, Destaques usa capas verticais de single (2:3).
              // O telefone mantém o cartão panorâmico original.
              // Na Android TV, manter o formato quadrado e duplicar a dimensão
              // dos destaques (332 × 332), sem alterar o carrossel mobile.
              final cardWidth = tv
                  ? 332.0
                  : (constraints.maxWidth * 0.22).clamp(240.0, 320.0);
              final cardHeight = tv ? 332.0 : cardWidth * 0.68;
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
                                            style: TextStyle(
                                              color: Colors.white70,
                                              fontSize: tv ? 12 : 9,
                                              letterSpacing: 1.1,
                                              fontWeight: FontWeight.w800)),
                                          const SizedBox(height: 7),
                                          Text(track.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: tv ? 22 : 17,
                                              height: 1.05,
                                              fontWeight: FontWeight.w900)),
                                          const SizedBox(height: 5),
                                          Text('YouTube Music · seleção',
                                            style: TextStyle(
                                              color: Colors.white.withOpacity(0.72),
                                              fontSize: tv ? 12 : 9)),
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

  bool _isFavMedia(KmMediaItem item) {
    final list = item.kind == KmMediaKind.movie ? _favMovies : _favSeries;
    return list.any((saved) => saved.favoriteKey == item.favoriteKey);
  }

  void _toggleFavMedia(KmMediaItem item) {
    final list = item.kind == KmMediaKind.movie ? _favMovies : _favSeries;
    setState(() {
      final index = list.indexWhere((saved) => saved.favoriteKey == item.favoriteKey);
      if (index >= 0) {
        list.removeAt(index);
      } else {
        list.insert(0, item);
      }
    });
    unawaited(_saveFavs());
    _jumpFavoritesToTopAfterUpdate();
  }

  void _openSavedMedia(KmMediaItem item, bool tv) {
    final api = KmTmdbService();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => KmMediaDetailsScreen(
        item: item,
        api: api,
        wideLayout: tv,
        isFavorite: _isFavMedia,
        onToggleFavorite: _toggleFavMedia,
        onNavigate: _navigateFromMediaDetail,
      ),
    )).whenComplete(api.dispose);
  }

  Widget _mediaFavoritesCarousel(String title, List<KmMediaItem> items, bool tv) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: Text(title, style: TextStyle(
            color: Colors.white, fontSize: tv ? 21 : 17, fontWeight: FontWeight.w900,
          )),
        ),
        SizedBox(
          height: tv ? 250 : 205,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, index) => KmMediaPoster(
              item: items[index],
              tv: tv,
              onTap: () => _openSavedMedia(items[index], tv),
              isFavorite: _isFavMedia(items[index]),
              onToggleFavorite: () => _toggleFavMedia(items[index]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _favoritesView(bool tv) {
    final total = _favMovies.length + _favSeries.length + _favPlaylists.length +
        _favAlbums.length + _favArtists.length + _favTracks.length;
    final hasMedia = _favMovies.isNotEmpty || _favSeries.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('A tua biblioteca', style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
          SizedBox(height: 4),
          Text('Tudo o que guardaste num só lugar', style: TextStyle(color: Colors.white54, fontSize: 11)),
        ])),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(20),
            border: Border.all(color: kBlueSoft.withOpacity(0.2))),
          child: Text('$total guardados', style: const TextStyle(color: kBlueSoft, fontSize: 11, fontWeight: FontWeight.w800)),
        ),
      ]),
      const SizedBox(height: 20),
      if (total == 0)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 34),
          decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withOpacity(0.06))),
          child: const Column(children: [
            Icon(Icons.favorite_border_rounded, color: kBlueSoft, size: 38),
            SizedBox(height: 12),
            Text('Ainda não tens favoritos', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
            SizedBox(height: 6),
            Text('Guarda filmes, séries, álbuns, artistas e músicas para os encontrares aqui.',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.white54, fontSize: 12)),
          ]),
        ),
      if (hasMedia) ...[
        if (_favMovies.isNotEmpty) _mediaFavoritesCarousel('Filmes', _favMovies, tv),
        if (_favSeries.isNotEmpty) _mediaFavoritesCarousel('Séries', _favSeries, tv),
      ],
      if (_favPlaylists.isNotEmpty) ...[
        const SizedBox(height: 22),
        _carouselItems(title: 'Playlists', items: _favPlaylists, tv: tv, favAlbum: true,
          autofocusFirst: tv && !hasMedia, firstItemFocusNode: _favAlbumFocus),
      ],
      if (_favAlbums.isNotEmpty) ...[
        const SizedBox(height: 22),
        _carouselItems(title: 'Álbuns', items: _favAlbums, tv: tv, favAlbum: true,
          autofocusFirst: tv && !hasMedia && _favPlaylists.isEmpty, firstItemFocusNode: _favAlbumFocus),
      ],
      if (_favArtists.isNotEmpty) ...[
        const SizedBox(height: 22),
        _carouselItems(title: 'Artistas', items: _favArtists, tv: tv, circle: true),
      ],
      if (_favTracks.isNotEmpty) ...[
        const SizedBox(height: 22),
        _trackList(title: 'Músicas', tracks: _favTracks, tv: tv, queueTitle: 'Favoritos'),
      ],
    ]);
  }

  double _mediaAspectRatio(KMTrack t, bool ready, {required bool tv}) {
    // Mobile always keeps the dedicated square 1:1 video frame and uses the
    // native player's zoom mode to remove letterboxing. Only Android TV uses
    // a full 16:9 cinematic frame.
    if (!tv) return 1.0;
    if (_musicVideoMode) return 16 / 9;
    return 1.0;
  }

  String _formatPlayerTime(double milliseconds) {
    final total = (milliseconds / 1000).floor();
    final minutes = total ~/ 60;
    final seconds = total % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  Widget _splitPlayerBody(BuildContext ctx, KMTrack t, bool playing, bool ready,
      int durMs, double maxMs, double posMs, {required bool horizontal, required bool isTv}) {
    final ar = _mediaAspectRatio(t, ready, tv: isTv);
    final lyricStart = _syncedLyrics.isEmpty ? 0
        : _activeLyricIndex.clamp(0, _syncedLyrics.length - 1).toInt();
    final lyricOffset = (lyricStart - 1).clamp(0, _syncedLyrics.length).toInt();
    final visibleLyrics = _syncedLyrics.skip(lyricOffset).take(isTv ? 3 : 5).toList();
    final activeLyricVisibleIndex = lyricStart - lyricOffset;
    final lyricPalette = _coverPalette ??
        _bluePalette('${t.coverUrl}__${t.title}__${t.artist}');
    final playerPalette = _coverPalette ??
        _bluePalette('${t.coverUrl}__${t.title}__${t.artist}');
    final lyricsOverlay = Container(
      color: Colors.transparent,
      alignment: Alignment.center,
      child: Focus(
        autofocus: horizontal,
        canRequestFocus: true,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: isTv ? 28 : (horizontal ? 42 : 22),
            vertical: isTv ? 10 : (horizontal ? 28 : 20),
          ),
          child: _lyricsLoading
            ? const CircularProgressIndicator(color: kBlueSoft)
            : _syncedLyrics.isEmpty
              ? const Text(
                  'Não há letras sincronizadas disponíveis para esta versão.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, height: 1.5, fontSize: 14))
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < visibleLyrics.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: i == activeLyricVisibleIndex ? Colors.white
                              : Colors.white.withOpacity(
                                  i == activeLyricVisibleIndex - 1 ||
                                  i == activeLyricVisibleIndex + 1 ? 0.62 : 0.34),
                            fontSize: isTv
                              ? (i == activeLyricVisibleIndex ? 29 : 21)
                              : (horizontal
                                  ? (i == activeLyricVisibleIndex ? 27 : 17)
                                  : (i == activeLyricVisibleIndex ? 21 : 13)),
                            fontWeight: i == activeLyricVisibleIndex
                              ? FontWeight.w900 : FontWeight.w500,
                            height: isTv ? 1.22 : 1.4,
                          ),
                          child: Text(visibleLyrics[i].text,
                            maxLines: isTv ? 3 : 2,
                            overflow: isTv ? TextOverflow.visible : TextOverflow.ellipsis),
                        ),
                      ),
                  ],
                ),
        ),
      ),
    );
    final nextTrackOptions = Padding(
      padding: const EdgeInsets.only(top: 7, bottom: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(width: 10),
          _CardBtn(
             radius: horizontal ? 22 : 18,
            active: _nextLyricsEnabled,
            onTap: _toggleLyrics,
            child: Container(
               padding: EdgeInsets.symmetric(horizontal: horizontal ? 18 : 11, vertical: horizontal ? 13 : 8),
              decoration: BoxDecoration(
                color: _nextLyricsEnabled ? kBlueDeep.withOpacity(0.65) : Colors.white.withOpacity(0.06),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                 Icon(Icons.lyrics_rounded, color: _nextLyricsEnabled ? kBlueSoft : Colors.white70, size: horizontal ? 22 : 16),
                 SizedBox(width: horizontal ? 8 : 5),
                 Text('Letra', style: TextStyle(color: _nextLyricsEnabled ? Colors.white : Colors.white70, fontSize: horizontal ? 15 : 11)),
              ]),
            ),
          ),
           SizedBox(width: horizontal ? 12 : 7),
          _CardBtn(
             radius: horizontal ? 22 : 18,
            active: _musicVideoMode,
            onTap: _toggleMusicVideo,
            child: Container(
               padding: EdgeInsets.symmetric(horizontal: horizontal ? 18 : 11, vertical: horizontal ? 13 : 8),
              decoration: BoxDecoration(
                color: _musicVideoMode ? kBlueDeep.withOpacity(0.65) : Colors.white.withOpacity(0.06),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                 Icon(Icons.play_circle_outline_rounded, color: _musicVideoMode ? kBlueSoft : Colors.white70, size: horizontal ? 22 : 16),
                 SizedBox(width: horizontal ? 8 : 5),
                 Text(_musicVideoMode ? 'Áudio' : 'Vídeo', style: TextStyle(color: _musicVideoMode ? Colors.white : Colors.white70, fontSize: horizontal ? 15 : 11))
              ]),
            ),
          ),
           SizedBox(width: horizontal ? 12 : 7),
          _CardBtn(
             radius: horizontal ? 22 : 18,
            active: _queueShuffled,
            onTap: _shuffleRelatedTracks,
            child: Container(
               padding: EdgeInsets.symmetric(horizontal: horizontal ? 18 : 11, vertical: horizontal ? 13 : 8),
              decoration: BoxDecoration(
                color: _queueShuffled ? kBlueDeep.withOpacity(0.65) : Colors.white.withOpacity(0.06),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                 Icon(Icons.shuffle_rounded, color: _queueShuffled ? kBlueSoft : Colors.white70, size: horizontal ? 22 : 16),
                 SizedBox(width: horizontal ? 8 : 5),
                 Text('Misturar', style: TextStyle(color: _queueShuffled ? Colors.white : Colors.white70, fontSize: horizontal ? 15 : 11)),
              ]),
            ),
          ),
        ],
      ),
    );


    final playerCard = ClipRRect(
      clipBehavior: isTv && _lyricsEnabled ? Clip.none : Clip.antiAlias,
      borderRadius: BorderRadius.circular(_lyricsEnabled ? 0 : 18),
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
                // Do not trap directional navigation on the video surface.
                // Arrow keys bubble to the screen-level geometric focus handler.
                _schedulePlayerControlsHide();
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
              AnimatedContainer(
                duration: const Duration(milliseconds: 900),
                curve: Curves.easeInOutCubic,
                decoration: _lyricsEnabled
                    ? const BoxDecoration(color: Colors.transparent)
                    : BoxDecoration(
                        gradient: RadialGradient(
                          center: const Alignment(0, -0.55),
                          radius: 1.25,
                          colors: [
                            playerPalette[0].withOpacity(0.58),
                            playerPalette[1].withOpacity(0.82),
                            playerPalette[2],
                          ],
                          stops: const [0, 0.58, 1],
                        ),
                      ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) =>
                    FadeTransition(opacity: animation, child: child),
                child: _lyricsEnabled
                    ? SizedBox.expand(child: lyricsOverlay)
                    : _nativeReady
                        ? Focus(
                            key: ValueKey<String>('km-native-video-${t.youtubeVideoId ?? t.favKey}'),
                            focusNode: _videoFocusNode,
                            autofocus: horizontal,
                            onKeyEvent: (_, event) {
                              if (event is KeyDownEvent &&
                                  (event.logicalKey == LogicalKeyboardKey.select || event.logicalKey == LogicalKeyboardKey.enter ||
                                   event.logicalKey == LogicalKeyboardKey.numpadEnter || event.logicalKey == LogicalKeyboardKey.gameButtonA ||
                                   event.logicalKey == LogicalKeyboardKey.space)) {
                                _revealPlayerControls(focusPlay: true);
                                return KeyEventResult.handled;
                              }
                              return KeyEventResult.ignored;
                            },
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _handleMusicMediaTap,
                              child: Stack(fit: StackFit.expand, children: [
                                if (_musicVideoMode && !_musicVideoFullscreen)
                                  AndroidView(
                                    viewType: 'km.exoplayer/player',
                                    creationParams: <String, String>{
                                      'resizeMode': isTv ? 'fit' : 'zoom',
                                    },
                                    creationParamsCodec: const StandardMessageCodec(),
                                  )
                                else if (_musicVideoMode)
                                  const ColoredBox(color: Colors.black)
                                else
                                  Align(
                                    alignment: horizontal
                                        ? Alignment.center
                                        : const Alignment(0, -0.58),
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
                                  'A preparar áudio…',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.white70, fontSize: 12),
                                ),
                              ] else ...[
                                const Icon(Icons.play_circle_outline_rounded, color: kBlueSoft, size: 30),
                                const SizedBox(height: 8),
                                const SizedBox.shrink(),
                              ],
                            ],
                          ),
                        ),
                      ),
              ),
              if (ready && !_lyricsEnabled)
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


            ],
          ),
            ),
          ),
        ),
      ),
    );

    // Apple Music-inspired mobile transport: the cover stays clean and
    // the title, timeline and transport controls live directly underneath it.
    final mobileTransportPanel = Padding(
      padding: const EdgeInsets.fromLTRB(16, 17, 16, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white, fontSize: 15,
                        fontWeight: FontWeight.w800)),
                    const SizedBox(height: 3),
                    Text(t.artist,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white60, fontSize: 12)),
                  ],
                ),
              ),
              _heart(_isFavTrack(t), () => _toggleFavTrack(t), size: 19),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Ir para o artista',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                onPressed: () => _openArtistSearch(t),
                icon: const Icon(Icons.person_search_rounded,
                    color: Colors.white70, size: 21),
              ),
            ],
          ),
          const SizedBox(height: 3),
          SliderTheme(
            data: SliderTheme.of(ctx).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
            ),
            child: Slider(
              min: 0,
              max: maxMs > 0 ? maxMs : 1,
              value: posMs.clamp(0.0, maxMs > 0 ? maxMs : 1).toDouble(),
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
                  try {
                    await _newPipeChannel.invokeMethod(
                      'seekNative', {'positionMs': value.round()});
                  } catch (_) {
                    // A procura não deve gerar mensagens de erro no ecrã.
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
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_formatPlayerTime(posMs),
                  style: const TextStyle(color: Colors.white54, fontSize: 10)),
                Text(_formatPlayerTime(durMs.toDouble()),
                  style: const TextStyle(color: Colors.white54, fontSize: 10)),
              ],
            ),
          ),
          const SizedBox(height: 3),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Anterior',
                onPressed: _qIdx > 0 ? () => _playAt(_queue, _qIdx - 1) : null,
                icon: const Icon(Icons.skip_previous_rounded,
                  color: Colors.white, size: 34),
              ),
              const SizedBox(width: 28),
              SizedBox(
                width: 58,
                height: 58,
                child: Material(
                  color: Colors.white,
                  shape: const CircleBorder(),
                  child: IconButton(
                    focusNode: _playerControlsFocusNode,
                    tooltip: playing ? 'Pausa' : 'Reproduzir',
                    onPressed: () async {
                      await _musicPauseOrResume();
                      if (mounted) setState(() {});
                    },
                    icon: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.black, size: 34),
                  ),
                ),
              ),
              const SizedBox(width: 28),
              IconButton(
                tooltip: 'Seguinte',
                onPressed: _qIdx < _queue.length - 1
                    ? () => _playAt(_queue, _qIdx + 1) : null,
                icon: const Icon(Icons.skip_next_rounded,
                  color: Colors.white, size: 34),
              ),
            ],
          ),
          const SizedBox(height: 12),
          nextTrackOptions,
        ],
      ),
    );

    // Controlos compactos exclusivos dos ecrãs largos: ficam sempre
    // visíveis abaixo do vídeo/capa, sem sobrepor a imagem.
    final wideTransportPanel = Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
                    Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white60, fontSize: 11)),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Anterior',
                onPressed: _qIdx > 0 ? () => _playAt(_queue, _qIdx - 1) : null,
                icon: const Icon(Icons.skip_previous_rounded, color: Colors.white, size: 28),
              ),
              IconButton(
                focusNode: _playerControlsFocusNode,
                tooltip: playing ? 'Pausa' : 'Reproduzir',
                onPressed: () async {
                  await _musicPauseOrResume();
                  if (mounted) setState(() {});
                },
                icon: Icon(playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
                  color: Colors.white, size: 38),
              ),
              IconButton(
                tooltip: 'Seguinte',
                onPressed: _qIdx < _queue.length - 1 ? () => _playAt(_queue, _qIdx + 1) : null,
                icon: const Icon(Icons.skip_next_rounded, color: Colors.white, size: 28),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(ctx).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
              overlayShape: SliderComponentShape.noOverlay,
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
            ),
            child: Slider(
              min: 0,
              max: maxMs > 0 ? maxMs : 1,
              value: posMs.clamp(0.0, maxMs > 0 ? maxMs : 1),
              onChangeStart: (value) => setState(() { _dragging = true; _dragMs = value; }),
              onChanged: (value) => setState(() { _dragging = true; _dragMs = value; }),
              onChangeEnd: (value) async {
                if (ready) {
                  try { await _newPipeChannel.invokeMethod('seekNative', {'positionMs': value.round()}); } catch (_) {}
                }
                if (mounted) setState(() { _dragging = false; _dragMs = value; });
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(_formatPlayerTime(posMs), style: const TextStyle(color: Colors.white54, fontSize: 9)),
              const SizedBox(width: 1),
              Text(_formatPlayerTime(durMs.toDouble()), style: const TextStyle(color: Colors.white54, fontSize: 9)),
            ]),
          ),
        ],
      ),
    );

    // Keep the queue in its natural playback order; highlight and scroll to
    // the current item without moving it to the top of the related list.
    final relatedQueueIndices = List<int>.generate(_queue.length, (i) => i);

    final relatedCard = Container(
      padding: EdgeInsets.all(horizontal ? 16 : 9),
      decoration: BoxDecoration(
        color: kCardDark.withOpacity(0.58),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: kBlueSoft.withOpacity(0.12)),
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

              const SizedBox(width: 7),
              Text('${_queue.length}',
                  style: const TextStyle(
                      color: kBlueSoft,
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5)),
            ],
          ),
          const SizedBox(height: 8),
          if (horizontal) ...[
            const SizedBox(height: 7),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                _CardBtn(radius: 10, active: _musicVideoMode, onTap: _toggleMusicVideo,
                  child: Padding(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_musicVideoMode ? Icons.music_note_rounded : Icons.play_circle_outline_rounded, color: Colors.white, size: 13),
                      const SizedBox(width: 4),
                      Text(_musicVideoMode ? 'Áudio' : 'Vídeo', style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)),
                    ]))),
                const SizedBox(width: 5),
                _CardBtn(radius: 10, active: _nextLyricsEnabled, onTap: _toggleLyrics,
                  child: const Padding(padding: EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.lyrics_rounded, color: Colors.white, size: 13),
                      SizedBox(width: 4),
                      Text('Letra', style: TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)),
                    ]))),
                const SizedBox(width: 5),
                _CardBtn(radius: 10, active: _queueShuffled, onTap: _shuffleRelatedTracks,
                  child: const Padding(padding: EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.shuffle_rounded, color: Colors.white, size: 13),
                      SizedBox(width: 4),
                      Text('Misturar', style: TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)),
                    ]))),
              ],
            ),
          ],
          Expanded(
            child: ListView.builder(
              cacheExtent: 62 * 8,
              controller: _relatedTracksScroll,
              itemExtent: 62,
              itemCount: relatedQueueIndices.length,
              itemBuilder: (_, i) {
                final queueIndex = relatedQueueIndices[i];
                final item = _queue[queueIndex];
                final act = queueIndex == _qIdx;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: _CardBtn(
                    radius: 12,
                    active: act,
                    onTap: () => _playAt(_queue, queueIndex),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: act ? kBluePrimary : Colors.black.withOpacity(0.20),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: act ? kBlueSoft.withOpacity(0.62) : Colors.white.withOpacity(0.035),
                          width: act ? 1.1 : 0.6,
                        ),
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
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 11.5)),
                                Text(
                                    act ? 'A TOCAR  ·  ${item.artist}' : item.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: act ? Colors.white : Colors.white54,
                                      fontSize: 10,
                                      fontWeight: act ? FontWeight.w800 : FontWeight.normal,
                                    )),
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
      final playerPane = Expanded(
        flex: 7,
        child: Column(
          children: [
            Expanded(
              flex: 8,
              child: isTv && _lyricsEnabled
                  ? playerCard
                  : Center(
                      child: AnimatedSize(
                        duration: const Duration(milliseconds: 360),
                        curve: Curves.easeInOutCubic,
                        child: Transform.translate(
                          offset: const Offset(0, -6),
                          child: AspectRatio(aspectRatio: ar, child: playerCard),
                        ),
                      ),
                    ),
            ),
            wideTransportPanel,
          ],
        ),
      );
      final relatedPane = Expanded(flex: 5, child: secondaryCard);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [playerPane, const SizedBox(width: 14), relatedPane],
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      // Use both travelled distance and release velocity so the mobile
      // related queue responds to deliberate swipes without reacting to taps.
      onVerticalDragStart: (_) => _relatedSwipeDistance = 0,
      onVerticalDragUpdate: (details) {
        _relatedSwipeDistance += details.primaryDelta ?? 0;
      },
      onVerticalDragEnd: (details) {
        final distance = _relatedSwipeDistance;
        final velocity = details.primaryVelocity ?? 0;
        if (distance < -44 || velocity < -420) {
          if (!_relatedExpanded) setState(() => _relatedExpanded = true);
        } else if (distance > 44 || velocity > 420) {
          if (_relatedExpanded) {
            setState(() => _relatedExpanded = false);
          } else {
            _minimizePlayer();
          }
        }
        _relatedSwipeDistance = 0;
      },
      child: AnimatedSize(
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeInOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
        children: [
          Expanded(
            flex: _relatedExpanded ? 4 : 1,
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: ar,
                      child: playerCard,
                    ),
                  ),
                ),
                mobileTransportPanel,
              ],
            ),
          ),
          if (_relatedExpanded) ...[
            const SizedBox(height: 8),
            Expanded(
              flex: 7,
              child: secondaryCard,
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _playerView(BuildContext ctx, bool tv, bool wideLayout, bool ready, int durMs,
      double maxMs, double posMs) {
    final t = _cur!;
    final playing = ready && _nativePlaying;
    final col = _activeCollection;

    return Padding(
      padding: EdgeInsets.fromLTRB(wideLayout ? 30 : 14, 0, wideLayout ? 30 : 14, wideLayout ? 14 : 8),
      child: Column(
        children: [
          Row(
            children: [
              if (!tv)
                IconButton(
                  tooltip: 'Recolher leitor',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 42, height: 42),
                  onPressed: _minimizePlayer,
                  icon: const Icon(Icons.keyboard_arrow_down_rounded,
                      color: Colors.white, size: 30),
                ),
              Expanded(
                child: Text(_qTitle.isNotEmpty ? _qTitle : t.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700)),
              ),
              if (col != null && col.type == KMCollectionType.album) ...[
                _heart(_isFavAlbum(col), () => _toggleFavAlbum(col), size: 18),
                const SizedBox(width: 8),
              ],
              _AudioWaveBars(
                  anim: _anim, playing: playing, bars: 5, height: 18),
              const SizedBox(width: 10),

            ],
          ),
          SizedBox(height: wideLayout ? 5 : 2),
          Expanded(
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: _splitPlayerBody(
                  ctx, t, playing, ready, durMs, maxMs, posMs,
                  horizontal: wideLayout, isTv: tv),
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
        _nativePlaying;
    final progress = maxMs > 0 ? (posMs / maxMs).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(tv ? 24 : 10, 2, tv ? 24 : 10, tv ? 5 : 3),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Material(
          color: const Color(0xFF090D14),
          child: _CardBtn(
            radius: 12,
            onTap: () {
              _selectTab(0);
              _maximizePlayer();
            },
            child: Container(
              height: tv ? 64 : 56,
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
                            width: tv ? 68 : 60,
                            height: tv ? 48 : 42,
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
                        if (_miniPlayerControlsVisible)
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 38, height: 38),
                            visualDensity: VisualDensity.compact,
                            tooltip: playing ? 'Pausa' : 'Reproduzir',
                            icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                              color: Colors.white, size: 25),
                            onPressed: !ready ? null : () async {
                              await _toggleMusicFromMiniPlayer();
                              _scheduleMiniPlayerControlsHide();
                            },
                          ),
                        // The close action stays visible even after mobile
                        // mini-player controls auto-hide.
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(width: 36, height: 38),
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Fechar leitor',
                          icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 21),
                          onPressed: _closePlayer,
                        ),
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

  Future<void> _handleMusicRemoteMediaKey(LogicalKeyboardKey key) async {
    // Movies/series have their own focused player handler. This fallback is
    // only for the music player while navigating the main TV interface.
    if (!_isTvDevice || _cur == null || _lastMiniPlayer != 'music') return;

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      await _musicPauseOrResume();
      return;
    }
    if (key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaStop) {
      Map<String, dynamic>? state;
      try {
        state = await _newPipeChannel
            .invokeMapMethod<String, dynamic>('nativeState')
            .timeout(const Duration(seconds: 2));
      } catch (_) {}
      final isPlaying = state?['playing'] == true &&
          state?['ended'] != true &&
          (state?['error'] ?? '').toString().isEmpty;
      if (key == LogicalKeyboardKey.mediaPlay && !isPlaying) {
        await _musicPauseOrResume();
      } else if ((key == LogicalKeyboardKey.mediaPause ||
                  key == LogicalKeyboardKey.mediaStop) && isPlaying) {
        await _musicPauseOrResume();
      }
      return;
    }

    final delta = key == LogicalKeyboardKey.mediaFastForward
        ? 30000
        : key == LogicalKeyboardKey.mediaRewind
            ? -10000
            : 0;
    if (delta == 0) return;

    final duration = _nativeDurationMs.round();
    final current = _nativePositionMs.round().clamp(0, duration > 0 ? duration : 0x7fffffff);
    final target = (current + delta).clamp(0, duration > 0 ? duration : 0x7fffffff);
    try {
      await _newPipeChannel.invokeMethod('seekNative', {'positionMs': target});
      if (!mounted) return;
      setState(() {
        _nativePositionMs = target.toDouble();
        _dragging = false;
      });
      _revealPlayerControls();
    } catch (_) {
      // Ignore a remote seek while the native player is changing sources.
    }
  }

  KeyEventResult _handleTvRemoteNavigation(FocusNode node, KeyEvent event) {
    if (!_isTvDevice || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaStop ||
        key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaRewind) {
      if (_isTvDevice && _cur != null && _lastMiniPlayer == 'music') {
        unawaited(_handleMusicRemoteMediaKey(key));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final direction = key == LogicalKeyboardKey.arrowUp
        ? TraversalDirection.up
        : key == LogicalKeyboardKey.arrowDown
            ? TraversalDirection.down
            : key == LogicalKeyboardKey.arrowLeft
                ? TraversalDirection.left
                : key == LogicalKeyboardKey.arrowRight
                    ? TraversalDirection.right
                    : null;
    if (direction == null) return KeyEventResult.ignored;

    // First use Flutter's geometric focus search so arrows follow the actual
    // positions of controls in rows, columns, cards and split panels.
    final moved = FocusManager.instance.primaryFocus
            ?.focusInDirection(direction) ??
        false;
    if (!moved) {
      // At the edge of a panel, continue through the screen's reading order
      // rather than leaving the remote with nowhere to go.
      final scope = FocusScope.of(context);
      if (direction == TraversalDirection.right ||
          direction == TraversalDirection.down) {
        scope.nextFocus();
      } else {
        scope.previousFocus();
      }
    }
    return KeyEventResult.handled;
  }

  Widget _mobileNavItem(IconData icon, String label, int index) {
    final selected = _tab == index;
    return Expanded(
      child: InkWell(
        onTap: () => _selectTab(index),
        child: SizedBox(
          height: 54,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19,
                color: selected ? kBluePrimary : Colors.white54),
              const SizedBox(height: 2),
              Text(label, maxLines: 1,
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white54,
                  fontSize: 9,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                )),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaSize = MediaQuery.sizeOf(context);
    // Wide tablets use the large-screen presentation, but remain touch-first:
    // remote-only behavior continues to depend on the native TV detection.
    final tv = _isTvDevice ||
        (mediaSize.width >= 700 && mediaSize.width > mediaSize.height);
    final searchQuery = _searchCtrl.text.trim();
    final globalTvMatches = _tvScreenKey.currentState?.searchCatalog(searchQuery, radios: false) ?? const <_KMTvChannel>[];
    final globalRadioMatches = _tvScreenKey.currentState?.searchCatalog(searchQuery, radios: true) ?? const <_KMTvChannel>[];
    final wideLayout = tv ||
        (mediaSize.width >= 700 && mediaSize.width > mediaSize.height);
    final showFilmSeriesTabs = true; // Filmes e Séries também ficam sempre acessíveis na barra inferior do telemóvel.
    final ready = _nativeReady;
    final ar = _cur != null ? _mediaAspectRatio(_cur!, ready, tv: wideLayout) : (16 / 9);
    final durMs = _nativeDurationMs.round();
    final maxMs = durMs > 0 ? durMs.toDouble() : 1.0;
    final currentPositionMs = _nativePositionMs;
    final posMs = (_dragging ? _dragMs : currentPositionMs).clamp(0.0, maxMs).toDouble();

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
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleTvRemoteNavigation,
        child: Scaffold(
      bottomNavigationBar: wideLayout
          ? null
          : SafeArea(
              top: false,
              child: Container(
                height: 54,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0x00000000),
                      const Color(0x99000000),
                      const Color(0xFF000000),
                    ],
                    stops: const [0.0, 0.48, 1.0],
                  ),
                ),
                child: Row(
                  children: [
                    _mobileNavItem(Icons.music_note_rounded, 'Música', 0),
                    _mobileNavItem(Icons.search_rounded, 'Pesquisa', 1),
                    _mobileNavItem(Icons.live_tv_rounded, 'TV/Rádio', 3),
                    if (showFilmSeriesTabs) ...[
                      _mobileNavItem(Icons.movie_rounded, 'Filmes', 5),
                      _mobileNavItem(Icons.tv_rounded, 'Séries', 6),
                    ],
                    _mobileNavItem(Icons.favorite_rounded, 'Favoritos', 7),
                  ],
                ),
              ),
            ),
      body: _AmoledBlueBg(
        colors: pal,
        child: SafeArea(
          child: FocusTraversalGroup(
            // A TV remote should follow the visible layout, not an incomplete
            // explicit order that can strand focus between sections.
            policy: ReadingOrderTraversalPolicy(),
            child: Stack(
            children: [
              Column(
                children: [
                  if (_cur == null || _minimized || wideLayout)
                    Padding(
                    padding: EdgeInsets.fromLTRB(20, wideLayout ? 16 : 12, 20, 10),
                    child: wideLayout
                        ? Stack(
                            alignment: Alignment.center,
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: _logoBadge(size: 46),
                              ),
                              if (wideLayout)
                                Align(
                                  alignment: Alignment.center,
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    for (final item in const [
                                      ('Música', 0), ('TV / Rádio', 3),
                                      ('Filmes', 5), ('Séries', 6), ('Favoritos', 7),
                                    ])
                                      Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 3),
                                        child: _CardBtn(
                                          radius: 18,
                                          active: _tab == item.$2,
                                          // Give the Android TV top navigation the
                                          // initial remote focus so it is immediately
                                          // usable with the D-pad after launch.
                                          autofocus: wideLayout && item.$2 == 0, // Keep top navigation ready for D-pad.
                                          onTap: () {
                                            _selectTab(item.$2);
                                            if (item.$2 == 1) {
                                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                                if (mounted) _searchFocus.requestFocus();
                                              });
                                            }
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                            decoration: BoxDecoration(
                                              color: _tab == item.$2 ? Colors.white.withOpacity(0.12) : Colors.transparent,
                                              borderRadius: BorderRadius.circular(18),
                                              border: Border.all(color: _tab == item.$2
                                                ? kBlueSoft.withOpacity(0.85)
                                                : Colors.white.withOpacity(0.08)),
                                            ),
                                            child: item.$2 == 1
                                                ? Icon(Icons.search_rounded,
                                                    size: 20,
                                                    color: _tab == item.$2 ? Colors.white : Colors.white70)
                                                : Text(item.$1, style: TextStyle(
                                                    color: _tab == item.$2 ? Colors.white : Colors.white70,
                                                    fontSize: 12, fontWeight: _tab == item.$2 ? FontWeight.w800 : FontWeight.w600)),
                                          ),
                                        ),
                                      ),
                                  ]),
                                ),
                              Align(
                                alignment: Alignment.centerRight,
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  _CardBtn(
                                      radius: 22,
                                      active: _tab == 1,
                                      onTap: () {
                                        _selectTab(1);
                                        WidgetsBinding.instance.addPostFrameCallback((_) {
                                          if (mounted) FocusScope.of(context).requestFocus(_searchFocus);
                                        });
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(9),
                                        child: Icon(Icons.search_rounded,
                                          color: _tab == 1 ? Colors.white : Colors.white70,
                                          size: 25),
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: 'Definições',
                                    onPressed: _showSettingsDialog,
                                    icon: const Icon(Icons.tune_rounded, color: Colors.white70, size: 22),
                                  ),
                                ]),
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
                            index: _tab == 3 ? 1 : _tab == 5 ? 2 : _tab == 6 ? 3 : 0,
                            children: [
                              Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: wideLayout ? 1760 : 1280),
                              child: (_cur != null && !_minimized)
                                  ? _playerView(
                                      context, tv, wideLayout, ready, durMs, maxMs, posMs)
                                  : SingleChildScrollView(
                                      controller: _scrollCtrl,
                                      physics: tv
                                          ? const ClampingScrollPhysics()
                                          : const BouncingScrollPhysics(),
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 10, 20, 24),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (_tab == 0) _homeView(wideLayout),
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
                                                      hintText: 'Pesquisar Madonna, Avatar, ano:2024, género:ação ou género:"ficção científica"...',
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
                                                  const Padding(
                                                    padding: EdgeInsets.only(left: 5, top: 7),
                                                    child: Text('Filtros: ano:2024 ou género:ação (ex.: Avatar ano:2009)',
                                                      style: TextStyle(color: Colors.white38, fontSize: 11)),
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
                                                    ),

                                                    if (_searchCtrl.text.trim().isEmpty && _personalSearchSuggestions().isNotEmpty) ...[
                                                      const SizedBox(height: 22),
                                                      _trackList(
                                                        title: 'Sugestões para ti',
                                                        tracks: _personalSearchSuggestions(),
                                                        tv: wideLayout,
                                                        queueTitle: 'Sugestões',
                                                        firstItemFocusNode: tv ? _searchTrackResultFocus : null,
                                                      ),
                                                    ],
                                                     // Filmes e séries têm sempre prioridade visual na pesquisa global.
                                                     _searchMediaResults(wideLayout),
                                                     _searchMusicResults(wideLayout),
                                                    if (globalTvMatches.isNotEmpty)
                                                      _searchChannelCarousel('Televisão', globalTvMatches, wideLayout, radios: false),
                                                    if (globalRadioMatches.isNotEmpty)
                                                      _searchChannelCarousel('Rádios', globalRadioMatches, wideLayout, radios: true),
                                                    if (_mediaSearchLoading) const Padding(padding: EdgeInsets.all(14), child: Center(child: CircularProgressIndicator(color: kBluePrimary))),
                                                    if (!_searching && !_mediaSearchLoading && _searchCtrl.text.trim().isNotEmpty &&
                                                        _searchArtists.isEmpty && _searchAlbums.isEmpty && _searchPlaylists.isEmpty && _searchTracks.isEmpty && _searchMovies.isEmpty && _searchSeries.isEmpty && globalTvMatches.isEmpty && globalRadioMatches.isEmpty)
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
                                              ),
                                            ),
                                          if (_tab == 7) _favoritesView(wideLayout),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                              _initializedPages.contains(1)
                                  ? KMTvScreen(
                                key: _tvScreenKey,
                                embedded: true,
                                onStateChanged: () {
                                   if (!mounted) return;
                                   setState(() {
                                     if (_lastMiniPlayer == 'tv' &&
                                         _tvScreenKey.currentState?.hasSelection != true) {
                                       _nativePlaying = false;
                                       _lastMiniPlayer = _cur != null ? 'music' : '';
                                     }
                                   });
                                 },
                                onOpenTvTab: () => _selectTab(3),
                                 onPlaybackStarted: () {
                                   if (!mounted) return;
                                   // A TV só assume o áudio quando o utilizador
                                   // seleciona um canal; nessa altura pausa a música.
                                   unawaited(_newPipeChannel.invokeMethod('pauseNative').catchError((_) {}));
                                   setState(() {
                                     _nativePlaying = false;
                                     _lastMiniPlayer = 'tv';
                                     if (_cur != null) {
                                       _minimized = true;
                                       _miniPlayerControlsVisible = true;
                                     }
                                   });
                                 },
                                 isTvDevice: tv,
                                 wideLayout: wideLayout,
                                  )
                                  : const SizedBox.shrink(),

                              _initializedPages.contains(2)
                                  ? KmMediaHubScreen(
                                key: const PageStorageKey('km-films-hub'),
                                kind: KmMediaKind.movie,
                                wideLayout: wideLayout,
                                isFavorite: _isFavMedia,
                                onToggleFavorite: _toggleFavMedia,
                                onNavigate: _navigateFromMediaDetail,
                                onSettings: _showSettingsDialog,
                                  )
                                  : const SizedBox.shrink(),
                              _initializedPages.contains(3)
                                  ? KmMediaHubScreen(
                                key: const PageStorageKey('km-series-hub'),
                                kind: KmMediaKind.series,
                                wideLayout: wideLayout,
                                isFavorite: _isFavMedia,
                                onToggleFavorite: _toggleFavMedia,
                                onNavigate: _navigateFromMediaDetail,
                                onSettings: _showSettingsDialog,
                                  )
                                  : const SizedBox.shrink(),
                            ]),
                  ),
                  if (_tab != 3 && _lastMiniPlayer == 'tv' &&
                      _tvScreenKey.currentState?.hasPlayer == true)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1280),
                      child: _tvScreenKey.currentState!.buildSharedMiniPlayer(wideLayout),
                    )
                  else if (_lastMiniPlayer == 'music' &&
                      _cur != null && _minimized)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1280),
                      child: _miniPlayer(wideLayout, ready, durMs, maxMs, posMs, ar),
                    ),
                ],
              ),
            ],
          ),
          ),
        ),
      ),
      ),
      ),
    );
  }
}




class _RadioWaveform extends StatefulWidget {
  final bool active;
  const _RadioWaveform({required this.active});
  @override
  State<_RadioWaveform> createState() => _RadioWaveformState();
}
class _RadioWaveformState extends State<_RadioWaveform>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this,
      duration: const Duration(milliseconds: 1250));
    if (widget.active) {
      _controller.repeat();
    } else {
      _controller.value = 0.18;
    }
  }
  @override
  void didUpdateWidget(covariant _RadioWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _controller.repeat();
    } else if (!widget.active && oldWidget.active) {
      _controller.stop();
      _controller.value = 0.18;
    }
  }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) => SizedBox(
      height: 50,
      width: 244,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(33, (i) {
          final phase = _controller.value * math.pi * 2.0 + i * 0.39;
          final envelope = 0.38 + 0.62 * math.sin((i / 32) * math.pi);
          final pulse = (0.28 + 0.72 * ((math.sin(phase) + 1) / 2)) * envelope;
          final double barHeight = widget.active ? 5.0 + pulse * 39.0 : 4.0;
          return Container(
            width: 3,
            height: barHeight,
            margin: const EdgeInsets.symmetric(horizontal: 1.15),
            decoration: BoxDecoration(
              gradient: widget.active
                  ? const LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [kBlueDeep, kBluePrimary, kBlueSoft, Color(0xFFFFB8C3)],
                    )
                  : null,
              color: widget.active ? null : Colors.white24,
              borderRadius: BorderRadius.circular(5),
              boxShadow: widget.active
                  ? [BoxShadow(color: kBluePrimary.withOpacity(0.32), blurRadius: 5)]
                  : const [],
            ),
          );
        }),
      ),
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
class KMTvScreen extends StatefulWidget {
  final bool embedded;
  final bool wideLayout;
  final VoidCallback? onPlaybackStarted;
  final VoidCallback? onStateChanged;
  final VoidCallback? onOpenTvTab;
  final bool isTvDevice;
  final bool radioMode;
  const KMTvScreen({super.key, this.embedded = false, this.wideLayout = false, this.onPlaybackStarted, this.onStateChanged, this.onOpenTvTab, this.isTvDevice = false, this.radioMode = false});
  @override
  State<KMTvScreen> createState() => _KMTvScreenState();
}
class _KMTvScreenState extends State<KMTvScreen> {
  Future<void> _syncSystemUiForTv() async {
    if (widget.isTvDevice) {
      await SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.immersiveSticky,
        overlays: const [],
      );
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  Future<void> _stopForMoviePlayback() async {
    final previous = _player;
    if (previous == null) return;
    _player = null;
    _selected = -1;
    _starting = false;
    _hideTimer?.cancel();
    try { await previous.pause(); } catch (_) {}
    await previous.dispose();
    if (!mounted) return;
    setState(() {
      _fullScreen = false;
      _controls = true;
      _message = null;
    });
    widget.onStateChanged?.call();
  }
  static const _m3uUrl = 'https://m3upt.com/iptv';
  final _client = http.Client();
  final _channels = <_KMTvChannel>[];
  List<_KMTvChannel> _tvChannelsCache = <_KMTvChannel>[];
  List<_KMTvChannel> _radioChannelsCache = <_KMTvChannel>[];
  final _tvPlayFocus = FocusNode(debugLabel: 'KM TV reproduzir ou pausar');
  final _tvPreviewFocus = FocusNode(debugLabel: 'KM TV abrir vídeo em ecrã completo');
  VideoPlayerController? _player;
  int _selected = -1;
  bool _loading = true, _starting = false, _fullScreen = false, _controls = true;
  bool _playerRouteOpen = false;
  bool _muted = false;
  String? _message;
  Timer? _hideTimer;
  Timer? _channelRefreshTimer;
  bool _showRadios = false;
  bool get _isRadio => widget.radioMode || _showRadios;

  Future<void> _switchCatalogMode(bool radios) async {
    if (!mounted) return;
    if (_isRadio == radios && !_loading && _channels.isNotEmpty) return;
    if (_isRadio != radios) {
      if (_fullScreen) await _returnToChannels();
      final oldPlayer = _player;
      _player = null;
      _selected = -1;
      _starting = false;
      await oldPlayer?.dispose();
      if (!mounted) return;
      setState(() {
        _showRadios = radios;
        _channels.clear();
        _selected = -1;
        _message = null;
      });
      widget.onStateChanged?.call();
    }
    await _loadChannels();
  }

  Future<void> showRadios() async {
    await _switchCatalogMode(true);
    if (!mounted || !_isRadio || _channels.isEmpty) return;
    final megaHits = _channels.indexWhere((channel) {
      final name = channel.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      return name == 'megahits' || name == 'megahitsfm' || name.startsWith('megahits');
    });
    if (megaHits < 0) {
      if (mounted) {
        setState(() => _message =
            'A Mega Hits não está disponível neste momento. Escolhe outra estação da lista.');
      }
      return;
    }
    await _playChannel(megaHits);
  }
  Future<void> showTv() async {
    await _switchCatalogMode(false);
    if (!mounted || _isRadio || _channels.isEmpty) return;
    final preferred = _preferredChannelIndex();
    if (_selected != preferred || _player == null ||
        !_player!.value.isInitialized) {
      await _playChannel(preferred);
    } else if (!_player!.value.isPlaying) {
      await _player!.play();
      if (mounted) setState(() {});
    }
  }

  Future<void> playSearchChannel(_KMTvChannel channel, {required bool radios}) async {
    // Change catalog without autoplaying its default station; the selected
    // search result should be the only channel that starts.
    await _switchCatalogMode(radios);
    if (!mounted) return;
    var index = _channels.indexWhere((item) =>
        item.url == channel.url ||
        (channel.id.isNotEmpty && item.id == channel.id));
    if (index < 0) {
      // Search results come from the full M3U catalog and may still be under
      // background validation when selected. Probe this exact result instead
      // of incorrectly reporting it unavailable just because its batch has
      // not completed yet.
      final playable = await _isPlayableStream(channel);
      if (!mounted) return;
      if (playable) {
        final existing = _channels.indexWhere((item) =>
            item.url == channel.url ||
            (channel.id.isNotEmpty && item.id == channel.id));
        if (existing >= 0) {
          index = existing;
        } else if (radios) {
          // Keep the six-station radio catalogue canonical and avoid showing
          // two stream URLs for the same station.
          final rank = _radioPopularityRank(channel);
          const stationNames = <int, String>{
            0: 'Comercial',
            1: 'Mega Hits',
            2: 'M80',
            3: 'Antena 1',
            4: 'Smooth FM',
            5: 'Observador',
          };
          if (rank < 6) {
            final sameStation = _channels.indexWhere(
                (item) => _radioPopularityRank(item) == rank);
            if (sameStation >= 0) {
              index = sameStation;
            } else {
              _channels.add(_KMTvChannel(
                name: stationNames[rank]!,
                url: channel.url,
                id: channel.id,
                logo: channel.logo,
                group: channel.group,
              ));
              index = _channels.length - 1;
              widget.onStateChanged?.call();
            }
          }
        } else {
          if (_channels.length >= 35) _channels.removeLast();
          _channels.add(channel);
          index = _channels.length - 1;
          widget.onStateChanged?.call();
        }
      }
    }
    if (index >= 0) {
      await _playChannel(index);
    } else if (mounted) {
      setState(() => _message = 'Esta estação/canal não está a responder ou deixou de estar disponível.');
    }
  }

  bool get hasPlayer => _player != null && _selected >= 0 && _selected < _channels.length;
  List<_KMTvChannel> searchCatalog(String query, {required bool radios}) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const <_KMTvChannel>[];
    final source = radios ? _radioChannelsCache : _tvChannelsCache;
    return source.where((channel) => '${channel.name} ${channel.group}'.toLowerCase().contains(q)).take(12).toList();
  }
  Widget buildHomePreview(
    bool tv, {
    required void Function(_KMTvChannel channel, {required bool radios}) onOpen,
    required ValueChanged<bool> onViewAll,
  }) {
    Widget channelRow(String title, List<_KMTvChannel> items, bool radios) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: Row(children: [
            Expanded(child: Text(title, style: TextStyle(
              color: Colors.white, fontSize: tv ? 20 : 17, fontWeight: FontWeight.w900,
            ))),
            TextButton(
              onPressed: () => onViewAll(radios),
              child: const Text('Ver tudo', style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
        SizedBox(
          height: tv ? 86 : 76,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.take(12).length,
            separatorBuilder: (_, __) => const SizedBox(width: 9),
            itemBuilder: (_, i) {
              final channel = items[i];
              return _CardBtn(
                radius: 12,
                onTap: () => onOpen(channel, radios: radios),
                child: Container(
                  width: tv ? 220 : 175,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: kCardDark, borderRadius: BorderRadius.circular(12)),
                  child: Row(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: tv ? 56 : 48,
                        height: tv ? 56 : 48,
                        child: channel.logo.isEmpty
                            ? Icon(radios ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white54)
                            : CachedNetworkImage(
                                imageUrl: channel.logo,
                                fit: BoxFit.contain,
                                errorWidget: (_, __, ___) => Icon(radios ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white54),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(channel.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800))),
                  ]),
                ),
              );
            },
          ),
        ),
      ]);
    }

    if (_loading && _tvChannelsCache.isEmpty && _radioChannelsCache.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 22),
        child: Center(child: CircularProgressIndicator(color: kBluePrimary)),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 30),
      channelRow('TV', _tvChannelsCache, false),
      if (_tvChannelsCache.isNotEmpty && _radioChannelsCache.isNotEmpty)
        const SizedBox(height: 18),
      channelRow('Rádios', _radioChannelsCache, true),
    ]);
  }

  bool get hasSelection => _selected >= 0 && _selected < _channels.length;
  Future<void> stopPlayback() async {
    if (_fullScreen) await _returnToChannels();
    await _closeMiniPlayer();
  }

  Future<void> pauseForTab() async {
    if (_fullScreen) await _returnToChannels();
    final controller = _player;
    if (controller != null && controller.value.isInitialized &&
        controller.value.isPlaying) {
      await controller.pause();
      if (mounted) setState(() {});
      widget.onStateChanged?.call();
    }
  }

  Future<void> deactivateForTab() async {
    // A emissão continua ativa quando se navega para outro separador.
  }

    int _preferredChannelIndex() {
    String normalise(String value) =>
        value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    // CNN Portugal é o canal de entrada ao abrir a aba TV.
    // Se a playlist não disponibilizar CNN, recuar para o canal TVI principal.
    final cnnPortugal = _channels.indexWhere((channel) {
      final name = normalise(channel.name);
      return name == 'cnnportugal' || name.startsWith('cnnportugalhd');
    });
    if (cnnPortugal >= 0) return cnnPortugal;
    final tvi = _channels.indexWhere((channel) {
      final name = normalise(channel.name);
      return name == 'tvi' || name == 'tvihd';
    });
    return tvi >= 0 ? tvi : 0;
  }

Future<void> activateForTab() async {
    if (_isRadio) {
      if (_channels.isEmpty) return;
      if (_selected >= 0 && _selected < _channels.length) {
        final controller = _player;
        if (controller != null && controller.value.isInitialized && !controller.value.isPlaying) {
          await controller.play();
          if (mounted) setState(() {});
        }
      }
      return;
    }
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
    final preferred = _preferredChannelIndex();
    if (_player != null &&
        _selected == preferred &&
        _selected >= 0 &&
        _selected < _channels.length) {
      final controller = _player!;
      if (controller.value.isInitialized) {
        if (!controller.value.isPlaying) await controller.play();
        if (mounted) setState(() { _fullScreen = false; _controls = false; });
        await _syncSystemUiForTv();
        widget.onStateChanged?.call();
        return;
      }
    }
    // Retomar a mesma sessão/canal; só iniciar o canal preferido se ainda
    // não existir uma sessão TV guardada.
    await _playChannel(preferred);
  }
  Widget buildSharedMiniPlayer(bool tv) {
    final channel = _channels[_selected];
    final controller = _player;
    final ready = controller?.value.isInitialized == true;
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
                  child: ready ? FittedBox(fit: BoxFit.cover, child: SizedBox(
                    width: controller!.value.aspectRatio * 56, height: 56, child: VideoPlayer(controller)))
                    : const ColoredBox(color: Colors.black, child: Icon(Icons.live_tv_rounded, color: kBlueSoft)),
                )),
                const SizedBox(width: 10),
                Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                  const SizedBox(height: 2),
                  Text(_isRadio ? 'RÁDIO EM DIRETO · KM' : 'EM DIRETO · KM TV', style: const TextStyle(color: kBlueSoft, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
                ])),
                 IconButton(
                   tooltip: ready && controller!.value.isPlaying ? 'Pausar TV' : 'Retomar TV',
                   onPressed: !ready ? null : () async {
                     if (controller!.value.isPlaying) {
                       await controller.pause();
                     } else {
                       widget.onOpenTvTab?.call();
                       await controller.play();
                     }
                     if (mounted) setState(() {});
                     widget.onStateChanged?.call();
                   },
                   icon: Icon(
                     ready && controller!.value.isPlaying
                         ? Icons.pause_rounded : Icons.play_arrow_rounded,
                     color: Colors.white, size: 25,
                   ),
                 ),
                if (!tv) IconButton(tooltip: 'Fechar leitor', onPressed: stopPlayback, icon: const Icon(Icons.close_rounded, color: Colors.white60, size: 20)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
  @override
  void initState() {
    super.initState();
    KmPlaybackCoordinator.registerTvPlaybackStopper(_stopForMoviePlayback);
    // O OK do comando é tratado diretamente no foco do vídeo integrado.
    // Não dependemos apenas da ativação por toque do InkWell, que varia
    // entre comandos/Android TV e pode não disparar a rota fullscreen.
    _tvPreviewFocus.onKeyEvent = (_, event) {
      if (event is KeyDownEvent && _player?.value.isInitialized == true) {
        final key = event.logicalKey;
        final confirm = key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space;
        if (confirm) {
          unawaited(_openChannelFullscreen());
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    };
    _loadChannels();
    _channelRefreshTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      if (mounted) _loadChannels();
    });
  }
  @override
  void dispose() {
    KmPlaybackCoordinator.unregisterTvPlaybackStopper();
    _hideTimer?.cancel();
    _channelRefreshTimer?.cancel();
    _player?.dispose();
    _client.close();
    _tvPlayFocus.dispose();
    _tvPreviewFocus.dispose();
    super.dispose();
  }
  String _decode(String s) => s.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&apos;', "'").trim();

  // Só canais nacionais portugueses; exclui rádios, áudio e canais estrangeiros.
  bool _isPortugueseTvChannel(String name, String group, String url, String tvgId) {
    final n = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    return n.startsWith('tvi') || n.startsWith('vmaistvi') ||
        n.startsWith('vtvi') || n == 'cnn' || n == 'cnninternational' ||
        n.startsWith('cnnint') || n == 'cnnportugal' ||
        n.startsWith('cnnportugalhd');
  }

  bool _isRadioChannel(String name, String group) {
    final g = group.toLowerCase().replaceAll('á', 'a').replaceAll('ã', 'a')
        .replaceAll('é', 'e').replaceAll('ó', 'o');
    final n = name.toLowerCase().replaceAll('á', 'a').replaceAll('ã', 'a')
        .replaceAll('é', 'e').replaceAll('ó', 'o');
    return g.contains('radio') ||
        (g.trim().isEmpty && (n.contains('radio') ||
          RegExp(r'\b(fm|am)\b').hasMatch(n)));
  }


  String _normaliseRadioName(String value) => value.toLowerCase()
      .replaceAll('á', 'a').replaceAll('à', 'a').replaceAll('ã', 'a')
      .replaceAll('â', 'a').replaceAll('é', 'e').replaceAll('ê', 'e')
      .replaceAll('í', 'i').replaceAll('ó', 'o').replaceAll('õ', 'o')
      .replaceAll('ô', 'o').replaceAll('ú', 'u').replaceAll('ç', 'c')
      .replaceAll(RegExp(r'[^a-z0-9]'), '');

  int _radioPopularityRank(_KMTvChannel channel) {
    final name = _normaliseRadioName(channel.name);
    bool matches(List<String> aliases) => aliases.any((alias) =>
        name == alias || name == '${alias}fm' || name == '${alias}hd' ||
        name == '${alias}radio' || name == 'radio${alias}' ||
        name == 'radio${alias}fm');
    if (matches(const ['radiocomercial', 'comercial'])) return 0;
    if (matches(const ['megahits'])) return 1;
    if (matches(const ['m80'])) return 2;
    if (matches(const ['antena1'])) return 3;
    if (matches(const ['smoothfm', 'smooth'])) return 4;
    if (matches(const ['observador'])) return 5;
    return 99;
  }

  bool _isMainRadioStation(String name) {
    return _radioPopularityRank(_KMTvChannel(
      name: name, url: '', id: '', logo: '', group: '',
    )) < 6;
  }

  Future<bool> _isPlayableStream(_KMTvChannel channel) async {
    try {
      final request = http.Request('GET', Uri.parse(channel.url))
        ..headers.addAll({
          'Range': 'bytes=0-2047',
          'Accept': '*/*',
          'User-Agent': 'KM-TV/1.0',
        });
      final response = await _client.send(request).timeout(const Duration(seconds: 4));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.listen((_) {}).cancel();
        return false;
      }
      final contentType = (response.headers['content-type'] ?? '').toLowerCase();
      if (contentType.startsWith('audio/') || response.headers.containsKey('icy-name') || response.headers.containsKey('icy-metaint')) {
        await response.stream.listen((_) {}).cancel();
        return true;
      }
      if (contentType.contains('text/html') ||
          contentType.contains('application/json')) {
        await response.stream.listen((_) {}).cancel();
        return false;
      }
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(const Duration(seconds: 4))) {
        bytes.addAll(chunk);
        if (bytes.length >= 512) break;
      }
      if (bytes.isEmpty) return false;
      final sample = latin1.decode(bytes.take(512).toList(), allowInvalid: true)
        .trimLeft()
        .toLowerCase();
      if (sample.startsWith('<!doctype html') ||
          sample.startsWith('<html') ||
          sample.startsWith('<head')) return false;
      final isHls = sample.startsWith('#extm3u') ||
          contentType.contains('mpegurl') ||
          contentType.contains('vnd.apple');
      final isVideo = contentType.startsWith('video/') ||
          contentType.contains('octet-stream') ||
          contentType.contains('mp2t');
      return isHls || isVideo;
    } catch (_) {
      return false;
    }
  }

  void _canonicalizeRadioChannels(List<_KMTvChannel> channels) {
    final seenStations = <int>{};
    channels.removeWhere((channel) {
      final rank = _radioPopularityRank(channel);
      return rank >= 6 || !seenStations.add(rank);
    });
    const stationNames = <int, String>{
      0: 'Comercial',
      1: 'Mega Hits',
      2: 'M80',
      3: 'Antena 1',
      4: 'Smooth FM',
      5: 'Observador',
    };
    for (var i = 0; i < channels.length; i++) {
      final channel = channels[i];
      final canonicalName = stationNames[_radioPopularityRank(channel)];
      if (canonicalName == null) continue;
      channels[i] = _KMTvChannel(
        name: canonicalName,
        url: channel.url,
        id: channel.id,
        logo: channel.logo,
        group: channel.group,
      );
    }
  }

  Future<void> _validateRemainingChannels(
    List<_KMTvChannel> candidates, {
    required int displayLimit,
    required bool radioMode,
  }) async {
    final seenUrls = _channels.map((channel) => channel.url).toSet();
    final seenStations = _channels
        .map(_radioPopularityRank)
        .where((rank) => rank < 6)
        .toSet();
    const stationNames = <int, String>{
      0: 'Comercial',
      1: 'Mega Hits',
      2: 'M80',
      3: 'Antena 1',
      4: 'Smooth FM',
      5: 'Observador',
    };
    for (var start = 0; start < candidates.length; start += 10) {
      if (!mounted || _isRadio != radioMode ||
          _channels.length >= displayLimit) return;
      final batch = candidates.skip(start).take(10).toList();
      final checks = await Future.wait(batch.map(_isPlayableStream));
      if (!mounted || _isRadio != radioMode) return;
      final additions = <_KMTvChannel>[];
      for (var i = 0; i < batch.length; i++) {
        final channel = batch[i];
        if (!checks[i] || !seenUrls.add(channel.url)) continue;
        if (radioMode) {
          final rank = _radioPopularityRank(channel);
          if (rank >= 6 || !seenStations.add(rank)) continue;
          final canonicalName = stationNames[rank];
          if (canonicalName == null) continue;
          additions.add(_KMTvChannel(
            name: canonicalName,
            url: channel.url,
            id: channel.id,
            logo: channel.logo,
            group: channel.group,
          ));
        } else {
          additions.add(channel);
        }
      }
      if (additions.isNotEmpty) {
        setState(() {
          _channels.addAll(additions);
          if (radioMode) {
            _channels.sort((a, b) =>
                _radioPopularityRank(a).compareTo(_radioPopularityRank(b)));
          }
          if (_channels.length > displayLimit) {
            _channels.removeRange(displayLimit, _channels.length);
          }
        });
        widget.onStateChanged?.call();
      }
    }
  }

  Future<void> _loadChannels() async {
    if (mounted) setState(() { _loading = true; _message = null; });
    try {
      // Atualizar apenas a lista M3U de canais de TV e rádios.
      final playlistResponse = await _client.get(Uri.parse(_m3uUrl)).timeout(const Duration(seconds: 10));
      if (playlistResponse.statusCode < 200 || playlistResponse.statusCode >= 300) throw Exception('M3U HTTP error');
      final channels = <_KMTvChannel>[];
      final radioSearchCatalog = <_KMTvChannel>[];
      final tvSearchCatalog = <_KMTvChannel>[];
      String? name, id, logo, group;
      final playlist = utf8.decode(playlistResponse.bodyBytes, allowMalformed: true);
      for (final raw in const LineSplitter().convert(playlist)) {
        final line = raw.trim();
        if (line.startsWith('#EXTINF')) {
          String attr(String key) => RegExp('$key="([^"]*)"').firstMatch(line)?.group(1) ?? '';
          id = attr('tvg-id'); logo = attr('tvg-logo'); group = attr('group-title');
          name = line.contains(',') ? _decode(line.substring(line.lastIndexOf(',') + 1)) : 'Canal';
        } else if (line.isNotEmpty && !line.startsWith('#') && name != null) {
          final uri = Uri.tryParse(line);
          final validUrl = uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
          if (validUrl) {
            final item = _KMTvChannel(name: name!, url: line, id: id ?? '', logo: logo ?? '', group: group ?? '');
            final isRadio = _isRadioChannel(name!, group ?? '') && _isMainRadioStation(name!);
            if (isRadio) radioSearchCatalog.add(item);
            if (_isPortugueseTvChannel(name!, group ?? '', line, id ?? '')) tvSearchCatalog.add(item);
            final matches = _isRadio ? isRadio
                : _isPortugueseTvChannel(name!, group ?? '', line, id ?? '');
            if (matches) channels.add(item);
          }
          name = null; id = null; logo = null; group = null;
        }
      }
      if (_isRadio) {
        channels.sort((a, b) {
          final popularity = _radioPopularityRank(a).compareTo(_radioPopularityRank(b));
          if (popularity != 0) return popularity;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      }
      // CNN Portugal fica no topo; CNN Internacional fica no fim.
      int priority(_KMTvChannel channel) {
        final n = channel.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (n == 'cnnportugal' || n.startsWith('cnnportugalhd')) return 0;
        if (n == 'tvi' || n == 'tvihd') return 1;
        if (n.startsWith('tvi') || n.startsWith('vmaistvi') || n.startsWith('vtvi')) return 2;
        if (n == 'cnninternational' || n.startsWith('cnnint') || n == 'cnn') return 5;
        return 3;
      }

      if (!_isRadio) {
        channels.sort((a, b) {
          final p = priority(a).compareTo(priority(b));
          return p != 0 ? p : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
      }

      // Validar primeiro apenas o bloco prioritário. A lista aparece logo
      // que os canais essenciais estejam verificados; o restante é testado
      // em segundo plano para não bloquear a navegação da TV.
      final radioMode = _isRadio;
      final candidates = channels.take(80).toList();
      final displayLimit = radioMode ? 6 : 35;
      final playableChannels = <_KMTvChannel>[];
      var validatedCount = 0;
      while (validatedCount < candidates.length && playableChannels.isEmpty) {
        // Validate a small first wave so the TV list becomes interactive
        // as soon as the first working channels respond. Remaining sources
        // continue in background batches after the first playable result.
        final batchSize = radioMode ? 3 : 4;
        final batch = candidates.skip(validatedCount).take(batchSize).toList();
        if (batch.isEmpty) break;
        final checks = await Future.wait(batch.map(_isPlayableStream));
        for (var i = 0; i < batch.length; i++) {
          if (checks[i]) playableChannels.add(batch[i]);
        }
        validatedCount += batch.length;
      }
      if (radioMode) {
        _canonicalizeRadioChannels(playableChannels);
        playableChannels.sort((a, b) =>
            _radioPopularityRank(a).compareTo(_radioPopularityRank(b)));
      }
      if (playableChannels.length > displayLimit) {
        playableChannels.removeRange(displayLimit, playableChannels.length);
      }
      if (!mounted || _isRadio != radioMode) return;
      setState(() {
        _channels..clear()..addAll(playableChannels);
        _tvChannelsCache = tvSearchCatalog;
        _radioChannelsCache = radioSearchCatalog;
        _loading = false;
      });
      if (validatedCount < candidates.length &&
          playableChannels.length < displayLimit) {
        unawaited(_validateRemainingChannels(
          candidates.skip(validatedCount).toList(),
          displayLimit: displayLimit,
          radioMode: radioMode,
        ));
      }
      widget.onStateChanged?.call();
      if (_channels.isEmpty) {
        setState(() => _message = radioMode
            ? 'A lista foi recebida, mas não contém rádios reconhecíveis.'
            : 'A lista foi recebida, mas não contém canais reconhecíveis.');
        return;
      }

      return;
    } catch (_) {
      if (mounted) setState(() { _loading = false; _message = 'Não foi possível obter a lista de canais. Confirma a ligação e tenta novamente.'; });
    }
  }

  void _openFullscreenRoute(bool tv) {
    // O fullscreen tem de ser uma rota do Navigator raiz também quando a aba
    // TV é o ecrã principal (embedded=false). Caso contrário, a navegação da
    // página/shell permanece por cima ou por baixo do vídeo.
    if (_playerRouteOpen || !mounted) return;
    _playerRouteOpen = true;
    Navigator.of(context, rootNavigator: true).push<void>(PageRouteBuilder<void>(
      opaque: true,
      barrierColor: Colors.black,
      transitionDuration: tv ? Duration.zero : const Duration(milliseconds: 180),
      reverseTransitionDuration: tv ? Duration.zero : const Duration(milliseconds: 140),
      pageBuilder: (_, __, ___) => WillPopScope(
        onWillPop: _onBack,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: _playerView(tv),
        ),
      ),
      transitionsBuilder: (_, animation, __, child) =>
          tv ? child : FadeTransition(opacity: animation, child: child),
    )).then((_) {
      _playerRouteOpen = false;
      if (mounted && _fullScreen) setState(() { _fullScreen = false; _starting = false; _controls = true; });
      unawaited(_syncSystemUiForTv());
      // A Android TV mantém a orientação nativa; não pedir rotação ao sair.
      if (!widget.isTvDevice) {
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
      }
    });
    // Reforçar o modo imersivo depois de empilhar a rota: em alguns firmwares
    // Android TV a transição da página restaura as barras do sistema.
    if (tv) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky, overlays: []);
    }
  }

  Future<void> _playChannel(int index) async {
    if (index < 0 || index >= _channels.length) return;
    final failedChannel = _channels[index];
    widget.onPlaybackStarted?.call();
    final previous = _player;
    // A emissão permanece sempre na caixa integrada da aba TV, tanto no
    // telemóvel como na Android TV. Nunca altera a orientação do dispositivo.
    setState(() { _selected = index; _fullScreen = false; _starting = true; _controls = false; _message = null; });
    widget.onStateChanged?.call();
    await _syncSystemUiForTv();
    _player = null; await previous?.dispose();
    final controller = VideoPlayerController.networkUrl(Uri.parse(_channels[index].url), videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: false));
    _player = controller;
    try {
      await controller.initialize().timeout(const Duration(seconds: 18));
      if (!mounted || _player != controller) { await controller.dispose(); return; }
      await controller.setVolume(_muted ? 0 : 1);
      await controller.play();
      if (!mounted) return;
      setState(() => _starting = false); widget.onStateChanged?.call();
      _controls = false;
    } catch (_) {
      if (_player == controller) _player = null;
      await controller.dispose();
      if (mounted) {
        setState(() {
          _channels.removeWhere((channel) => identical(channel, failedChannel));
          _selected = -1;
          _starting = false;
          _message = 'A transmissão deixou de estar disponível e o canal foi ocultado.';
        });
        widget.onStateChanged?.call();
      }
    }
  }


  String _officialServiceUrl(_KMTvChannel channel) {
    final name = channel.name.toLowerCase().trim();
    if (name.contains('sic')) return 'https://opto.sic.pt/';
    if (name.contains('tvi')) return 'https://tviplayer.iol.pt/';
    if (name.contains('cmtv') || name.contains('cm tv')) return 'https://www.cm-tv.pt/';
    if (name == 'now' || name.contains('now canal')) return 'https://www.nowcanal.pt/';
    if (name.contains('rtp')) {
      if (RegExp(r'rtp\\s*2').hasMatch(name)) return 'https://www.rtp.pt/play/direto/rtp2';
      if (RegExp(r'rtp\\s*3').hasMatch(name)) return 'https://www.rtp.pt/play/direto/rtp3';
      return 'https://www.rtp.pt/play/direto/rtp1';
    }
    return 'https://www.rtp.pt/play/';
  }

  Future<void> _openOfficialService() async {
    if (_selected < 0 || _selected >= _channels.length) return;
    final url = _officialServiceUrl(_channels[_selected]);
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
    if (mounted) setState(() { _fullScreen = false; _starting = false; _controls = false; _message = null; });
    if (_playerRouteOpen && Navigator.of(context, rootNavigator: true).canPop()) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    try {
      await _syncSystemUiForTv();
    } catch (_) {}
    // A orientação da Android TV não deve ser alterada ao fechar o fullscreen.
    if (!widget.isTvDevice) {
      try {
        await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
      } catch (_) {}
    }
  }
  Future<void> _closeMiniPlayer() async {
    _hideTimer?.cancel();
    final old = _player; _player = null;
    if (mounted) setState(() { _selected = -1; _starting = false; _message = null; });
    widget.onStateChanged?.call();
    await old?.dispose();
  }
  Future<bool> _onBack() async { if (_fullScreen) { await _returnToChannels(); return false; } return true; }
  void _scheduleHide() {
    _hideTimer?.cancel();
    // Em TV e ecrãs horizontais, os controlos ocultam-se após cinco
    // segundos sem interação enquanto a emissão continua a reproduzir.
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _fullScreen && _player?.value.isPlaying == true) {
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

  KeyEventResult _handleRemoteMediaKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final controller = _player;
    if (controller == null || !controller.value.isInitialized) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      unawaited(controller.value.isPlaying ? controller.pause() : controller.play());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlay) {
      if (!controller.value.isPlaying) unawaited(controller.play());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.mediaStop) {
      if (controller.value.isPlaying) unawaited(controller.pause());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.mediaRewind) {
      final duration = controller.value.duration;
      if (duration > Duration.zero) {
        final delta = key == LogicalKeyboardKey.mediaFastForward
            ? const Duration(seconds: 30)
            : const Duration(seconds: -10);
        final target = controller.value.position + delta;
        final clamped = target < Duration.zero
            ? Duration.zero
            : target > duration ? duration : target;
        unawaited(controller.seekTo(clamped));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final tv = widget.isTvDevice;
    final wide = tv || widget.wideLayout;
    return WillPopScope(
      onWillPop: _fullScreen ? _onBack : (widget.embedded ? () async => true : _onBack),
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _handleRemoteMediaKey,
        child: Scaffold(
        backgroundColor: Colors.transparent,
        body: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: SafeArea(
            child: (_fullScreen && !widget.embedded) ? _playerView(tv) : _channelMenu(wide),
          ),
        ),
        ),
      ),
    );
  }

  Widget _channelMenu(bool tv) {
    final allMatching = List<_KMTvChannel>.from(_channels);
    final shown = allMatching;
    final hasPlayer = _player != null && _selected >= 0 && _selected < _channels.length;
    final playlist = _channelPlaylist(shown, tv);

    Widget modeButton({required bool radios}) {
      final active = _isRadio == radios;
      return OutlinedButton.icon(
        onPressed: () => unawaited(radios ? showRadios() : showTv()),
        style: OutlinedButton.styleFrom(
          foregroundColor: active ? Colors.white : Colors.white70,
          backgroundColor: active ? kBluePrimary.withOpacity(0.20) : Colors.white.withOpacity(0.035),
          side: BorderSide(
            color: active ? kBlueSoft : Colors.white.withOpacity(0.18),
            width: active ? 1.8 : 1,
          ),
          padding: EdgeInsets.symmetric(horizontal: tv ? 20 : 14, vertical: tv ? 13 : 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
        icon: Icon(radios ? Icons.radio_rounded : Icons.live_tv_rounded, size: tv ? 21 : 18),
        label: Text(radios ? 'Rádio' : 'Televisão',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: tv ? 15 : 13)),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        if (!widget.radioMode)
          Padding(
            padding: EdgeInsets.fromLTRB(tv ? 30 : 12, 4, tv ? 30 : 12, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                modeButton(radios: false),
                const SizedBox(width: 10),
                modeButton(radios: true),
              ],
            ),
          ),
        if (_loading && _channels.isNotEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 30),
            child: LinearProgressIndicator(
              minHeight: 2,
              color: kBluePrimary,
              backgroundColor: Colors.white10,
            ),
          ),
        Expanded(
          child: _loading && _channels.isEmpty
            ? const Center(child: CircularProgressIndicator(color: kBluePrimary))
            : _channels.isEmpty
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_isRadio ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white38, size: 44),
                    const SizedBox(height: 12),
                    Text(_message ?? (_isRadio ? 'Não foram encontradas rádios nesta lista.' : 'Não foram encontrados canais nesta lista.'),
                      textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                    const SizedBox(height: 16),
                    FilledButton.icon(onPressed: _loadChannels,
                      icon: const Icon(Icons.refresh_rounded), label: const Text('Tentar novamente')),
                  ]),
                ))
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
                              : _isRadio
                                  ? _radioIdlePanel(true)
                                  : const Center(child: CircularProgressIndicator(color: kBluePrimary)),
                          ),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Text(_isRadio ? 'RÁDIO' : 'TELEVISÃO', style: TextStyle(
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
        final selected = index == _selected;
        return Focus(
          canRequestFocus: true,
          skipTraversal: false,
          onFocusChange: (focused) {
            if (focused) _ensureFocusedItemVisible(context);
          },
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.select ||
                    event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                    event.logicalKey == LogicalKeyboardKey.gameButtonA ||
                    event.logicalKey == LogicalKeyboardKey.space)) {
              unawaited(_playChannel(index));
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Builder(builder: (context) {
            final focused = Focus.of(context).hasFocus;
            return InkWell(
              onTap: () => _playChannel(index),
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
                          errorWidget: (_, __, ___) => Icon(_isRadio ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white60))
                      : Icon(_isRadio ? Icons.radio_rounded : Icons.live_tv_rounded, color: Colors.white60),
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
                      Text(_isRadio ? 'Emissão de rádio' : 'Emissão em direto',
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
    if (_isRadio) return;
    // Ecrã completo por OK/comando na Android TV e por toque em tablets.
    // Os telemóveis mantêm o comportamento integrado habitual.
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    if (!widget.isTvDevice && !widget.wideLayout && !tablet) return;
    if (!mounted || _fullScreen || _playerRouteOpen ||
        _selected < 0 || _selected >= _channels.length ||
        _player?.value.isInitialized != true) return;

    final cleanFullscreen = widget.isTvDevice ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    setState(() {
      _fullScreen = true;
      // TV e qualquer ecrã horizontal entram em fullscreen só com vídeo.
      _controls = !cleanFullscreen;
    });

    // Android TV já trabalha em landscape. Uma chamada de orientação pode
    // falhar ou atrasar em alguns firmwares de TV; nunca pode impedir a rota.
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {}

    if (!mounted || !_fullScreen) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_fullScreen) return;
    _openFullscreenRoute(cleanFullscreen);
  }

  Widget _radioIdlePanel(bool tv) {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withOpacity(0.10)),
          gradient: const LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xFF241018), Color(0xFF090909), Color(0xFF120B0E)],
          ),
        ),
        child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.radio_rounded, color: Colors.white.withOpacity(0.72), size: tv ? 64 : 48),
          const SizedBox(height: 13),
          const Text('ESCOLHE UMA RÁDIO',
            style: TextStyle(color: Colors.white70, fontSize: 11,
              fontWeight: FontWeight.w900, letterSpacing: 1.1)),
          const SizedBox(height: 12),
          const _RadioWaveform(active: false),
        ])),
      ),
    );
  }

  Widget _radioPlayerPanel(bool tv) {
    final channel = _channels[_selected];
    final controller = _player;
    final ready = controller?.value.isInitialized == true;
    final playing = ready && controller!.value.isPlaying;
    final logo = channel.logo;

    // A rádio ocupa a mesma coluna e proporção do preview TV.
    // Como é áudio, OK/toque pausa ou retoma em vez de abrir fullscreen.
    return InkWell(
      focusNode: tv ? _tvPreviewFocus : null,
      autofocus: tv,
      onTap: !ready ? null : () async {
        if (playing) {
          await controller!.pause();
        } else {
          await controller!.play();
        }
        if (mounted) setState(() {});
        widget.onStateChanged?.call();
      },
      borderRadius: BorderRadius.circular(16),
      child: Builder(builder: (focusContext) {
        final focused = Focus.of(focusContext).hasFocus;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF080808),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: focused ? kBlueSoft : kBluePrimary.withOpacity(0.42),
                    width: focused ? 2.4 : 1.2,
                  ),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF241018), Color(0xFF090909), Color(0xFF120B0E)],
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      top: 16,
                      left: 18,
                      child: Row(children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: playing ? const Color(0xFF35D07F) : Colors.white38,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Text(
                          playing ? 'EM EMISSÃO' : 'RÁDIO KM',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ]),
                    ),
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: tv ? 232 : 188,
                            height: tv ? 148 : 120,
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.48),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: kBlueSoft.withOpacity(0.32), width: 1.2),
                              boxShadow: [
                                BoxShadow(color: kBluePrimary.withOpacity(0.16), blurRadius: 24, spreadRadius: 1),
                              ]
                            ),
                            child: logo.isNotEmpty
                                ? CachedNetworkImage(
                                    imageUrl: logo,
                                    fit: BoxFit.contain,
                                    errorWidget: (_, __, ___) => Icon(
                                      Icons.radio_rounded,
                                      color: Colors.white70,
                                      size: tv ? 52 : 44,
                                    ),
                                  )
                                : Icon(
                                    Icons.radio_rounded,
                                    color: Colors.white70,
                                    size: tv ? 52 : 44,
                                  ),
                          ),
                          const SizedBox(height: 17),
                          _RadioWaveform(active: playing),
                        ],
                      ),
                    ),
                    if (_starting)
                      const Center(child: CircularProgressIndicator(color: kBluePrimary)),
                    Positioned(
                      right: 16,
                      bottom: 13,
                      child: Icon(
                        playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_fill_rounded,
                        color: ready ? Colors.white : Colors.white38,
                        size: tv ? 38 : 32,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: tv ? 16 : 14,
              ),
            ),
            const SizedBox(height: 3),
            const Text(
              'Emissão em direto',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white60, fontSize: 10),
            ),
          ],
        );
      }),
    );
  }
  Widget _miniChannelPlayer(bool tv) {
    if (_isRadio) return _radioPlayerPanel(tv);
    final touchFullscreen = tv || widget.wideLayout ||
        MediaQuery.sizeOf(context).shortestSide >= 600;
    final channel = _channels[_selected];
    final controller = _player;
    final ready = controller?.value.isInitialized == true;
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            focusNode: tv ? _tvPreviewFocus : null,
            autofocus: tv,
            // O toque/clique no vídeo TV é tratado por um GestureDetector
            // próprio; o comando OK continua a ser tratado pelo FocusNode.
            onTap: touchFullscreen
                ? (ready ? () => unawaited(_openChannelFullscreen()) : null)
                : () async {
                    if (!ready) return;
                    if (controller!.value.isPlaying) {
                      await controller.pause();
                    } else {
                      await controller.play();
                    }
                    if (mounted) setState(() {});
                    widget.onStateChanged?.call();
                  },
            borderRadius: BorderRadius.circular(16),
            child: Builder(builder: (focusContext) {
              final focused = Focus.of(focusContext).hasFocus;
              return AspectRatio(
              // A emissão usa a proporção real do stream em todos os telefones.
              // O formato quadrado é exclusivo das capas do leitor musical.
              aspectRatio: ready && controller!.value.aspectRatio > 0
                  ? controller.value.aspectRatio
                  : 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: const Color(0xFF080808),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: focused ? kBlueSoft : kBluePrimary.withOpacity(0.42),
                    width: focused ? 2.4 : 1.2,
                  ),
                ),
                child: Stack(fit: StackFit.expand, children: [
                  if (ready)
                    FittedBox(
                      fit: BoxFit.contain,
                      child: SizedBox(
                        width: controller!.value.size.width,
                        height: controller.value.size.height,
                        child: VideoPlayer(controller),
                      ),
                    )
                  else
                    const Center(child: Icon(Icons.live_tv_rounded, color: Colors.white54, size: 42)),
                ]),
              ),
              );
            }),
          ),
          const SizedBox(height: 9),
          Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(channel.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: tv ? 16 : 14)),
              const SizedBox(height: 3),
              const Text('Emissão em direto', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 10)),
            ])),
          ]),
        ],
      );
  }

  Widget _playerView(bool tv) {
    final cleanFullscreen = tv ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final tapReturnsToPreview = cleanFullscreen || widget.wideLayout ||
        MediaQuery.sizeOf(context).shortestSide >= 600;
    final channel = _channels[_selected]; final c = _player;
    final ready = c?.value.isInitialized == true; final playing = ready && c!.value.isPlaying;
    return Focus(autofocus: true, onKeyEvent: (_, event) {
      if (event is KeyDownEvent) {
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.mediaPlayPause) {
          if (ready) unawaited(playing ? c!.pause() : c!.play());
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.mediaPlay) {
          if (ready && !playing) unawaited(c!.play());
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.mediaPause ||
            key == LogicalKeyboardKey.mediaStop) {
          if (ready && playing) unawaited(c!.pause());
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.mediaFastForward ||
            key == LogicalKeyboardKey.mediaRewind) {
          // Live TV streams do not expose a seekable timeline.
          return KeyEventResult.handled;
        }
        final confirm = key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.gameButtonA ||
            key == LogicalKeyboardKey.space;
        if (confirm) {
          // OK mantém a emissão em fullscreen; é o botão Back que regressa
          // à lista sem interromper a reprodução.
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowRight ||
            key == LogicalKeyboardKey.arrowLeft) {
          if (cleanFullscreen && !_controls) {
            return KeyEventResult.handled;
          }
          if (!cleanFullscreen) {
            _changeChannel(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
            return KeyEventResult.handled;
          }
        }
        if ((key == LogicalKeyboardKey.arrowUp ||
             key == LogicalKeyboardKey.arrowDown) &&
            cleanFullscreen && !_controls) {
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack ||
            key == LogicalKeyboardKey.browserBack) {
          _returnToChannels();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored;
    }, child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        // Um toque no vídeo regressa imediatamente ao tamanho normal.
        unawaited(_returnToChannels());
      },
      child: Stack(fit: StackFit.expand, children: [
      if (ready) Positioned.fill(
        child: ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: c!.value.size.width,
              height: c.value.size.height,
              child: VideoPlayer(c),
            ),
          ),
        ),
      ) else if (!tv) const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      if (_starting && !tv) const Center(child: CircularProgressIndicator(color: kBluePrimary)),
      // Ecrã inteiro da Android TV sem qualquer sobreposição de controlos.
      // Tablet mantém a apresentação tátil temporária.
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
            const Text('EM DIRETO · KM TV', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
          IconButton(onPressed: () => _changeChannel(-1), icon: const Icon(Icons.skip_previous, color: Colors.white)),
          IconButton(onPressed: () => _changeChannel(1), icon: const Icon(Icons.skip_next_rounded, color: Colors.white)),
          IconButton(
            tooltip: _muted ? 'Ativar som' : 'Silenciar',
            onPressed: () async {
              _muted = !_muted;
              await c?.setVolume(_muted ? 0 : 1);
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
            onPressed: () { if (ready) { playing ? c!.pause() : c!.play(); } _revealControls(); },
            icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_fill, color: Colors.white)), 
          IconButton(iconSize: tv ? 46 : 38, onPressed: () => _changeChannel(1), icon: const Icon(Icons.chevron_right, color: Colors.white)),
        ]),
        Padding(padding: EdgeInsets.fromLTRB(20, 10, 20, tv ? 26 : 16), child: Row(children: [
          const Expanded(child: Text('KM TV', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white70))),
          Text('${_selected + 1} / ${_channels.length}', style: const TextStyle(color: Colors.white54)),
        ])),
      ])),
      if (_message != null && (!cleanFullscreen || _controls)) Positioned(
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