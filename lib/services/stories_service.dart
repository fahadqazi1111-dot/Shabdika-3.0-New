import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Stories service (Phase 3).
///
///   • 24-hour text stories on themed backgrounds, optional post link
///   • Grouped feed (own group first, then unviewed, then viewed)
///   • Views + one-emoji reactions per story, author-only viewers list
///
/// All authorization lives SERVER-SIDE (see migration
/// 20261027000001_shabdika_20_phase3_stories.sql). This service is a thin
/// client over audited RPCs; counters and expiry are maintained in the
/// database, so the client only renders what the feed returns.
///
/// No realtime: the feed is fetched on open + pull refresh.
/// ─────────────────────────────────────────────────────────────────────────

/// Clean, user-presentable error for failed RPC calls.
class StoriesException implements Exception {
  final String message;
  StoriesException(this.message);
  @override
  String toString() => message;
}

class StoriesService {
  StoriesService._();
  static final StoriesService instance = StoriesService._();

  SupabaseClient get _sb => Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  // Short-TTL cache of the grouped story feed. The tray AND any profile
  // screen open in the same minute share ONE RPC call instead of firing a
  // duplicate get_stories_feed per widget — cheaper and snappier profile
  // opens (the ring state renders from cache immediately).
  List<StoryGroupModel>? _feedCache;
  DateTime? _feedCacheAt;
  static const Duration _feedTtl = Duration(seconds: 30);

  void _invalidateFeed() {
    _feedCache = null;
    _feedCacheAt = null;
  }

  /// Theme keys a story background can use — the UI maps these to colors.
  static const List<String> backgroundKeys = [
    'midnight',
    'sunset',
    'rose',
    'forest',
    'ocean',
    'amber',
    'slate',
    'plum',
  ];

  static const int maxContentLength = 500;

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);

  static List<Map<String, dynamic>> _rowsOf(dynamic res) {
    if (res is List) {
      return res.map(_mapOf).whereType<Map<String, dynamic>>().toList();
    }
    return const [];
  }

  /// Wrap RPC calls → surface Postgrest message as StoriesException.
  /// Returns dynamic (void RPCs come back null; json RPCs come back
  /// List/Map), so callers never need risky casts.
  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) async {
    try {
      return params.isEmpty
          ? await _sb.rpc(fn)
          : await _sb.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      throw StoriesException(_friendly(e.message));
    } catch (e) {
      debugPrint('StoriesService.$fn: $e');
      throw StoriesException('Something went wrong. Please try again.');
    }
  }

  String _friendly(String? raw) {
    final m = (raw ?? '').trim();
    if (m.isEmpty) return 'Something went wrong. Please try again.';
    // Postgres raises as 'Story cannot be empty' etc. — strip prefix noise.
    final clean =
        m.replaceFirst(RegExp(r'^exception:\s*', caseSensitive: false), '');
    final lower = clean.toLowerCase();
    if (lower.contains('permission denied')) {
      return 'You do not have permission to do that.';
    }
    if (lower.contains('not authenticated') || lower.contains('jwt')) {
      return 'Please sign in to continue.';
    }
    if (lower.contains('could not find the function') ||
        lower.contains('does not exist') ||
        lower.contains('schema cache')) {
      return 'Stories are not available yet. Please try again later.';
    }
    return clean;
  }

  // ═════════════════════════════════════════════════════════════════════════
  // STORIES
  // ═════════════════════════════════════════════════════════════════════════

  /// Active stories grouped by author — own group first, then unviewed
  /// groups by newest, then viewed groups by newest (server-ordered).
  /// Served from a 30 s in-memory cache when fresh.
  Future<List<StoryGroupModel>> fetchStoryFeed() async {
    final cached = _feedCache;
    final at = _feedCacheAt;
    if (cached != null && at != null && DateTime.now().difference(at) < _feedTtl) {
      return cached;
    }
    final res = await _rpc('get_stories_feed', const <String, dynamic>{});
    final groups = _rowsOf(res).map(StoryGroupModel.fromMap).toList();
    _feedCache = groups;
    _feedCacheAt = DateTime.now();
    return groups;
  }

  /// The active story group of ONE user (or null). Convenience wrapper over
  /// the cached feed — used by the profile screen for the story ring.
  Future<StoryGroupModel?> fetchStoryGroupFor(String uid) async {
    try {
      final groups = await fetchStoryFeed();
      for (final g in groups) {
        if (g.authorUid == uid) return g;
      }
    } catch (_) {
      // Silent — the profile must never fail because of the story ring.
    }
    return null;
  }

  /// Post a 24-hour story. Returns the new story id.
  Future<String> createStory({
    required String content,
    String backgroundKey = 'midnight',
    String? linkPostId,
  }) async {
    if (content.trim().isEmpty) {
      throw StoriesException('Story cannot be empty');
    }
    if (content.trim().length > maxContentLength) {
      throw StoriesException(
          'Story too long (max $maxContentLength characters)');
    }
    if (!backgroundKeys.contains(backgroundKey)) {
      throw StoriesException('Invalid background');
    }
    final res = await _rpc('create_story', {
      'p_content': content,
      'p_background_key': backgroundKey,
      'p_link_post_id': linkPostId,
    });
    _invalidateFeed();
    return res?.toString() ?? '';
  }

  /// Soft-delete one of the caller's own stories.
  Future<void> deleteStory(String storyId) async {
    await _rpc('delete_story', {'p_story_id': storyId});
    _invalidateFeed();
  }

  /// Mark a story viewed (first view bumps its counter server-side) and
  /// optionally attach one emoji reaction.
  Future<void> markViewed(String storyId, {String? reaction}) async {
    await _rpc('mark_story_viewed', {'p_story_id': storyId, 'p_reaction': reaction});
    // viewed flags drive the ring colours — stale cache would show the old
    // ring after the viewer closes, so drop it.
    _invalidateFeed();
  }

  /// Who viewed the given story — only the author may ask.
  /// Rows: {viewer_uid, viewer_name, viewer_image, reaction, created_at}.
  Future<List<Map<String, dynamic>>> fetchViewers(String storyId) async {
    final res =
        await _rpc('get_story_viewers', {'p_story_id': storyId});
    return _rowsOf(res);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// MODELS
// ═══════════════════════════════════════════════════════════════════════════

class StoryModel {
  final String id;
  final String content;
  final String backgroundKey;
  final String? linkPostId;
  final int viewsCount;
  final int reactionsCount;
  final DateTime createdAt;
  final DateTime expiresAt;
  final bool hasViewed;
  final String? myReaction;

  const StoryModel({
    required this.id,
    required this.content,
    required this.backgroundKey,
    required this.createdAt,
    required this.expiresAt,
    this.linkPostId,
    this.viewsCount = 0,
    this.reactionsCount = 0,
    this.hasViewed = false,
    this.myReaction,
  });

  /// Time left before the story expires, clamped at zero once expired.
  Duration get remaining {
    final d = expiresAt.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  bool get isExpired => remaining == Duration.zero;

  factory StoryModel.fromMap(Map<String, dynamic> map) {
    return StoryModel(
      id: map['id']?.toString() ?? '',
      content: map['content']?.toString() ?? '',
      backgroundKey: map['background_key']?.toString() ?? 'midnight',
      linkPostId: map['link_post_id']?.toString(),
      viewsCount: (map['views_count'] as num?)?.toInt() ?? 0,
      reactionsCount: (map['reactions_count'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ??
          DateTime.now(),
      expiresAt: DateTime.tryParse(map['expires_at']?.toString() ?? '') ??
          DateTime.now().add(const Duration(hours: 24)),
      hasViewed: map['has_viewed'] == true,
      myReaction: map['my_reaction']?.toString(),
    );
  }
}

class StoryGroupModel {
  final String authorUid;
  final String? authorName;
  final String? authorImage;
  final List<StoryModel> stories;

  const StoryGroupModel({
    required this.authorUid,
    required this.stories,
    this.authorName,
    this.authorImage,
  });

  /// True while the caller has at least one unseen story in this group
  /// (drives the unviewed ring in the stories rail).
  bool get hasUnviewed => stories.any((s) => !s.hasViewed);

  /// Newest story of the group (feed orders groups by this one).
  StoryModel? get latest {
    if (stories.isEmpty) return null;
    return stories.reduce((a, b) =>
        a.createdAt.isAfter(b.createdAt) ? a : b);
  }

  factory StoryGroupModel.fromMap(Map<String, dynamic> map) {
    final raw = map['stories'];
    final stories = <StoryModel>[];
    if (raw is List) {
      for (final item in raw) {
        final m = item is Map<String, dynamic>
            ? item
            : (item is Map ? Map<String, dynamic>.from(item) : null);
        if (m != null) stories.add(StoryModel.fromMap(m));
      }
    }
    return StoryGroupModel(
      authorUid: map['author_uid']?.toString() ?? '',
      authorName: map['author_name']?.toString(),
      authorImage: map['author_image']?.toString(),
      stories: stories,
    );
  }
}
