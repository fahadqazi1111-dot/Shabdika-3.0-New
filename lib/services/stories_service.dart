import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'supabase_service.dart';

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
    // Task 61 — after an app update the restored access token can be expired;
    // heal it BEFORE the call instead of showing "Please sign in to continue".
    await SupabaseService.instance.ensureFreshSession();
    try {
      return params.isEmpty
          ? await _sb.rpc(fn)
          : await _sb.rpc(fn, params: params);
    } on PostgrestException catch (e) {
      // Task 61 — one self-healing retry: a JWT error after a token refresh
      // was just forced usually means the first call raced the refresh.
      final lower = (e.message).toLowerCase();
      if (lower.contains('jwt') || lower.contains('not authenticated')) {
        final healed = await SupabaseService.instance.ensureFreshSession();
        if (healed) {
          try {
            return params.isEmpty
                ? await _sb.rpc(fn)
                : await _sb.rpc(fn, params: params);
          } on PostgrestException catch (e2) {
            throw StoriesException(_friendly(e2.message));
          }
        }
      }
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
    // Shabdika 3.0 — Collaboration: also include stories I co-created. The
    // get_stories_feed RPC (security definer) returns EVERY active,
    // non-deleted story — the ring is global, there is no author_uid filter
    // here or in the tray to extend — so accepted collab stories already
    // appear for their collaborators under the author's bubble. Expiry
    // (expires_at > now()) and group-by-author stay enforced server-side.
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

  /// Post a 24-hour story. Returns the new story id. [mentions] tags other
  /// users (Instagram-style) — each gets a 'story_mention' notification.
  Future<String> createStory({
    required String content,
    String backgroundKey = 'midnight',
    String? linkPostId,
    List<Map<String, String>> mentions = const [],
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
      'p_mentions': mentions.map((m) => {
            'uid': m['uid'],
            'name': m['name'],
            'username': m['username'],
          }).toList(),
    });
    _invalidateFeed();
    return res?.toString() ?? '';
  }

  /// Task 59 — Instagram-style "Share to Story": embeds a live post/reel as
  /// a playable card inside a fresh 24-hour story. The server validates the
  /// post is shareable (public, or yours), bumps `shares_count`, records the
  /// rewards share and notifies the original author. Returns the story id.
  Future<String> sharePostToStory(String postId) async {
    final res =
        await _rpc('create_post_share_story', {'p_post_id': postId});
    _invalidateFeed();
    return res?.toString() ?? '';
  }

  /// Task 63 — share SOMEONE'S STORY to your own story (Instagram-style
  /// story repost). The server snapshots the original into a fresh 24-hour
  /// story of yours and notifies its author. Returns the new story id.
  Future<String> shareStoryToMyStory(String storyId) async {
    final res =
        await _rpc('create_story_repost', {'p_story_id': storyId});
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
  ///
  /// Revision 2 — [clearReaction] TOGGLES OFF: the server sets my reaction
  /// to NULL and decrements the story's reactions_count (the view itself is
  /// preserved). Powers the story heart acting as a real like/unlike switch.
  Future<void> markViewed(String storyId,
      {String? reaction, bool clearReaction = false}) async {
    await _rpc('mark_story_viewed', {
      'p_story_id': storyId,
      'p_reaction': reaction,
      if (clearReaction) 'p_clear_reaction': true,
    });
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

  // Task 59 — snapshot of the post embedded via "Share to Story" (null on
  // normal text stories; also null when the shared post was deleted,
  // unpublished or made private after the share).
  final String? sharedPostId;
  final String? sharedPostType;
  final String? sharedPostTitle;
  final String? sharedPostContent;
  final String? sharedPostImage;
  final String? sharedPostCover;
  final String? sharedPostVideo;
  final String? sharedPostAudio;
  final String? sharedPostAuthorUid; // Task 60 — profile tap on the embed
  final String? sharedPostAuthorName;
  final String? sharedPostAuthorImage;
  final String? sharedPostAuthorUsername;
  final bool sharedPostAuthorVerified;
  // Task 71 fix — embedded post author may be a MODERATOR (green tick).
  final bool sharedPostAuthorIsModerator;

  // Task 63 — tagged people (Instagram-style mentions).
  final List<StoryMention> mentions;

  // Task 63 — story repost: this story is a snapshot of ANOTHER user's
  // story shared into the current author's story.
  final String? sharedStoryId;
  final String? sharedStoryAuthorUid;
  final String? sharedStoryAuthorName;
  final String? sharedStoryAuthorImage;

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
    this.sharedPostId,
    this.sharedPostType,
    this.sharedPostTitle,
    this.sharedPostContent,
    this.sharedPostImage,
    this.sharedPostCover,
    this.sharedPostVideo,
    this.sharedPostAudio,
    this.sharedPostAuthorUid,
    this.sharedPostAuthorName,
    this.sharedPostAuthorImage,
    this.sharedPostAuthorUsername,
    this.sharedPostAuthorVerified = false,
    this.sharedPostAuthorIsModerator = false,
    this.mentions = const [],
    this.sharedStoryId,
    this.sharedStoryAuthorUid,
    this.sharedStoryAuthorName,
    this.sharedStoryAuthorImage,
  });

  /// True when this story is a repost of another user's story (Task 63).
  bool get hasSharedStory =>
      sharedStoryId != null && sharedStoryId!.isNotEmpty;

  /// True when this story embeds a post/reel shared via "Share to Story"
  /// (Task 59). False for normal text stories and pure story reposts.
  bool get hasSharedPost =>
      sharedPostId != null && sharedPostId!.isNotEmpty;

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
      sharedPostId: map['shared_post_id']?.toString(),
      sharedPostType: map['sp_type']?.toString(),
      sharedPostTitle: map['sp_title']?.toString(),
      sharedPostContent: map['sp_content']?.toString(),
      sharedPostImage: map['sp_image']?.toString(),
      sharedPostCover: map['sp_cover']?.toString(),
      sharedPostVideo: map['sp_video']?.toString(),
      sharedPostAudio: map['sp_audio']?.toString(),
      sharedPostAuthorUid: map['sp_author_uid']?.toString(),
      sharedPostAuthorName: map['sp_author_name']?.toString(),
      sharedPostAuthorImage: map['sp_author_image']?.toString(),
      sharedPostAuthorUsername: map['sp_author_username']?.toString(),
      sharedPostAuthorVerified: map['sp_author_verified'] == true,
      sharedPostAuthorIsModerator: map['sp_author_moderator'] == true,
      mentions: _mentionsOf(map['mentions']),
      sharedStoryId: map['ss_id']?.toString(),
      sharedStoryAuthorUid: map['ss_author_uid']?.toString(),
      sharedStoryAuthorName: map['ss_author_name']?.toString(),
      sharedStoryAuthorImage: map['ss_author_image']?.toString(),
    );
  }

  static List<StoryMention> _mentionsOf(dynamic raw) {
    final out = <StoryMention>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          out.add(StoryMention.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }
    return out;
  }
}

/// Task 63 — a user tagged in a story (server snapshots name/username/
/// image at post time so chips render without extra lookups).
class StoryMention {
  final String uid;
  final String? name;
  final String? username;
  final String? image;

  const StoryMention({
    required this.uid,
    this.name,
    this.username,
    this.image,
  });

  factory StoryMention.fromMap(Map<String, dynamic> map) {
    return StoryMention(
      uid: map['uid']?.toString() ?? '',
      name: map['name']?.toString(),
      username: map['username']?.toString(),
      image: map['image']?.toString(),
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
