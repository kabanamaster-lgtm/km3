class KMTrack {
  final String title;
  final String artist;
  final String coverUrl;
  final bool isShort;
  final String category;
  final int viewCount;
  String? youtubeVideoId;

  KMTrack({
    required this.title,
    required this.artist,
    required this.coverUrl,
    required this.isShort,
    this.category = 'Chart',
    this.viewCount = 0,
    this.youtubeVideoId,
  });
}

class KMPlaylist {
  final String id;
  final String name;
  final String subtitle;
  final String coverUrl;
  final List<KMTrack> tracks;

  KMPlaylist({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.coverUrl,
    required this.tracks,
  });
}
