// Task 55 — Admin-managed Background Music catalog.
//
// The 17 hardcoded Kevin MacLeod demo tracks are GONE (catalog + Storage).
// The live catalog now lives in the `bgm_tracks` table — managed by the
// admin from the Admin Dashboard → "Background Music" — and the audio files
// play from Supabase Storage (post_media/bgm/<category>/...).
// This file keeps the shared models + suggested category list that the
// picker sheet, the admin manager and the mixer all build on.

/// One admin-added background music track (a row of `bgm_tracks`).
class BgmTrack {
  final String id;
  final String title;
  final String artist; // optional
  final String category;
  final String url; // public playback URL (post_media bucket)
  final String storagePath; // path inside post_media (used for deletion)
  final int durationSec;
  final int fileSizeBytes;
  final int sortOrder;
  final DateTime createdAt;

  const BgmTrack({
    required this.id,
    required this.title,
    this.artist = '',
    required this.category,
    required this.url,
    required this.storagePath,
    this.durationSec = 0,
    this.fileSizeBytes = 0,
    this.sortOrder = 0,
    required this.createdAt,
  });

  factory BgmTrack.fromSupabase(Map<String, dynamic> m) {
    final path = (m['file_path'] ?? m['storage_path'] ?? '') as String;
    final directUrl = (m['public_url'] ?? '') as String;
    return BgmTrack(
      id: (m['id'] ?? '').toString(),
      title: (m['title'] ?? 'Untitled') as String,
      artist: (m['artist'] ?? '') as String,
      category: (m['category'] ?? 'Other') as String,
      url: directUrl.isNotEmpty
          ? directUrl
          : bgmPublicUrlFromPath(path), // legacy rows without public_url
      storagePath: path,
      durationSec: (m['duration_seconds'] as num?)?.toInt() ?? 0,
      fileSizeBytes: (m['file_size_bytes'] as num?)?.toInt() ?? 0,
      sortOrder: (m['sort_order'] as num?)?.toInt() ?? 0,
      createdAt:
          DateTime.tryParse('${m['created_at'] ?? ''}')?.toUtc() ??
              DateTime.now().toUtc(),
    );
  }
}

/// Deterministic public URL for a path inside the public post_media bucket —
/// used as a fallback when a row predates the public_url column.
String bgmPublicUrlFromPath(String path) =>
    'https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/$path';

/// Chip suggestions in the picker + admin form (admin can type any new
/// category as well — the catalog is fully dynamic).
const List<String> kBgmSuggestedCategories = [
  'Happy',
  'Love',
  'Sad',
  'Calm',
  'Energy',
  'Funny',
  'Devotional',
  'Other',
];

String bgmCategoryEmoji(String category) {
  switch (category.toLowerCase()) {
    case 'happy':
      return '😄';
    case 'love':
      return '❤️';
    case 'sad':
      return '🌧️';
    case 'calm':
      return '🌙';
    case 'energy':
      return '⚡';
    case 'funny':
      return '🎪';
    case 'devotional':
      return '🪔';
    default:
      return '🎵';
  }
}

/// What the user picked in the BGM picker sheet.
class BgmSelection {
  /// Display name (track title or custom file name).
  final String title;

  /// Remote track URL (null when a custom local file is used).
  final String? url;

  /// Custom local music file path (user's own upload).
  final String? localPath;

  /// Track duration in seconds (0 = unknown — the mixer then probes it).
  final int durationSec;

  /// Voice volume multiplier (0.0 - 2.0, 1.0 = original recording).
  final double voiceVolume;

  /// Music volume multiplier (0.0 - 2.0).
  final double musicVolume;

  final bool isCustom;

  /// Sounds-table row this selection maps to (library sounds only).
  /// Original reel sounds get created server-side on publish.
  final String? soundId;

  const BgmSelection({
    required this.title,
    this.url,
    this.localPath,
    this.durationSec = 0,
    this.voiceVolume = 1.0,
    this.musicVolume = 0.35,
    this.isCustom = false,
    this.soundId,
  });

  BgmSelection copyWith({double? voiceVolume, double? musicVolume, String? soundId}) {
    return BgmSelection(
      title: title,
      url: url,
      localPath: localPath,
      durationSec: durationSec,
      voiceVolume: voiceVolume ?? this.voiceVolume,
      musicVolume: musicVolume ?? this.musicVolume,
      isCustom: isCustom,
      soundId: soundId ?? this.soundId,
    );
  }
}
