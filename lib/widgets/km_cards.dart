import 'package:flutter/material.dart';
import '../models/km_track.dart';

const Color kPinkPrimary = Color(0xFFFF2E93);
const Color kPinkSoft = Color(0xFFFF79B0);
const Color kBgBlack = Color(0xFF09090C);
const Color kCardDark = Color(0xFF14131A);

BoxDecoration buildKMCoverGlowDecoration({
  required bool active,
  required double radius,
}) {
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: active ? kPinkPrimary : kPinkSoft.withOpacity(0.35),
      width: active ? 2.0 : 1.0,
    ),
    boxShadow: [
      BoxShadow(
        color: kPinkPrimary.withOpacity(active ? 0.55 : 0.22),
        blurRadius: active ? 22 : 14,
        spreadRadius: active ? 1.5 : 0,
      ),
    ],
  );
}

Widget buildKMNavButton({
  required String label,
  required bool isSelected,
  required VoidCallback onPressed,
}) {
  return Focus(
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: isSelected ? kPinkPrimary.withOpacity(0.18) : Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isSelected ? kPinkPrimary : Colors.transparent,
        ),
        boxShadow: isSelected
            ? [
                BoxShadow(
                  color: kPinkPrimary.withOpacity(0.35),
                  blurRadius: 12,
                ),
              ]
            : null,
      ),
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
        onPressed: onPressed,
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : Colors.white60,
            fontSize: 14,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    ),
  );
}

Widget buildKMShortsCarousel({
  required String sectionTitle,
  required List<KMTrack> items,
  required KMTrack? currentTrack,
  required String emptyMessage,
  required void Function(int index) onSelectIndex,
}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
    decoration: BoxDecoration(
      color: kCardDark,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: kPinkPrimary.withOpacity(0.18)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                sectionTitle,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ),
            if (items.isNotEmpty)
              Text(
                '${items.length} Shorts',
                style: const TextStyle(
                  color: kPinkSoft,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
              emptyMessage,
              style: const TextStyle(color: Colors.white54, fontSize: 13),
            ),
          )
        else
          SizedBox(
            height: 244,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                final isPlaying = currentTrack == item;
                return Focus(
                  child: Container(
                    width: 126,
                    margin: const EdgeInsets.only(right: 12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => onSelectIndex(index),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AspectRatio(
                            aspectRatio: 9 / 16,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Container(
                                  decoration: buildKMCoverGlowDecoration(
                                    active: isPlaying,
                                    radius: 12,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(11),
                                    child: Image.network(
                                      item.coverUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) =>
                                          Container(color: Colors.white12),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.72),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: isPlaying
                                            ? kPinkPrimary
                                            : Colors.white24,
                                      ),
                                    ),
                                    child: Icon(
                                      isPlaying
                                          ? Icons.equalizer
                                          : Icons.play_arrow_rounded,
                                      size: 14,
                                      color: isPlaying
                                          ? kPinkPrimary
                                          : Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: isPlaying ? kPinkSoft : Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            item.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11,
                            ),
                          ),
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
}

Widget buildSpotifyPlaylistGrid({
  required List<KMPlaylist> playlists,
  required KMPlaylist? selectedPlaylist,
  required void Function(KMPlaylist playlist) onSelectPlaylist,
}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: kCardDark,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: kPinkPrimary.withOpacity(0.18)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Escolhe um Chart ou Playlist',
          style: TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Toca num botão para abrir todas as músicas dessa lista',
          style: TextStyle(
            color: Colors.white54,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: playlists.map((playlist) {
            final bool isSelected = selectedPlaylist?.id == playlist.id;
            return Focus(
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => onSelectPlaylist(playlist),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? kPinkPrimary.withOpacity(0.24)
                        : const Color(0xFF1A1822),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: isSelected ? kPinkPrimary : Colors.white16,
                      width: isSelected ? 1.5 : 1,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: kPinkPrimary.withOpacity(0.28),
                              blurRadius: 12,
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.network(
                          playlist.coverUrl,
                          width: 24,
                          height: 24,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            width: 24,
                            height: 24,
                            color: Colors.white12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        playlist.name,
                        style: TextStyle(
                          color: isSelected ? Colors.white : Colors.white70,
                          fontSize: 13,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    ),
  );
}

Widget buildPlaylistTracksList({
  required KMPlaylist playlist,
  required KMTrack? currentTrack,
  required void Function(int index) onSelectTrack,
}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: kCardDark,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: kPinkPrimary.withOpacity(0.18)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: buildKMCoverGlowDecoration(
                active: true,
                radius: 10,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: Image.network(
                  playlist.coverUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                      Container(color: Colors.white10),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    playlist.name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${playlist.subtitle} • ${playlist.tracks.length} faixas disponíveis',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
            if (playlist.tracks.isNotEmpty)
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: kPinkPrimary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
                onPressed: () => onSelectTrack(0),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text(
                  'Tocar tudo',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: playlist.tracks.length,
          itemBuilder: (context, index) {
            final track = playlist.tracks[index];
            final bool isPlaying = currentTrack == track;
            return Focus(
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 5),
                decoration: BoxDecoration(
                  color: isPlaying
                      ? const Color(0xFF241420)
                      : const Color(0xFF1A1822),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isPlaying ? kPinkPrimary : Colors.white10,
                  ),
                ),
                child: ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 22,
                        child: Text(
                          '${index + 1}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: isPlaying ? kPinkPrimary : Colors.white38,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 48,
                        height: 48,
                        decoration: buildKMCoverGlowDecoration(
                          active: isPlaying,
                          radius: 8,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: Image.network(
                            track.coverUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                Container(color: Colors.white10),
                          ),
                        ),
                      ),
                    ],
                  ),
                  title: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isPlaying ? kPinkSoft : Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  subtitle: Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                    ),
                  ),
                  trailing: Icon(
                    isPlaying ? Icons.equalizer : Icons.play_circle_fill,
                    size: 26,
                    color: isPlaying ? kPinkPrimary : kPinkSoft,
                  ),
                  onTap: () => onSelectTrack(index),
                ),
              ),
            );
          },
        ),
      ],
    ),
  );
}
