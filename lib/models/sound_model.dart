import '../utils/time_util.dart';

/// Task 58 — TikTok-style sounds. One row of the `sounds` table.
///
/// kind:
///  - 'library'  → curated/admin music (mirrors a `bgm_tracks` row)
///  - 'original' → audio of a published reel, attributed to its creator
class SoundModel {
  final String id;
  final String title;
  final String kind; // 'library' | 'original'
  final String? sourcePostId;
  final String? authorUid;
  final String? authorName;
  final String? authorUsername;
  final String? authorImage;
  final String audioUrl;
  final int durationSeconds;
  final int usesCount;
  final DateTime createdAt;

  const SoundModel({
    required this.id,
    required this.title,
    required this.kind,
    this.sourcePostId,
    this.authorUid,
    this.authorName,
    this.authorUsername,
    this.authorImage,
    required this.audioUrl,
    this.durationSeconds = 0,
    this.usesCount = 0,
    required this.createdAt,
  });

  bool get isOriginal => kind == 'original';

  factory SoundModel.fromSupabase(Map<String, dynamic> m) {
    return SoundModel(
      id: (m['id'] ?? '').toString(),
      title: (m['title'] ?? 'Original audio') as String,
      kind: (m['kind'] ?? 'original') as String,
      sourcePostId: m['source_post_id']?.toString(),
      authorUid: m['author_uid']?.toString(),
      authorName: (m['author_name'] ?? 'Writer') as String,
      authorUsername: m['author_username']?.toString(),
      authorImage: m['author_image']?.toString(),
      audioUrl: (m['audio_url'] ?? '') as String,
      durationSeconds: (m['duration_seconds'] as num?)?.toInt() ?? 0,
      usesCount: (m['uses_count'] as num?)?.toInt() ?? 0,
      createdAt: TimeUtil.parseSupabaseTs(m['created_at']),
    );
  }

  /// Attribution line shown on the sound page, e.g. "Original sound • @fahad".
  String get attribution {
    if (kind == 'library') {
      return authorName != null && authorName!.isNotEmpty
          ? authorName!
          : 'Shabdika Music';
    }
    final uname = (authorUsername != null && authorUsername!.isNotEmpty)
        ? '@${authorUsername}'
        : (authorName ?? 'Writer');
    return 'Original sound • $uname';
  }
}
