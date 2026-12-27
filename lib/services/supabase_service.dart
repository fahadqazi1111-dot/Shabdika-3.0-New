import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/post_model.dart';
import '../models/user_model.dart';
import '../models/comment_model.dart';
import '../models/notification_model.dart';
import '../models/admin_models.dart';
import '../models/live_room_model.dart';
import '../data/bgm_catalog.dart';
import '../models/sound_model.dart';
import '../utils/time_util.dart';
import 'auth_service.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'notification_service.dart';
import 'email_service.dart';
import 'collab_service.dart'; // Shabdika 3.0 — collaboration invites

class SupabaseService {
  static final SupabaseService instance = SupabaseService._();
  SupabaseService._() {
    _initPersistence();
  }
  factory SupabaseService() => instance;

  final SupabaseClient _sb = Supabase.instance.client;

  String? get currentUid => AuthService.instance.currentUid;

  // In-memory cache — persists across screen navigations within the same session.
  // Key → last successfully fetched value. Allows instant data on revisit.
  final Map<String, dynamic> _cache = {};

  // Task 46 — in-flight social toggles (like/repost), keyed per target. Stops
  // rapid double-taps from racing two concurrent toggles on the same post.
  final Set<String> _pendingSocialToggles = <String>{};

  // Emits whenever a post is edited or its comment count changes — lets the home
  // feed update instantly without waiting for the next poll cycle.
  static final ValueNotifier<PostModel?> postUpdatedNotifier = ValueNotifier(null);

  // Emits when a brand-new post is created — home feed prepends it instantly.
  static final ValueNotifier<PostModel?> newPostNotifier = ValueNotifier(null);

  // Fires a tab index to switch to — avoids circular imports between screens.
  static final ValueNotifier<int?> tabSwitchNotifier = ValueNotifier(null);

  // Fires a post ID when that post is toggled to private — lets the home feed
  // and profile public tab remove it instantly without waiting for the next poll.
  static final ValueNotifier<String?> postMadePrivateNotifier = ValueNotifier(null);

  // Emits the deleted post ID so any screen can remove it from local lists instantly.
  static final ValueNotifier<String?> postDeletedNotifier = ValueNotifier(null);

  /// Task 66 — fired (counter bump) whenever a pin/unpin succeeds so profile
  /// screens reload their pinned list IMMEDIATELY (the post jumps to the top
  /// the moment you pin — no app restart, no 60 s poll wait).
  static final ValueNotifier<int> pinnedChangedNotifier = ValueNotifier(0);

  // Emits a new active announcement so any screen can show a popup instantly.
  static final ValueNotifier<Map<String, dynamic>?> newAnnouncementNotifier = ValueNotifier(null);

  // Fires the blocked UID so any screen (e.g. home feed) can purge that user's
  // content instantly without waiting for the next stream poll cycle.
  static final ValueNotifier<String?> userBlockedNotifier = ValueNotifier(null);

  // Session-scoped set of deleted post IDs — filtered from ALL stream re-polls so
  // deleted posts never reappear even if the DB deletion hasn't propagated yet.
  final Set<String> _permanentlyDeletedIds = {};

  // Block cache — loaded once at login; updated immediately on block/unblock.
  Set<String> _myBlockedUids = {};   // UIDs I have blocked
  Set<String> _blockedByUids = {};   // UIDs that have blocked me

  // Tracks active poll streams so we can push manual cache updates to them instantly.
  final Map<String, List<StreamController>> _activePolls = {};

  // Cache keys whose FIRST successful fetch has completed. Distinguishes
  // "empty list because nothing loaded yet" (show skeleton) from "empty list
  // after a real fetch" (show empty state) — kills the "No posts / No comments"
  // flash on slow connections.
  final Set<String> _hydratedKeys = {};

  // Debounce timer for disk persistence — _saveCacheToDisk fires on EVERY
  // cache change; without coalescing, heavy screens serialize the whole blob
  // on the UI isolate dozens of times per second (visible typing lag).
  Timer? _cacheSaveDebounce;
  bool _cacheSaveInFlight = false;

  // Realtime channels keyed by roomId — for live-room rows we push-subscribe
  // instead of polling. Idle traffic drops to ~0.
  final Map<String, RealtimeChannel> _realtimeChannels = {};

  Future<void> _initPersistence() async {
    await _loadCacheFromDisk();
  }

  /// True once the first real fetch for [cacheKey] completed successfully.
  /// See [_hydratedKeys].
  bool isCacheHydrated(String cacheKey) => _hydratedKeys.contains(cacheKey);

  /// Canonical cache key for a user's profile-grid posts stream.
  static String userPostsCacheKey(String uid,
      {String? postType, String? excludeType, String? privacy, String? status,
      int? limit}) =>
      'uposts|$uid|${postType ?? ''}|${excludeType ?? ''}|${privacy ?? ''}|${status ?? ''}|${limit ?? 'all'}';

  /// Canonical cache key for a post's comments stream.
  static String commentsCacheKey(String postId) => 'cmts|$postId';

  /// Polling-based stream. No Realtime WebSocket needed.
  ///
  /// Behaviour:
  /// - Emits cached value (if any) or [defaultValue] SYNCHRONOUSLY on subscribe → zero visible blank.
  /// - Immediately fires the first fetch in the background to get fresh data.
  /// - On failure, retries in 2 s, 4 s, 6 s before settling into [interval].
  /// - Caches every successful result under [cacheKey] so the next subscriber
  ///   gets real data instantly instead of an empty placeholder.
  /// - When [cacheKey] is provided, multiple callers share ONE poll loop —
  ///   eliminates the 3–5× duplicate traffic from screens that stack multiple
  ///   StreamBuilders on the same data source.
  Stream<T> _pollStream<T>({
    required Future<T> Function() fetch,
    required T defaultValue,
    String? cacheKey,
    Duration interval = const Duration(seconds: 60),
  }) {
    late StreamController<T> controller;
    Timer? timer;
    int failures = 0;

    String? lastJson;
    Future<void> poll() async {
      try {
        final result = await fetch();
        failures = 0;
        // Mark this cache key as fetched-at-least-once (even when the result
        // is an empty list) so screens can tell "still loading" from "empty".
        if (cacheKey != null) _hydratedKeys.add(cacheKey);
        
        // Deep equality check to prevent "blinking" UI if data hasn't changed
        String currentJson;
        try {
          if (result == null) {
            currentJson = 'null';
          } else if (result is List) {
            currentJson = jsonEncode(result.map((e) {
              if (e is UserModel) return e.toMap();
              if (e is PostModel) return e.toMap();
              if (e is LiveRoomModel) return e.toSupabase();
              return e;
            }).toList());
          } else if (result is UserModel) {
            currentJson = jsonEncode(result.toMap());
          } else if (result is PostModel) {
            currentJson = jsonEncode(result.toMap());
          } else if (result is LiveRoomModel) {
            currentJson = jsonEncode(result.toSupabase());
          } else if (result is bool || result is num || result is String) {
            currentJson = result.toString();
          } else {
            // Last resort: try jsonEncode (uses toJson if defined), else fall through.
            currentJson = jsonEncode(result);
          }
        } catch (_) {
          currentJson = '${result.runtimeType}|${result.hashCode}';
        }

        if (currentJson != lastJson) {
          lastJson = currentJson;
          if (cacheKey != null) {
            _cache[cacheKey] = result;
            _saveCacheToDisk();
            // Notify EVERY stream listening to this cache key — not just our own
            // controller. Without this, multiple StreamBuilders for the same room
            // (sidebar, requests sheet, main scaffold) each have to wait for their
            // own poll cycle, causing the "stale until refreshed" behavior.
            _notifyPollStreams(cacheKey, result);
          } else if (!controller.isClosed) {
            controller.add(result);
          }
        }
      } catch (e) {
        failures++;
        print('Poll failed for $cacheKey: $e');
        // Retry quickly: 2 s, 4 s, 6 s — don't make the user wait 15 s.
        if (failures <= 3 && !controller.isClosed) {
          Future.delayed(Duration(seconds: failures * 2), () {
            if (!controller.isClosed) poll();
          });
        }
      }
    }

    controller = StreamController<T>.broadcast(
      onListen: () {
        if (cacheKey != null) {
          _activePolls.putIfAbsent(cacheKey, () => []).add(controller);
        }

        // Revision 3 — resolve the cached value WITHOUT a hard cast. The disk
        // cache can hold a `List<dynamic>` for keys like 'pubchalls'; a blind
        // `as T?` threw right here inside onListen, which killed the initial
        // emission AND the poll timer — the StreamBuilder then sat in
        // ConnectionState.waiting forever (the Community "Challenges &
        // Contests" infinite spinner). A mismatched cache entry is now simply
        // ignored and the fresh fetch supplies the real data.
        T? cached;
        if (cacheKey != null) {
          final raw = _cache[cacheKey];
          if (raw is T) cached = raw;
        }
        // Always emit something immediately so the UI never shows an indefinite spinner.
        if (!controller.isClosed) controller.add(cached ?? defaultValue);
        poll();
        timer = Timer.periodic(interval, (_) => poll());
      },
      onCancel: () {
        if (cacheKey != null) {
          _activePolls[cacheKey]?.remove(controller);
          if (_activePolls[cacheKey]?.isEmpty ?? false) _activePolls.remove(cacheKey);
        }
        timer?.cancel();
        timer = null;
      },
    );
    return controller.stream;
  }

  /// Manually pushes a new value to all active poll streams listening to [cacheKey].
  /// Used for optimistic UI updates where we patch the cache and want the UI to
  /// reflect it instantly without waiting for the next poll.
  void _notifyPollStreams(String cacheKey, dynamic data) {
    final controllers = _activePolls[cacheKey];
    if (controllers != null) {
      for (final c in controllers) {
        if (!c.isClosed) c.add(data);
      }
    }
    
    // Auto-persist important updates to disk for offline support
    if (cacheKey.startsWith('posts|') || cacheKey.startsWith('user|') || 
        cacheKey.startsWith('uposts|') || cacheKey.startsWith('flwers|') ||
        cacheKey.startsWith('users|') || cacheKey == 'activec') {
      _saveCacheToDisk();
    }
  }

  /// Clears the in-memory cache and persists the empty state.
  /// Should be called on logout to prevent stale data between sessions.
  void clearCache() {
    // Cancel any pending debounced save — logout must persist the CLEARED
    // state immediately, never a burst-scheduled snapshot of the old cache.
    _cacheSaveDebounce?.cancel();
    _cacheSaveDebounce = null;
    _cache.clear();
    _hydratedKeys.clear();
    _permanentlyDeletedIds.clear();
    _myBlockedUids.clear();
    _blockedByUids.clear();
    _saveCacheToDiskNow();
  }

  Future<void> _saveCacheToDisk() async {
    // Coalesce bursts: one persistence pass per 3 s window. The blob only
    // contains posts/users lists, so a 3 s staleness window is harmless —
    // and it removes a main-isolate jsonEncode+prefs write from every
    // like/comment/scroll-triggered cache patch.
    _cacheSaveDebounce?.cancel();
    _cacheSaveDebounce = Timer(const Duration(seconds: 3), () {
      _saveCacheToDiskNow();
    });
  }

  Future<void> _saveCacheToDiskNow() async {
    if (_cacheSaveInFlight) return;
    _cacheSaveInFlight = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final Map<String, String> serialized = {};
      
      // Only persist the most important data to avoid slowing down the app
      for (final entry in _cache.entries) {
        if (entry.key.startsWith('posts|') || entry.key.startsWith('user|') || 
            entry.key.startsWith('uposts|') || entry.key.startsWith('flwers|') ||
            entry.key.startsWith('users|') || entry.key == 'activec' ||
            entry.key.startsWith('isjoined|') || entry.key == 'challs' || 
            entry.key == 'pubchalls') {
          if (entry.value is List<PostModel>) {
            serialized[entry.key] = jsonEncode((entry.value as List).map((e) => e.toMap()).toList());
          } else if (entry.value is List<UserModel>) {
            serialized[entry.key] = jsonEncode((entry.value as List).map((e) => e.toMap()).toList());
          } else if (entry.value is UserModel) {
            serialized[entry.key] = jsonEncode(entry.value.toMap());
          } else {
            // Persist raw maps or bools directly
            serialized[entry.key] = jsonEncode(entry.value);
          }
        }
      }
      if (serialized.isNotEmpty) {
        await prefs.setString('supabase_cache_blob', jsonEncode(serialized));
      }
    } catch (_) {} finally {
      _cacheSaveInFlight = false;
    }
  }

  Future<void> _loadCacheFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final blob = prefs.getString('supabase_cache_blob');
      if (blob != null) {
        final Map<String, dynamic> serialized = jsonDecode(blob);
        for (final entry in serialized.entries) {
          final data = jsonDecode(entry.value);
          if (entry.key.startsWith('posts|') || entry.key.startsWith('uposts|')) {
            _cache[entry.key] = (data as List).map((m) => PostModel.fromSupabase(m)).toList();
          } else if (entry.key.startsWith('flwers|') || entry.key.startsWith('users|')) {
            _cache[entry.key] = (data as List).map((m) => UserModel.fromSupabase(m)).toList();
          } else if (entry.key.startsWith('user|')) {
            _cache[entry.key] = UserModel.fromSupabase(data);
          } else if (entry.key == 'pubchalls' || entry.key == 'challs') {
            // Revision 3 — restore these as List<Map<String, dynamic>> so the
            // typed poll-stream cache lookup (`raw is T`) matches. Previously
            // the raw jsonDecode List<dynamic> landed here and poisoned the
            // Challenges & Contests stream.
            _cache[entry.key] = (data as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList();
          } else {
            _cache[entry.key] = data;
          }
        }
      }
    } catch (_) {}
  }

  /// rev 25 — makes a local file name safe for a Supabase Storage key.
  ///
  /// Storage rejects keys that are not ASCII-safe ("Invalid key",
  /// StorageException 400 InvalidKey) — e.g. a voice recording named after a
  /// Hindi/Urdu title ("सुनो,-मैं-इंक़लाब-लाया-हूँ! (1).mp3") failed every
  /// upload attempt. Everything outside [A-Za-z0-9._-] is replaced with '_',
  /// runs of underscores collapse, and the extension is kept clean.
  static String sanitizeStorageFileName(String raw) {
    final dot = raw.lastIndexOf('.');
    final base = (dot > 0 ? raw.substring(0, dot) : raw);
    final ext = (dot > 0 ? raw.substring(dot + 1) : '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '');
    final buf = StringBuffer();
    for (final c in base.codeUnits) {
      final ok = (c >= 0x30 && c <= 0x39) || // 0-9
          (c >= 0x41 && c <= 0x5A) || // A-Z
          (c >= 0x61 && c <= 0x7A) || // a-z
          c == 0x2D || // -
          c == 0x5F; // _
      buf.writeCharCode(ok ? c : 0x5F); // _
    }
    var clean = buf.toString().replaceAll(RegExp('_+'), '_');
    clean = clean.replaceAll(RegExp(r'^[-_]+|[-_]+$'), '');
    if (clean.isEmpty) clean = 'file';
    if (clean.length > 80) clean = clean.substring(clean.length - 80);
    return ext.isEmpty ? clean : '$clean.$ext';
  }

  /// Uploads a file to Supabase Storage with automatic retry on transient network errors.
  ///
  /// Retries up to 4 times with exponential back-off (1 s → 2 s → 4 s → 8 s).
  /// [onStatus] is called before each attempt so the caller can update progress UI.
  Future<String> uploadMedia({
    required File file,
    required String path,
    required String bucket,
    void Function(String message)? onStatus,
  }) async {
    // rev 25 — the storage key must be ASCII-safe; the raw local name can
    // be a Hindi/Urdu title (InvalidKey 400) so it is sanitized first.
    final String fileName =
        '${DateTime.now().millisecondsSinceEpoch}_'
        '${sanitizeStorageFileName(file.path.split('/').last)}';
    final String fullPath = '$path/$fileName';

    const maxAttempts = 4;
    Object? lastError;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      if (attempt == 1) {
        onStatus?.call("Uploading...");
      } else {
        onStatus?.call("Network hiccup — retrying ($attempt/$maxAttempts)...");
        await Future.delayed(Duration(seconds: 1 << (attempt - 2))); // 1 s, 2 s, 4 s
      }

      try {
        // upsert: true so a partial upload from a previous attempt is safely overwritten.
        await _sb.storage.from(bucket).upload(
          fullPath,
          file,
          fileOptions: const FileOptions(upsert: true),
        );
        return _sb.storage.from(bucket).getPublicUrl(fullPath);
      } catch (e) {
        lastError = e;
        final msg = e.toString().toLowerCase();
        final isTransient = msg.contains('connection reset') ||
            msg.contains('connection terminated') ||
            msg.contains('handshake') ||
            msg.contains('socket') ||
            msg.contains('timeout') ||
            msg.contains('network') ||
            msg.contains('broken pipe');

        if (attempt < maxAttempts && isTransient) continue; // retry
        break; // non-transient or out of attempts
      }
    }

    print('SupabaseService.uploadMedia: $lastError');
    throw Exception('Upload failed after $maxAttempts attempts: $lastError');
  }

  /// Creates a post. Returns the CREATED post as stored server-side
  /// (Task 58: the id is generated here when missing — callers that need it
  /// (reel sound claim, share sheets) must use the returned model, the input
  /// PostModel keeps its original (possibly empty) id).
  Future<PostModel> createPost(PostModel post) async {
    final uid = currentUid;
    if (uid == null) return post;
    final data = post.toSupabase();
    data['author_uid'] = uid;
    data.putIfAbsent('id', () => const Uuid().v4());
    try {
      final result = await _sb.from('posts').insert(data).select().single();
      final created = PostModel.fromSupabase(result);
      // Task 54 hotfix — self-heal: a published age-restricted post must
      // ALWAYS sit in the review queue. If the review stamp was silently
      // dropped anywhere in the chain, stamp it now (targeted, rare path).
      if (created.ageRestricted &&
          created.status == 'published' &&
          created.reviewStatus != 'pending') {
        try {
          await _sb.from('posts').update({
            'review_status': 'pending',
            'review_requested_at': DateTime.now().toUtc().toIso8601String(),
          }).eq('id', created.id);
          debugPrint('createPost: healed missing pending review stamp');
        } catch (e) {
          debugPrint('createPost review-stamp heal: $e');
        }
      }
      // Only surface published, original posts to the live feed and profile count.
      if (created.status == 'published' && created.originalPostId == null) {
        _prependPostToFeedCaches(created);
        newPostNotifier.value = created;
        // Shabdika 3.0 — the automatic "verified at 100 posts" rule was REMOVED.
        // Verification is manual (admin/staff only); no volume-based grant.
        unawaited(_updateStreakAndWeeklyPosts(uid));
        // Notify mentioned users and followers — fire-and-forget.
        if (created.mentions.isNotEmpty) {
          unawaited(_sendMentionNotifications(created.id, created.mentions, uid));
        }
        unawaited(_fanOutNewPostToFollowers(uid, created.id, created.title ?? '',
            postType: created.type));
      }
      // Shabdika 3.0 — Collaboration: invite the collaborators the creator
      // picked in the composer (in-app notification server-side + branded
      // invitation email client-side). Fire-and-forget: publishing must not
      // fail or stall because an invite did.
      if (post.pendingCollabUids.isNotEmpty) {
        unawaited(_inviteCollaborators(created, post.pendingCollabUids, uid));
      }
      return created;
    } catch (e) {
      print('SupabaseService.createPost: $e');
      throw Exception('Failed to create post: $e');
    }
  }

  /// Shabdika 3.0 — Collaboration: send one invite per picked collaborator.
  /// The RPC validates the caller, writes the in-app notification and returns
  /// the invitee's email; the branded email goes out client-side (SMTP), the
  /// same pattern as the live co-host invitation.
  Future<void> _inviteCollaborators(
      PostModel post, List<String> inviteeUids, String inviterUid) async {
    final inviter = await getUserProfile(inviterUid);
    for (final inviteeUid in inviteeUids) {
      final res = await CollabService.instance.inviteCollaborator(
          targetType: 'post', targetId: post.id, inviteeUid: inviteeUid);
      if (res == null) continue;
      final email = res.inviteeEmail;
      if (email != null && email.isNotEmpty) {
        try {
          await EmailService.instance.sendCollabInviteEmail(
            recipientEmail: email,
            inviteeName: res.inviteeName ?? 'there',
            inviterName: inviter?.name ?? res.inviterName ?? 'A Shabdika writer',
            postTitle: res.targetTitle ?? 'their new post',
          );
        } catch (e) {
          debugPrint('SupabaseService._inviteCollaborators email: $e');
        }
      }
    }
  }

  /// Resolves mention usernames → UIDs and dispatches a notification to each.
  /// Enforces Instagram-style tagging rules: private accounts can only be tagged
  /// by someone who already follows them. Passes the total valid mention count
  /// in [content] so the UI can display "tagged you and X others in a post".
  Future<void> _sendMentionNotifications(
      String postId, List<String> mentionUsernames, String authorUid) async {
    // Pre-fetch once so we don't repeat the DB call for every mention.
    final followingSet = await _getFollowingSet(authorUid);

    // First pass: resolve usernames → UIDs and validate tagging permission.
    final validRecipients = <String>[];
    for (final username in mentionUsernames) {
      try {
        final recipientUid = await getUidByUsername(username);
        if (recipientUid == null || recipientUid == authorUid) continue;
        final profile = await getUserProfile(recipientUid);
        if (profile == null) continue;
        // Private account rule: tagger must follow the tagged user.
        if (profile.isPrivate && !followingSet.contains(recipientUid)) continue;
        validRecipients.add(recipientUid);
      } catch (_) {}
    }

    if (validRecipients.isEmpty) return;
    final total = validRecipients.length;
    await Future.wait(validRecipients.map((uid) => triggerNotification(
      recipientUid: uid,
      type: 'mention',
      targetId: postId,
      content: total.toString(),
    )));
  }

  // ── Streak & weekly stats helpers ─────────────────────────────────────────

  String _currentWeekStart() {
    final now = DateTime.now();
    final monday = now.subtract(Duration(days: now.weekday - 1));
    return '${monday.year}-${monday.month.toString().padLeft(2, '0')}-${monday.day.toString().padLeft(2, '0')}';
  }

  Future<void> _upsertWeeklyStats(String uid, String field) async {
    try {
      await _sb.rpc('increment_weekly_stat', params: {
        'p_uid': uid,
        'p_week_start': _currentWeekStart(),
        'p_field': field,
      });
    } catch (e) {
      print('SupabaseService._upsertWeeklyStats: $e');
    }
  }

  Future<void> _updateStreakAndWeeklyPosts(String uid) async {
    try {
      final today = DateTime.now().toLocal();
      final todayDate = '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

      final userRow = await _sb.from('users')
          .select('streak_days, last_post_date')
          .eq('uid', uid)
          .maybeSingle();
      if (userRow == null) return;

      final lastPostDate = userRow['last_post_date'] as String?;
      int streakDays = (userRow['streak_days'] as int?) ?? 0;

      if (lastPostDate == todayDate) return; // Already counted today.

      final yesterday = today.subtract(const Duration(days: 1));
      final yesterdayDate = '${yesterday.year}-${yesterday.month.toString().padLeft(2, '0')}-${yesterday.day.toString().padLeft(2, '0')}';

      streakDays = (lastPostDate == yesterdayDate) ? streakDays + 1 : 1;

      await _sb.from('users').update({
        'streak_days': streakDays,
        'last_post_date': todayDate,
      }).eq('uid', uid);

      unawaited(_upsertWeeklyStats(uid, 'posts_count'));

      const milestones = [7, 14, 30, 60, 100];
      if (milestones.contains(streakDays)) {
        unawaited(triggerNotification(
          recipientUid: uid,
          type: 'streak_milestone',
          targetId: 'streak_$streakDays',
          content: streakDays.toString(),
        ));
      }

      // Shabdika 2.0: server-side 30-day streak bonus (+100 per completed
      // cycle). Idempotent — safe to call on every streak update.
      try {
        await _sb.rpc('check_streak_bonus', params: {'p_user_uid': uid});
      } catch (e2) {
        print('SupabaseService.check_streak_bonus: $e2');
      }
    } catch (e) {
      print('SupabaseService._updateStreakAndWeeklyPosts: $e');
    }
  }

  // Shabdika 3.0 — _checkAndVerifyUser (auto blue tick at 100 posts) was
  // intentionally removed. Users no longer earn a verification tick from
  // publishing volume; admins/moderators keep manual verification only.

  void _prependPostToFeedCaches(PostModel post) {
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        // Add to global feed caches only if post is published, public AND the
        // post actually belongs to that cache's category/type (Task 46 — the
        // missing type check used to drop every new photo/reel onto the Voice page).
        if (key.startsWith('posts|') && post.status == 'published' && post.isPublic && _postMatchesFeedCacheKey(post, key)) {
          _cache[key] = [post, ...val];
          _notifyPollStreams(key, _cache[key]);
        }
        // Always add to the author's own post caches
        else if (key.startsWith('uposts|${post.authorUid}|')) {
          _cache[key] = [post, ...val];
          _notifyPollStreams(key, _cache[key]);
        }
      }
    }
  }

  void _removePostFromAllCaches(String postId) {
    _permanentlyDeletedIds.add(postId);
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        // Remove the post itself AND any reposts that reference it as the original
        final filtered = val.where((p) => p.id != postId && p.originalPostId != postId).toList();
        if (filtered.length != val.length) {
          _cache[key] = filtered;
          _notifyPollStreams(key, filtered);
        }
      }
    }
    postDeletedNotifier.value = postId;
  }

  Future<void> updatePost(String postId, Map<String, dynamic> updates) async {
    final Map<String, dynamic> sbUpdates = {};
    updates.forEach((key, value) {
      sbUpdates[key == 'isPublic' ? 'is_public' : key] = value;
    });
    await _sb.from('posts').update(sbUpdates).eq('id', postId);
    // Instantly patch every in-memory cache list so the feed reflects the edit
    // without waiting for the next poll cycle (~15 s).
    _patchPostInAllCaches(postId, updates);
  }

  void _patchPostInAllCaches(String postId, Map<String, dynamic> updates) {
    PostModel? patched;
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        bool changed = false;
        for (int i = 0; i < val.length; i++) {
          final p = val[i];
          // Patch both the original post and any reposts that reference it
          if (p.id == postId || p.originalPostId == postId) {
            val[i] = p.copyWith(
              caption: updates['caption'] as String? ?? p.caption,
              title: updates['title'] as String? ?? p.title,
              content: updates['content'] as String? ?? p.content,
              category: updates['category'] as String? ?? p.category,
              isPublic: updates['is_public'] as bool? ?? updates['isPublic'] as bool? ?? p.isPublic,
            );
            if (p.id == postId) patched = val[i];
            changed = true;
          }
        }
        if (changed) _notifyPollStreams(key, val);
      }
    }
    if (patched != null) postUpdatedNotifier.value = patched;
  }

  void _updatePostCommentCount(String postId, int delta) {
    PostModel? updated;
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        final idx = val.indexWhere((p) => p.id == postId);
        if (idx >= 0) {
          val[idx] = val[idx].copyWith(
            commentsCount: (val[idx].commentsCount + delta).clamp(0, 9999999),
          );
          updated = val[idx];
        }
      }
    }
    if (updated != null) postUpdatedNotifier.value = updated;
  }

  Future<void> saveDraft(PostModel post) async {
    final uid = currentUid;
    if (uid == null) return;
    final data = post.toSupabase();
    data['status'] = 'draft';
    data['author_uid'] = uid;
    try {
      if (post.id.isNotEmpty) {
        await _sb.from('posts').upsert(data);
      } else {
        data['id'] = const Uuid().v4();
        await _sb.from('posts').insert(data);
      }
    } catch (e) {
      print('SupabaseService.saveDraft: $e');
      rethrow;
    }
  }

  Future<PostModel?> getPost(String postId) async {
    try {
      final res = await _sb.from('posts').select().eq('id', postId).maybeSingle();
      if (res == null) return null;
      final post = PostModel.fromSupabase(res);
      if (!await _canViewUserPosts(post.authorUid)) return null;
      return post;
    } catch (e) {
      print('SupabaseService.getPost: $e');
      return null;
    }
  }

  Future<void> deletePost(String postId) async {
    try {
      final post = await _sb.from('posts').select('original_post_id, author_uid').eq('id', postId).maybeSingle();
      if (post != null && post['original_post_id'] != null) {
        try {
          await _sb.rpc('decrement_reposts', params: {'post_id': post['original_post_id']});
        } catch (_) {}
      }
      await _sb.from('posts').delete().eq('id', postId);
      // Cascade: delete all reposts that reference this original post.
      await _sb.from('posts').delete().eq('original_post_id', postId);
      _removePostFromAllCaches(postId);
      // Sync the public post count so next profile poll shows correct number.
      final authorUid = post?['author_uid'] as String?;
      if (authorUid != null) syncUserCounts(authorUid);
    } catch (e) {
      print('SupabaseService.deletePost: $e');
      rethrow;
    }
  }

  /// Task 41 — admin moderation: remove ANY post/reel/photo through the
  /// SECURITY DEFINER RPC (the admin's own token can't delete others' rows
  /// through RLS). Mirrors resolveReport's delete_post path.
  Future<void> adminDeletePost(String postId) async {
    await _sb.rpc('admin_delete_post', params: {'p_id': postId});
    _removePostFromAllCaches(postId);
    postDeletedNotifier.value = postId;
  }

  /// rev 21 — admin/moderator moderation: move a post into (or out of) the
  /// 18+ category from the post's three-dot menu. SECURITY DEFINER RPC
  /// (admin_set_post_age_restricted) — the caller's own token cannot update
  /// other users' posts through RLS. Marking 18+ also approves the post for
  /// the age gate immediately; the author is notified server-side.
  Future<void> adminSetPostAgeRestricted(String postId, bool restricted) async {
    await _sb.rpc('admin_set_post_age_restricted', params: {
      'p_post_id': postId,
      'p_restricted': restricted,
    });
    _removePostFromAllCaches(postId);
  }

  Future<void> publishDraft(String postId) async {
    // Task 54 — drafts marked age-restricted enter the review queue on
    // publish. This targeted update is a no-op for normal drafts.
    await _sb.from('posts').update({
      'review_status': 'pending',
      'review_requested_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', postId).eq('age_restricted', true);
    await _sb.from('posts').update({'status': 'published', 'is_public': true}).eq('id', postId);
    final uid = currentUid;
    if (uid != null) unawaited(syncUserCounts(uid));
    // Fire newPostNotifier so profile post count updates instantly.
    final published = await getPost(postId);
    if (published != null) newPostNotifier.value = published;
  }

  Future<void> updatePostStatus(String postId, {required bool isPublic}) async {
    final post = await getPost(postId);
    if (post == null) return;
    if (post.isPublic == isPublic) return; // No change needed
    
    final updatedPost = post.copyWith(isPublic: isPublic);
    
    // Update locally first for instant feedback
    _updatePostVisibilityInCaches(updatedPost);

    try {
      await _sb.from('posts').update({'is_public': isPublic}).eq('id', postId);
      // Sync total count after successful DB update
      unawaited(syncUserCounts(post.authorUid));
    } catch (e) {
      // Revert on error
      _updatePostVisibilityInCaches(post);
      print('SupabaseService.updatePostStatus: $e');
    }
  }

  /// Instantly adjusts every in-memory cache list when a post's public/private
  /// status changes, so screens don't have to wait for the next poll cycle.
  void _updatePostVisibilityInCaches(PostModel post) {
    final postId = post.id;
    final isPublic = post.isPublic;
    final authorUid = post.authorUid;
    
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is! List<PostModel>) continue;

      List<PostModel> updatedList = List.from(val);
      bool changed = false;

      if (!isPublic) {
        // Making private → strip from ALL public-facing caches immediately.
        if (key.startsWith('posts|') || key.contains('|public|')) {
          final before = updatedList.length;
          updatedList.removeWhere((p) => p.id == postId);
          if (updatedList.length != before) changed = true;
        } else if (key.contains('|private|')) {
          // Re-insert or update in private cache
          final idx = updatedList.indexWhere((p) => p.id == postId);
          if (idx != -1) {
            updatedList[idx] = post;
          } else {
            updatedList.insert(0, post);
            updatedList.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          }
          changed = true;
        }
      } else {
        // Making public → remove from private cache, insert into public cache.
        if (key.contains('|private|')) {
          final before = updatedList.length;
          updatedList.removeWhere((p) => p.id == postId);
          if (updatedList.length != before) changed = true;
        } else if ((key.startsWith('posts|') && _postMatchesFeedCacheKey(post, key)) ||
            (key.contains('|public|') && !key.startsWith('posts|'))) {
          // Check if already in list to avoid duplicates
          final idx = updatedList.indexWhere((p) => p.id == postId);
          if (idx != -1) {
            updatedList[idx] = post;
          } else {
            updatedList.insert(0, post);
            updatedList.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          }
          changed = true;
        }
      }
      
      if (changed) {
        _cache[key] = updatedList;
        _notifyPollStreams(key, updatedList);
      }
    }
    
    // Also patch the author's public_posts_count if it's currently cached.
    // Idempotent adjustment: only adjust if the post was actually moved between caches.
    // But since _updatePostVisibilityInCaches is a fire-and-forget sync, we'll let syncUserCounts handle the source of truth.
    // For instant UI, we do a single adjustment.
    _adjustUserStatInCache(authorUid, 'publicPostsCount', isPublic ? 1 : -1);
  }

  /// Instantly adjusts a numeric stat (likes, reposts, comments) for a post in ALL caches.
  void _adjustPostStatInCache(String postId, String statField, int delta) {
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        bool changed = false;
        for (int i = 0; i < val.length; i++) {
          final p = val[i];
          if (p.id == postId || p.originalPostId == postId) {
            val[i] = p.copyWith(
              likesCount: statField == 'likesCount' ? (p.likesCount + delta).clamp(0, 9999999) : p.likesCount,
              repostsCount: statField == 'repostsCount' ? (p.repostsCount + delta).clamp(0, 9999999) : p.repostsCount,
              commentsCount: statField == 'commentsCount' ? (p.commentsCount + delta).clamp(0, 9999999) : p.commentsCount,
            );
            changed = true;
          }
        }
        if (changed) _notifyPollStreams(key, val);
      } else if (val is PostModel && (val.id == postId || val.originalPostId == postId)) {
        final updated = val.copyWith(
          likesCount: statField == 'likesCount' ? (val.likesCount + delta).clamp(0, 9999999) : val.likesCount,
          repostsCount: statField == 'repostsCount' ? (val.repostsCount + delta).clamp(0, 9999999) : val.repostsCount,
          commentsCount: statField == 'commentsCount' ? (val.commentsCount + delta).clamp(0, 9999999) : val.commentsCount,
        );
        _cache[key] = updated;
        _notifyPollStreams(key, updated);
      }
    }
  }

  /// Task 46 — sets a numeric stat (likes/reposts) to an EXACT server-truth
  /// value in ALL caches (post lists + single-post caches + repost copies).
  void _setPostStatExactInCache(String postId, String statField, int exactValue) {
    final safe = exactValue.clamp(0, 9999999);
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<PostModel>) {
        bool changed = false;
        for (int i = 0; i < val.length; i++) {
          final p = val[i];
          if (p.id == postId || p.originalPostId == postId) {
            val[i] = p.copyWith(
              likesCount: statField == 'likesCount' ? safe : p.likesCount,
              repostsCount: statField == 'repostsCount' ? safe : p.repostsCount,
            );
            changed = true;
          }
        }
        if (changed) _notifyPollStreams(key, val);
      } else if (val is PostModel && (val.id == postId || val.originalPostId == postId)) {
        final updated = val.copyWith(
          likesCount: statField == 'likesCount' ? safe : val.likesCount,
          repostsCount: statField == 'repostsCount' ? safe : val.repostsCount,
        );
        _cache[key] = updated;
        _notifyPollStreams(key, updated);
      }
    }
  }

  /// Task 46 — retries a counter RPC a few times. Likes used to desync when a
  /// single transient RPC failure left the engagement row in place while the
  /// denormalised count never moved (heart filled, count stuck forever).
  Future<void> _rpcRetry(String fn, Map<String, dynamic> params, {int attempts = 3}) async {
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        await _sb.rpc(fn, params: params);
        return;
      } catch (e) {
        lastError = e;
        if (attempt < attempts) {
          await Future<void>.delayed(Duration(milliseconds: 350 * attempt));
        }
      }
    }
    throw lastError ?? Exception('$fn failed after $attempts attempts');
  }

  /// Instantly adjusts a numeric stat (followers, following, posts) for a user in the cache.
  void _adjustUserStatInCache(String? uid, String statField, int delta) {
    if (uid == null) return;
    final key = 'user|$uid';
    final user = _cache[key];
    if (user is UserModel) {
      final updated = user.copyWith(
        followersCount: statField == 'followersCount' ? (user.followersCount + delta).clamp(0, 999999) : user.followersCount,
        followingCount: statField == 'followingCount' ? (user.followingCount + delta).clamp(0, 999999) : user.followingCount,
        publicPostsCount: statField == 'publicPostsCount' ? (user.publicPostsCount + delta).clamp(0, 999999) : user.publicPostsCount,
        postsCount: statField == 'postsCount' ? (user.postsCount + delta).clamp(0, 999999) : user.postsCount,
      );
      _cache[key] = updated;
      _notifyPollStreams(key, updated);
    }
  }

  Future<void> incrementShareCount(String postId) async {
    try {
      await _sb.rpc('increment_shares', params: {'post_id': postId});
    } catch (e) {
      print('SupabaseService.incrementShareCount: $e');
    }

    // Shabdika 2.0: register the share in the rewards ledger.
    // Server awards +1 for every 3 UNIQUE shared posts (idempotent).
    final uid = currentUid;
    if (uid != null) {
      try {
        await _sb.rpc('record_share', params: {
          'p_user_uid': uid,
          'p_post_id': postId,
        });
      } catch (e) {
        print('SupabaseService.record_share: $e');
      }
    }
  }

  Future<void> toggleEvergreen(String postId, {bool value = true}) async {
    try {
      await _sb.rpc('admin_toggle_evergreen', params: {
        'p_id': postId,
        'is_ev': value,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      print('admin_toggle_evergreen RPC failed: $e');
      // No fallback to direct update because it hits RLS; the RPC is the fix.
    }

    try {
      final fresh = await _sb.from('posts').select()
          .eq('is_evergreen', true).order('created_at', ascending: false);
      final list = fresh.map((m) => PostModel.fromSupabase(m)).toList();
      _cache['evergreen'] = list;
      _notifyPollStreams('evergreen', list);
    } catch (_) {}
    try {
      final allFresh = await _sb.from('posts').select()
          .eq('status', 'published').eq('is_public', true)
          .order('created_at', ascending: false).limit(300);
      final allList = allFresh.map((m) => PostModel.fromSupabase(m)).toList();
      _cache['admin_all_posts'] = allList;
      _notifyPollStreams('admin_all_posts', allList);
    } catch (_) {}
  }

  Future<void> preloadFeedPosts() async {}

  // Shared filter logic for the main feed — used by getPostsStream and cache pre-warmer.
  List<PostModel> _applyFeedFilter(List<PostModel> published, {String? category, String? type}) {
    var posts = published;
    final bool isForYou = category == null || category == 'For You';
    if (!isForYou) posts = posts.where((p) => p.isOriginal).toList();
    if (category != null && category != 'For You') {
      if (category == 'Audio') {
        posts = posts.where((p) => p.type == 'audio').toList();
      } else if (category == 'Poetry & Ghazal') {
        posts = posts.where((p) => ['Poetry & Ghazal', 'Poetry', 'Ghazal'].contains(p.category)).toList();
      } else {
        posts = posts.where((p) => p.category == category).toList();
      }
    }
    if (type != null) posts = posts.where((p) => p.type == type.toLowerCase()).toList();
    return posts;
  }

  /// Task 46 — does [post] belong in the feed cache with key 'posts|category|type'?
  /// Mirrors _applyFeedFilter so OPTIMISTIC cache writes (new post / visibility
  /// change) can never leak a photo or reel into the Voice page ('posts||audio')
  /// or a mismatched category cache until the next poll cycle.
  bool _postMatchesFeedCacheKey(PostModel post, String key) {
    if (!key.startsWith('posts|')) return true;
    final parts = key.split('|');
    final category = parts.length > 1 ? parts[1] : '';
    final type = parts.length > 2 ? parts[2] : '';
    if (type.isNotEmpty && post.type != type.toLowerCase()) return false;
    if (category.isNotEmpty && category != 'For You') {
      if (category == 'Audio') {
        if (post.type != 'audio') return false;
      } else if (category == 'Poetry & Ghazal') {
        if (!['Poetry & Ghazal', 'Poetry', 'Ghazal'].contains(post.category)) return false;
      } else if (post.category != category) {
        return false;
      }
    }
    return true;
  }

  /// Returns the in-memory cached post list for a feed category, or null if not yet loaded.
  /// Pass as [StreamBuilder.initialData] to render posts on the very first frame.
  List<PostModel>? getCachedFeedPosts({String? category}) =>
      _cache['posts|${category ?? ''}|'] as List<PostModel>?;

  /// Returns cached comments for a post, or null if not yet fetched.
  /// Pass as [StreamBuilder.initialData] so the sheet shows real comments instantly on revisit.
  List<CommentModel>? getCachedComments(String postId) =>
      _cache['cmts|$postId'] as List<CommentModel>?;

  Stream<List<PostModel>> getPostsStream({String? category, String? type}) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'posts|${category ?? ''}|${type ?? ''}',
      defaultValue: [],
      fetch: () async {
        // Task 55 — the Voice page was stuck on 'No Voices Yet': the feed
        // fetched only the newest 50 posts ACROSS ALL TYPES and filtered
        // audio client-side. With 7k+ text-poetry posts the newest-50 window
        // no longer contains a single audio row, so the Voice tab always
        // came out empty. Audio is now fetched SERVER-SIDE (own query, own
        // limit) and merged into the mixed feeds.
        // Task 56 (Disk IO rescue): published/deleted filters moved SERVER-
        // side — the window of 50 is now filled with usable rows only, and
        // the new idx_posts_type_created index makes this an index scan
        // instead of a full-table scan of 7.7k+ rows on every poll.
        final audioData = await _sb.from('posts').select()
            .eq('type', 'audio')
            .eq('status', 'published')
            .eq('is_deleted', false)
            .order('created_at', ascending: false)
            .limit(50);
        final audioPublished = await _filterFeedPosts(audioData);
        _cache['posts||audio'] = audioPublished;
        _cache['posts|Audio|'] = audioPublished;

        // Requested view IS the audio-only feed (Voice page / Audio tab).
        if (type?.toLowerCase() == 'audio' || category == 'Audio') {
          unawaited(getReelsPosts());
          return audioPublished;
        }

        // Task 56 (Disk IO rescue): server-side published/deleted filters —
        // same rule the client applied anyway, but drafts/deleted rows no
        // longer occupy feed-window slots, and idx_posts_created_at turns
        // the ORDER BY … LIMIT 50 into an index scan (was a full scan).
        final data = await _sb.from('posts').select()
            .eq('status', 'published')
            .eq('is_deleted', false)
            .order('created_at', ascending: false)
            .limit(50);
        final published = await _filterFeedPosts(data);

        // Pre-warm the non-audio category caches from the general fetch.
        for (final cat in ['Poetry & Ghazal', 'Story']) {
          _cache['posts|$cat|'] = _applyFeedFilter(published, category: cat);
        }
        // For You: merge both windows (deduped, newest first) so voices
        // survive the poetry flood in the mixed feed.
        final seen = <String>{};
        final forYou = [...published, ...audioPublished]
            .where((p) => seen.add(p.id))
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        _cache['posts||'] = forYou;
        _cache['posts|For You|'] = forYou;
        // Task 41: keep the reels feed hot too — opening Reels is then
        // instant (cache paints, fresh list refreshes in background).
        unawaited(getReelsPosts());

        if (category == null || category == 'For You') return forYou;
        return _applyFeedFilter(published, category: category);
      },
    );
  }

  /// Shared feed filtering: published + not deleted + private-author rules +
  /// blocked-user rules. Used by the polled feed stream AND paginated pages so
  /// infinite-scroll pages match the live feed exactly.
  Future<List<PostModel>> _filterFeedPosts(List<dynamic> data) async {
    // Task 51 — parse each row in isolation. One malformed row (null where an
    // int is expected, a string where a list is expected, …) used to throw out
    // of fromSupabase and kill the WHOLE fetch, which left the home feed
    // permanently blank. A bad row is now skipped and logged instead.
    // (Reassigned by the private/blocked filters below — hence `var`.)
    var published = <PostModel>[];
    final uid = currentUid;
    for (final m in data) {
      try {
        final p = PostModel.fromSupabase(Map<String, dynamic>.from(m));
        if (p.status == 'published' &&
            !p.isDeleted &&
            !_permanentlyDeletedIds.contains(p.id)) {
          // Task 54 — age-restricted review: posts still awaiting the team
          // review (pending) and rejected posts stay private to their author.
          // Approved age-restricted posts remain in feeds (UI blurs them).
          if ((p.isPendingReview || p.isRejected) && p.authorUid != uid) {
            continue;
          }
          published.add(p);
        }
      } catch (e) {
        debugPrint(
            'SupabaseService: skipped malformed post row in feed fetch: $e');
      }
    }

    // Filter posts from private accounts — only show them to followers.
    if (uid != null) {
      final privateAuthors = await _getPrivateAuthorUids(
        published.map((p) => p.authorUid).toSet(),
      );
      if (privateAuthors.isNotEmpty) {
        final followingSet = await _getFollowingSet(uid);
        published = published.where((p) =>
          !privateAuthors.contains(p.authorUid) ||
          p.authorUid == uid ||
          followingSet.contains(p.authorUid) ||
          // Reposts: allow through if the reposter is someone the viewer follows,
          // even when the original author is private.
          (p.repostedByUid != null && followingSet.contains(p.repostedByUid))
        ).toList();
      }
    }

    // Filter posts from blocked users (both directions — full privacy).
    final allBlocked = {..._myBlockedUids, ..._blockedByUids};
    if (allBlocked.isNotEmpty) {
      published = published.where((p) =>
        !allBlocked.contains(p.authorUid) &&
        (p.repostedByUid == null || !allBlocked.contains(p.repostedByUid))
      ).toList();
    }

    return published;
  }

  /// ── Shabdika 2.0: paginated feed page for infinite scroll ────────────────
  /// Returns [limit] posts starting at [offset] (created_at desc). The last
  /// page returns fewer than [limit] items — callers stop when list.length < limit.
  Future<List<PostModel>> fetchFeedPage({
    String? category,
    int offset = 0,
    int limit = 20,
  }) async {
    try {
      // Task 55 — the Audio tab must filter SERVER-SIDE: an unfiltered
      // latest-N window is flooded by text poetry, so audio rows never
      // survived the client-side type filter and pagination came back empty.
      final data = (category == 'Audio')
          ? await _sb.from('posts').select()
              .eq('type', 'audio')
              .order('created_at', ascending: false)
              .range(offset, offset + limit - 1)
          : await _sb.from('posts').select()
              .order('created_at', ascending: false)
              .range(offset, offset + limit - 1);
      final published = await _filterFeedPosts(data);
      return _applyFeedFilter(published, category: category);
    } catch (e) {
      print('SupabaseService.fetchFeedPage: $e');
      return [];
    }
  }

  /// ── Shabdika 2.0: Reels ────────────────────────────────────────────
  /// Instagram-style vertical feed source: published public ORIGINAL reel
  /// posts, newest first. Reels are normal posts (type='reel') so all social
  /// features (likes/comments/reposts) already work on them.
  ///
  /// Every successful fetch is mirrored into the in-memory 'reels' cache so
  /// the viewer OPENS INSTANTLY on repeat visits (stale-while-revalidate —
  /// the fresh list replaces it behind the scenes).
  ///
  /// [authorUid] — profile entry point: when set, ONLY that author's reels
  /// come back (profile Reels tab taps must not scroll into other people's
  /// reels). Author results live under their own cache key so the global
  /// feed cache can never leak into a profile viewer.
  Future<List<PostModel>> getReelsPosts({int limit = 50, int offset = 0, String? authorUid}) async {
    try {
      var query = _sb.from('posts').select()
          .eq('type', 'reel')
          .eq('status', 'published')
          .eq('is_public', true)
          .eq('is_original', true)
          .eq('is_deleted', false);
      if (authorUid != null && authorUid.isNotEmpty) {
        query = query.eq('author_uid', authorUid);
      }
      final data = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      final reels = await _filterFeedPosts(data);
      if (offset == 0) {
        _cache[authorUid == null || authorUid.isEmpty ? 'reels' : 'reels:$authorUid'] = reels;
      }
      return reels;
    } catch (e) {
      print('SupabaseService.getReelsPosts: $e');
      return [];
    }
  }

  /// Last fetched reels list (sync) — lets ReelsViewerScreen paint the feed
  /// on frame one instead of a full-screen loader. Pass the same [authorUid]
  /// the fetch used, otherwise the GLOBAL cached feed would be painted for a
  /// profile-scoped viewer.
  List<PostModel>? getCachedReels({String? authorUid}) {
    final v = _cache[authorUid == null || authorUid.isEmpty ? 'reels' : 'reels:$authorUid'];
    return v is List<PostModel> ? v : null;
  }

  /// ── Shabdika 2.0: paginated page of one author's posts (profile grids) ──
  /// Mirrors getUserPostsStream filtering but fetches only [limit] rows from
  /// [offset], enabling infinite scroll on profile publication lists.
  /// Task 42: ALL filters are applied SERVER-SIDE now, so a full [limit] page
  /// of matching rows comes back. Previously the DB page was fetched first
  /// and filtered client-side afterwards — pages shrank whenever drafts,
  /// private posts or reposts were interleaved, and the profile grid's
  /// `page.length < limit` has-more heuristic then stopped the infinite
  /// scroll after ~2 pages even for authors with hundreds of posts.
  Future<List<PostModel>> fetchUserPostsPage(
    String uid, {
    String? postType,
    String? excludeType,
    String? privacy,
    String? status,
    int offset = 0,
    int limit = 18,
    bool includeCollab = false,
  }) async {
    try {
      if (!await _canViewUserPosts(uid)) return [];
      var query = _sb.from('posts').select()
          .eq('is_original', true)
          .eq('is_deleted', false);
      // Shabdika 3.0 — Collaboration: profile grids can also include posts
      // this user was an ACCEPTED collaborator on (array-contains filter).
      query = includeCollab
          ? query.or('author_uid.eq.$uid,collaborator_uids.cs.{$uid}')
          : query.eq('author_uid', uid);
      // Task 54 — other people never see pending/rejected review posts;
      // the author's own grids include them (blurred with a status badge).
      if (uid != currentUid) {
        query = query.or('review_status.is.null,review_status.eq.approved');
      }
      if (status != null) {
        query = query.eq('status', status);
      } else if (privacy == 'public') {
        query = query.eq('status', 'published').eq('is_public', true);
      } else if (privacy == 'private') {
        query = query.eq('status', 'published').eq('is_public', false);
      }
      if (postType != null && postType != 'All') {
        query = query.eq('type', postType.toLowerCase());
      }
      // Task 63 — separate Posts / Reels profile tabs.
      if (excludeType != null && excludeType.isNotEmpty) {
        query = query.neq('type', excludeType);
      }
      final data = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      return data
          .map((m) => PostModel.fromSupabase(Map<String, dynamic>.from(m)))
          .where((post) => !_permanentlyDeletedIds.contains(post.id))
          .toList();
    } catch (e) {
      print('SupabaseService.fetchUserPostsPage: $e');
      return [];
    }
  }

  /// Returns UIDs from the given set whose account `is_private = true`.
  Future<Set<String>> _getPrivateAuthorUids(Set<String> authorUids) async {
    if (authorUids.isEmpty) return {};
    try {
      final res = await _sb.from('users')
          .select('uid')
          .inFilter('uid', authorUids.toList())
          .eq('is_private', true);
      return Set<String>.from(res.map((r) => r['uid'] as String));
    } catch (_) {
      return {};
    }
  }

  /// Returns true if the current viewer is allowed to see posts from [authorUid].
  /// Public accounts: always true.
  /// Private accounts: only the author themselves, or users who follow the author.
  Future<bool> _canViewUserPosts(String authorUid) async {
    final viewerUid = currentUid;
    if (viewerUid == authorUid) return true;
    final profile = await getUserProfile(authorUid);
    if (profile == null || !profile.isPrivate) return true;
    if (viewerUid == null) return false;
    final followingSet = await _getFollowingSet(viewerUid);
    return followingSet.contains(authorUid);
  }

  /// Batch version of [_canViewUserPosts]: given a set of author UIDs,
  /// returns the subset whose posts should be hidden from the current viewer.
  Future<Set<String>> _blockedPrivateAuthorUids(Set<String> authorUids) async {
    final viewerUid = currentUid;
    if (authorUids.isEmpty) return {};
    final privateAuthors = await _getPrivateAuthorUids(authorUids);
    if (privateAuthors.isEmpty) return {};
    if (viewerUid == null) return privateAuthors;
    privateAuthors.remove(viewerUid); // viewer can always see their own posts
    if (privateAuthors.isEmpty) return {};
    final followingSet = await _getFollowingSet(viewerUid);
    return privateAuthors.where((uid) => !followingSet.contains(uid)).toSet();
  }

  /// Returns the set of UIDs the current user follows (cached aggressively).
  Future<Set<String>> _getFollowingSet(String uid) async {
    final cacheKey = 'following_set|$uid';
    if (_cache[cacheKey] is Set<String>) return _cache[cacheKey] as Set<String>;
    try {
      final res = await _sb.from('follows')
          .select('following_uid')
          .eq('follower_uid', uid);
      final set = Set<String>.from(res.map((r) => r['following_uid'] as String));
      _cache[cacheKey] = set;
      return set;
    } catch (_) {
      return {};
    }
  }

  Stream<List<PostModel>> getUserPostsStream(String uid, {String? postType, String? excludeType, String? privacy, String? status, int? limit, bool includeCollab = false}) {
    return _pollStream<List<PostModel>>(
      cacheKey: '${userPostsCacheKey(uid, postType: postType, excludeType: excludeType, privacy: privacy, status: status, limit: limit)}${includeCollab ? '|collab' : ''}',
      defaultValue: [],
      fetch: () async {
        // Block non-followers from fetching posts of a private account.
        if (!await _canViewUserPosts(uid)) return [];
        // Task 42: filters applied SERVER-SIDE so the optional [limit] page
        // is filled with matching rows only — the old fetch-then-filter order
        // could return under-filled pages whenever drafts / private posts /
        // reposts were interleaved, so grids looked like they "stopped".
        var query = _sb.from('posts').select()
            .eq('is_original', true)
            .eq('is_deleted', false);
        // Shabdika 3.0 — Collaboration: profile grids can also include posts
        // this user was an ACCEPTED collaborator on (array-contains filter).
        query = includeCollab
            ? query.or('author_uid.eq.$uid,collaborator_uids.cs.{$uid}')
            : query.eq('author_uid', uid);
        // Task 54 — hide pending/rejected review posts from everyone but the
        // author (same rule as fetchUserPostsPage).
        if (uid != currentUid) {
          query = query.or('review_status.is.null,review_status.eq.approved');
        }
        if (status != null) {
          query = query.eq('status', status);
        } else if (privacy == 'public') {
          query = query.eq('status', 'published').eq('is_public', true);
        } else if (privacy == 'private') {
          query = query.eq('status', 'published').eq('is_public', false);
        }
        if (postType != null && postType != 'All') {
          query = query.eq('type', postType.toLowerCase());
        }
        // Task 63 — separate Posts / Reels profile tabs.
        if (excludeType != null && excludeType.isNotEmpty) {
          query = query.neq('type', excludeType);
        }
        // Shabdika 2.0: optional cap so profile grids stream only the first
        // page; older posts load via fetchUserPostsPage (infinite scroll).
        final data = await (limit != null
            ? query.order('created_at', ascending: false).limit(limit)
            : query.order('created_at', ascending: false));
        final posts = data.map((m) => PostModel.fromSupabase(Map<String, dynamic>.from(m)))
            .where((post) => !_permanentlyDeletedIds.contains(post.id))
            .toList();
        return posts;
      },
    );
  }

  Stream<PostModel?> getPostStream(String postId) {
    return _pollStream<PostModel?>(
      cacheKey: 'post|$postId',
      defaultValue: null,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final res = await _sb.from('posts').select().eq('id', postId).maybeSingle();
        if (res == null) return null;
        final post = PostModel.fromSupabase(res);
        if (!await _canViewUserPosts(post.authorUid)) return null;
        return post;
      },
    );
  }

  // ── Task 54: age verification + age-restricted review queue ──────────────

  static bool? _ageVerifiedCache;

  /// True when the signed-in user has passed the one-time 18+ verification.
  /// Cached for the session; the cache is refreshed after a successful
  /// [verifyMyAge] call.
  Future<bool> isAgeVerified() async {
    if (_ageVerifiedCache != null) return _ageVerifiedCache!;
    final uid = currentUid;
    if (uid == null) return false;
    try {
      final res = await _sb.from('users')
          .select('age_verified_at')
          .eq('uid', uid)
          .maybeSingle();
      final verified = res != null && res['age_verified_at'] != null;
      _ageVerifiedCache = verified;
      return verified;
    } catch (e) {
      print('SupabaseService.isAgeVerified: $e');
      return false;
    }
  }

  /// Shabdika 3.0 revision 1 — updates the user's birthday (date of birth).
  /// Powers the Happy Birthday pill on posts/profile and the balloon
  /// celebration; badges only ever show on the actual birthday because both
  /// the feed (get_today_birthdays) and the profile (is_user_birthday_today)
  /// evaluate server-side against the current day.
  Future<bool> updateBirthday(DateTime dateOfBirth) async {
    try {
      final dob = '${dateOfBirth.year.toString().padLeft(4, '0')}-'
          '${dateOfBirth.month.toString().padLeft(2, '0')}-'
          '${dateOfBirth.day.toString().padLeft(2, '0')}';
      final ok = await _sb.rpc('update_my_birthday', params: {'p_dob': dob});
      if (ok == true) {
        await AuthService.instance.loadProfile();
      }
      return ok == true;
    } catch (e) {
      print('SupabaseService.updateBirthday: $e');
      return false;
    }
  }

  /// Submits the user's date of birth for the one-time 18+ verification.
  /// Returns false when the DOB is under 18 (or the RPC rejects).
  Future<bool> verifyMyAge(DateTime dateOfBirth) async {
    try {
      final dob = '${dateOfBirth.year.toString().padLeft(4, '0')}-'
          '${dateOfBirth.month.toString().padLeft(2, '0')}-'
          '${dateOfBirth.day.toString().padLeft(2, '0')}';
      final ok = await _sb.rpc('verify_my_age', params: {'p_dob': dob});
      final verified = ok == true;
      if (verified) _ageVerifiedCache = true;
      return verified;
    } catch (e) {
      print('SupabaseService.verifyMyAge: $e');
      return false;
    }
  }

  /// Admin: posts waiting for the age-restricted review, oldest request first
  /// is nicer for fairness — but newest first keeps the queue fresh. Using
  /// newest first to match the rest of the app.
  Future<List<PostModel>> fetchPendingReviewPosts({int limit = 100}) async {
    try {
      final data = await _sb.from('posts').select()
          // Task 54 hotfix — pending posts AND any age-restricted post that
          // somehow slipped through without its pending stamp (self-heal
          // backstop so the admin queue can never miss one).
          .or('review_status.eq.pending,and(age_restricted.eq.true,review_status.is.null)')
          .eq('is_deleted', false)
          .order('created_at', ascending: false)
          .limit(limit);
      return data
          .map((m) => PostModel.fromSupabase(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      print('SupabaseService.fetchPendingReviewPosts: $e');
      return [];
    }
  }

  /// Admin: posts that already went through the review (approved/rejected).
  Future<List<PostModel>> fetchReviewedPosts({int limit = 60}) async {
    try {
      final data = await _sb.from('posts').select()
          .inFilter('review_status', ['approved', 'rejected'])
          .eq('is_deleted', false)
          .order('reviewed_at', ascending: false)
          .limit(limit);
      return data
          .map((m) => PostModel.fromSupabase(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      print('SupabaseService.fetchReviewedPosts: $e');
      return [];
    }
  }

  /// Admin: approve or reject a pending age-restricted post. The RPC updates
  /// the post AND inserts the author notification in one server-side step.
  ///
  /// Task 55 — bulletproofing: the RPC itself is healthy (verified live via
  /// PostgREST with anon AND authenticated JWTs), but staff admins log in
  /// WITHOUT a Supabase session and some devices carried expired tokens, so
  /// the RPC path could fail with 401/PGRST errors. Now:
  ///   1. an expired local session is refreshed first,
  ///   2. the RPC is attempted,
  ///   3. on ANY RPC failure we fall back to a DIRECT posts.update +
  ///      notifications.insert (both RLS-permitted) so the review action
  ///      still lands; only a double failure surfaces an error.
  Future<void> adminReviewPost(String postId, {required bool approve}) async {
    // 1) Refresh an expired session so PostgREST doesn't bounce the JWT.
    try {
      final session = _sb.auth.currentSession;
      final expiresAt = session?.expiresAt; // seconds since epoch (may be null)
      final expired = expiresAt != null &&
          DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000)
              .isBefore(DateTime.now());
      if (expired) {
        await _sb.auth.refreshSession();
      }
    } catch (_) {}

    // 2) Preferred path: the server-side RPC (atomic update + notification).
    try {
      await _sb.rpc('admin_review_post', params: {
        'p_post_id': postId,
        'p_action': approve ? 'approve' : 'reject',
      });
      return;
    } catch (e) {
      print('adminReviewPost: RPC failed, falling back to direct update: $e');
    }

    // 3) Fallback: direct table writes (RLS permits authenticated users).
    try {
      await _sb.from('posts').update({
        'review_status': approve ? 'approved' : 'rejected',
        'reviewed_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', postId);
    } catch (e) {
      throw Exception('Review failed — could not update the post: $e');
    }
    // Best-effort author notification (never blocks the review result).
    try {
      final rows = await _sb.from('posts').select('author_uid, title, caption, content')
          .eq('id', postId).limit(1);
      if (rows.isNotEmpty) {
        final row = Map<String, dynamic>.from(rows.first);
        final author = (row['author_uid'] ?? '') as String;
        final title = ((row['title'] ?? row['caption'] ?? row['content'] ?? 'your post') as String)
            .trim();
        final shown = title.isEmpty ? 'your post' : title;
        await _sb.from('notifications').insert({
          'recipient_uid': author,
          'sender_uid': _sb.auth.currentUser?.id ?? '',
          'sender_name': 'Shabdika Team',
          'type': 'post_review',
          'target_id': postId,
          'content': approve
              ? 'Your post "$shown" passed review and is now live 🎉'
              : 'Your post "$shown" was rejected after review by our team.',
          'is_read': false,
          'count': 1,
        });
      }
    } catch (e) {
      print('adminReviewPost: notification insert skipped: $e');
    }
  }

  // ── Task 55 — Admin-managed Background Music (BGM) catalog ─────────────
  // The old 17 hardcoded demo tracks are removed. The live catalog is the
  // `bgm_tracks` table + files in post_media/bgm/<category>/ — added and
  // removed by the admin from the dashboard's "Background Music" page.

  /// Live BGM catalog (polled like every other stream so the picker
  /// refreshes itself when the admin adds or removes music).
  Stream<List<BgmTrack>> getBgmTracksStream() {
    return _pollStream<List<BgmTrack>>(
      cacheKey: 'bgm_tracks',
      defaultValue: const <BgmTrack>[],
      fetch: () => _fetchBgmTracks(),
    );
  }

  /// Cached catalog for first-frame paints (null until the first fetch).
  List<BgmTrack>? getCachedBgmTracks() {
    final v = _cache['bgm_tracks'];
    return v is List<BgmTrack> ? v : null;
  }

  Future<List<BgmTrack>> _fetchBgmTracks() async {
    final data = await _sb.from('bgm_tracks').select()
        .eq('is_active', true)
        .order('category', ascending: true)
        .order('sort_order', ascending: true)
        .order('created_at', ascending: false)
        .limit(300);
    return data
        .map((m) => BgmTrack.fromSupabase(Map<String, dynamic>.from(m)))
        .toList();
  }

  /// Re-fetch + broadcast so admin edits appear instantly in the picker.
  /// Public: also used as the admin page's pull-to-refresh action.
  Future<void> refreshBgmTracks() async {
    try {
      final list = await _fetchBgmTracks();
      _cache['bgm_tracks'] = list;
      _notifyPollStreams('bgm_tracks', list);
    } catch (e) {
      print('SupabaseService.refreshBgmTracks: $e');
    }
  }

  String _bgmSlug(String raw) {
    final s = raw.trim().toLowerCase();
    final slug = s.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    return (slug.isEmpty || slug == '-') ? 'other' : slug;
  }

  /// Admin: upload a music file into post_media/bgm/<category>/ and register
  /// it in `bgm_tracks`. Returns the created track. Throws with the real
  /// reason (storage or DB) so the admin UI can surface it.
  Future<BgmTrack> addBgmTrack({
    required String title,
    String artist = '',
    required String category,
    required File file,
    required int durationSec,
    void Function(String message)? onStatus,
  }) async {
    final slug = _bgmSlug(category);
    onStatus?.call('Uploading "$title"...');
    final url = await uploadMedia(
      file: file,
      path: 'bgm/$slug',
      bucket: 'post_media',
      onStatus: onStatus,
    );

    // Derive the storage path from the returned public URL so deletion can
    // remove the exact object later.
    String storagePath = 'bgm/$slug';
    const marker = '/object/public/post_media/';
    final idx = url.indexOf(marker);
    if (idx >= 0) {
      storagePath = url.substring(idx + marker.length).split('?').first;
    }

    final row = await _sb.from('bgm_tracks').insert({
      'title': title.trim(),
      if (artist.trim().isNotEmpty) 'artist': artist.trim(),
      'category': category.trim(),
      'file_path': storagePath,
      'public_url': url,
      'duration_seconds': durationSec,
      'file_size_bytes': file.existsSync() ? file.lengthSync() : 0,
      'created_by': currentUid ?? '',
    }).select().single();
    final track = BgmTrack.fromSupabase(Map<String, dynamic>.from(row));
    // Task 58 — expose the new track in the reel music library as well.
    unawaited(_syncLibrarySound(track, isActive: true));
    unawaited(refreshBgmTracks());
    return track;
  }

  /// Task 58 — mirrors a bgm_tracks row into the `sounds` table
  /// (kind = 'library') so the reel music library always matches the catalog.
  Future<void> _syncLibrarySound(BgmTrack track, {bool isActive = true}) async {
    try {
      final existing = await _sb.from('sounds')
          .select('id')
          .eq('kind', 'library')
          .eq('audio_url', track.url)
          .eq('title', track.title)
          .limit(1);
      if ((existing as List).isNotEmpty) {
        await _sb.from('sounds').update({'is_active': isActive}).eq('id', existing.first['id']);
      } else if (isActive) {
        await _sb.from('sounds').insert({
          'title': track.title,
          'kind': 'library',
          'author_uid': currentUid,
          'author_name': 'Shabdika',
          'audio_url': track.url,
          'duration_seconds': track.durationSec,
        });
      }
    } catch (e) {
      debugPrint('_syncLibrarySound: $e');
    }
  }

  /// Admin: remove a track — deletes the Storage object (best-effort) and the
  /// catalog row. Both are RLS-permitted for the dashboard's admin session.
  /// Task 58: the matching library sound is deactivated (not deleted — reels
  /// that already use it keep their attribution).
  Future<void> deleteBgmTrack(BgmTrack track) async {
    try {
      if (track.storagePath.isNotEmpty) {
        await _sb.storage.from('post_media').remove([track.storagePath]);
      }
    } catch (e) {
      print('deleteBgmTrack: storage remove failed (row is still deleted): $e');
    }
    await _sb.from('bgm_tracks').delete().eq('id', track.id);
    try {
      final existing = await _sb.from('sounds')
          .select('id')
          .eq('kind', 'library')
          .eq('audio_url', track.url)
          .eq('title', track.title)
          .limit(1);
      if ((existing as List).isNotEmpty) {
        await _sb.from('sounds').update({'is_active': false}).eq('id', existing.first['id']);
      }
    } catch (e) {
      debugPrint('deleteBgmTrack sounds sync: $e');
    }
    await refreshBgmTracks();
  }

  Stream<List<PostModel>> getEvergreenPostsStream() {
    return _pollStream<List<PostModel>>(
      cacheKey: 'evergreen',
      defaultValue: [],
      fetch: () async {
        // Task 57 (Disk IO rescue round 2): bounded window. Evergreen is a
        // curated list (live count: 0 rows) — without a limit this poll
        // re-read the whole posts table every cycle (100k+ full scans).
        // The partial idx_posts_evergreen makes the fetch an instant empty
        // index scan, and 100 caps the worst future case.
        final data = await _sb.from('posts').select()
            .eq('is_evergreen', true)
            .order('created_at', ascending: false)
            .limit(100);
        var posts = data.map((m) => PostModel.fromSupabase(m)).toList();
        // Apply in-memory block cache first (instant, no extra DB round-trip).
        final allBlocked = {..._myBlockedUids, ..._blockedByUids};
        if (allBlocked.isNotEmpty) {
          posts = posts.where((p) => !allBlocked.contains(p.authorUid)).toList();
        }
        return posts;
      },
    );
  }

  Stream<List<PostModel>> getPostsByHashtag(String hashtag) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'hashtag|$hashtag',
      defaultValue: [],
      fetch: () async {
        // Search caption for #hashtag text AND the tags array for stored tags.
        // This covers both old posts (tags not populated) and new ones (tags stored).
        final data = await _sb
            .from('posts')
            .select()
            .eq('status', 'published')
            .eq('is_public', true)
            .or('review_status.is.null,review_status.eq.approved')
            .ilike('caption', '%#$hashtag%')
            .order('likes_count', ascending: false)
            .limit(100);
        // Also fetch posts that have the tag stored in the tags array.
        final tagData = await _sb
            .from('posts')
            .select()
            .eq('status', 'published')
            .eq('is_public', true)
            .or('review_status.is.null,review_status.eq.approved')
            .contains('tags', [hashtag])
            .order('likes_count', ascending: false)
            .limit(100);
        // Merge, deduplicate by id, sort by likes.
        final merged = <String, Map<String, dynamic>>{};
        for (final d in [...data, ...tagData]) {
          merged[d['id'] as String] = d;
        }
        var posts = merged.values
            .map((d) => PostModel.fromSupabase(d))
            .where((p) => !p.isDeleted)
            .toList()
          ..sort((a, b) => b.likesCount.compareTo(a.likesCount));
        // Strip posts from private accounts that the viewer doesn't follow.
        final blocked = await _blockedPrivateAuthorUids(posts.map((p) => p.authorUid).toSet());
        if (blocked.isNotEmpty) {
          posts = posts.where((p) => !blocked.contains(p.authorUid)).toList();
        }
        return posts;
      },
    );
  }

  Stream<List<PostModel>> getRepostsStream(String uid) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'reposts|$uid',
      defaultValue: [],
      fetch: () async {
        final data = await _sb.from('posts').select()
            .eq('reposted_by_uid', uid)
            .order('created_at', ascending: false);
        var reposts = data.map((e) => PostModel.fromSupabase(e))
            .where((p) =>
                !_permanentlyDeletedIds.contains(p.id) &&
                (p.originalPostId == null || !_permanentlyDeletedIds.contains(p.originalPostId!)))
            .toList();

        // Older reposts don't have background_color copied — fetch from originals.
        final missingColorIds = reposts
            .where((p) => p.originalPostId != null &&
                (p.backgroundColor == null || p.backgroundColor!.isEmpty))
            .map((p) => p.originalPostId!)
            .toSet()
            .toList();
        if (missingColorIds.isNotEmpty) {
          try {
            final originals = await _sb
                .from('posts')
                .select('id, background_color, text_color')
                .inFilter('id', missingColorIds);
            final colorMap = <String, Map<String, dynamic>>{
              for (final o in originals) o['id'] as String: o,
            };
            reposts = reposts.map((p) {
              if (p.originalPostId != null && colorMap.containsKey(p.originalPostId)) {
                final orig = colorMap[p.originalPostId]!;
                return p.copyWith(
                  backgroundColor: orig['background_color'] as String? ?? p.backgroundColor,
                  textColor: orig['text_color'] as String? ?? p.textColor,
                );
              }
              return p;
            }).toList();
          } catch (_) {}
        }
        return reposts;
      },
    );
  }

  /// Computes writing streak and per-day post counts for the last 30 days.
  /// Returns a map with keys:
  ///   'currentStreak'   (int)
  ///   'longestStreak'   (int, within last 60 days)
  ///   'totalLast30'     (int)
  ///   'weeklyAverage'   (double)
  ///   'dailyCounts'     (Map<String, int>  — 'yyyy-MM-dd' → count, last 30 days)
  Future<Map<String, dynamic>> getWritingStats(String uid) async {
    final since60 = DateTime.now().toUtc().subtract(const Duration(days: 60));
    final since7  = DateTime.now().toUtc().subtract(const Duration(days: 7));
    final since = since60;
    final data = await _sb
        .from('posts')
        .select('created_at')
        .eq('author_uid', uid)
        .eq('status', 'published')
        .filter('original_post_id', 'is', 'null')
        .gte('created_at', since.toIso8601String())
        .order('created_at', ascending: false);

    // ── Extra weekly stats (parallel fetches) ────────────────────────────────
    final since7Str = since7.toIso8601String();
    final futures = await Future.wait([
      // 0 — comments made this week
      _sb.from('comments').select('id').eq('author_uid', uid).gte('created_at', since7Str),
      // 1 — reposts made this week
      _sb.from('posts').select('id').eq('reposted_by_uid', uid).gte('created_at', since7Str),
      // 2 — new followers this week
      _sb.from('follows').select('id').eq('following_uid', uid).gte('created_at', since7Str),
      // 3 — likes received this week (on original posts only)
      _sb.from('engagements').select('id').eq('type', 'like').gte('created_at', since7Str),
      // 4 — comments received this week
      // 4 — unused placeholder (keep index alignment)
      Future.value(<dynamic>[]),
    ]);
    final commentsThisWeek  = (futures[0] as dynamic).length as int;
    final repostsThisWeek   = (futures[1] as dynamic).length as int;
    final followersThisWeek = (futures[2] as dynamic).length as int;

    // Group by local date string (yyyy-MM-dd).
    final Map<String, int> countByDate = {};
    for (final row in data) {
      final dt = DateTime.tryParse(row['created_at'].toString())?.toLocal();
      if (dt == null) continue;
      final key =
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      countByDate[key] = (countByDate[key] ?? 0) + 1;
    }

    // Current streak — count backwards from today.
    int currentStreak = 0;
    final now = DateTime.now().toLocal();
    for (int i = 0; i < 60; i++) {
      final d = now.subtract(Duration(days: i));
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      if ((countByDate[key] ?? 0) > 0) {
        currentStreak++;
      } else if (i > 0) {
        // Allow today to be zero without breaking the streak.
        break;
      }
    }

    // Longest streak within the window.
    int longestStreak = 0;
    int runningStreak = 0;
    for (int i = 59; i >= 0; i--) {
      final d = now.subtract(Duration(days: i));
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      if ((countByDate[key] ?? 0) > 0) {
        runningStreak++;
        if (runningStreak > longestStreak) longestStreak = runningStreak;
      } else {
        runningStreak = 0;
      }
    }

    // Daily counts for the last 30 days only (for the chart).
    final Map<String, int> last30 = {};
    int total30 = 0;
    for (int i = 29; i >= 0; i--) {
      final d = now.subtract(Duration(days: i));
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final cnt = countByDate[key] ?? 0;
      last30[key] = cnt;
      total30 += cnt;
    }

    return {
      'currentStreak':    currentStreak,
      'longestStreak':    longestStreak,
      'totalLast30':      total30,
      'weeklyAverage':    (total30 / 4.0),
      'dailyCounts':      last30,
      'commentsThisWeek': commentsThisWeek,
      'repostsThisWeek':  repostsThisWeek,
      'followersThisWeek': followersThisWeek,
    };
  }

  Stream<List<PostModel>> getSavedPostsStream(String uid) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'saved|$uid',
      defaultValue: [],
      fetch: () async {
        final savedData = await _sb.from('engagements').select()
            .eq('user_uid', uid)
            .eq('type', 'save')
            .order('created_at', ascending: false);
        final postIds = savedData.map((e) => e['target_id'] as String).toList();
        if (postIds.isEmpty) return [];
        final postsData = await _sb.from('posts').select().inFilter('id', postIds);
        return postsData.map((e) => PostModel.fromSupabase(e)).toList();
      },
    );
  }

  Stream<List<PostModel>> getChallengePosts(String challengeId, {required String category, required DateTime? startTime}) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'cposts|$challengeId|$category',
      defaultValue: [],
      interval: const Duration(seconds: 45),
      fetch: () async {
        // 1. First, try to get posts explicitly marked with this challenge_id
        final explicitData = await _sb.from('posts').select()
            .eq('challenge_id', challengeId)
            .eq('status', 'published')
            .order('created_at', ascending: false);
        
        final explicitPosts = explicitData.map((e) => PostModel.fromSupabase(e)).toList();

        // 2. Fallback/Legacy: Get Participants and match by timing/category
        final pData = await _sb.from('challenge_participants').select('user_uid').eq('challenge_id', challengeId);
        final pUids = pData.map((e) => e['user_uid'] as String).toList();
        
        if (pUids.isEmpty) return explicitPosts;

        var query = _sb.from('posts').select()
            .inFilter('author_uid', pUids)
            .eq('status', 'published')
            .isFilter('challenge_id', null); // Avoid duplicates with explicit check
        
        if (startTime != null) {
          query = query.gte('created_at', startTime.toUtc().toIso8601String());
        }

        final legacyData = await query.order('created_at', ascending: false);
        final legacyPosts = legacyData.map((e) => PostModel.fromSupabase(e)).toList();

        // Filter legacy posts by flexible category matching in Dart
        final filteredLegacy = legacyPosts.where((p) {
          final cCat = category.toLowerCase().trim();
          final pCat = p.category.toLowerCase().trim();
          
          if (cCat == pCat) return true;
          if (cCat.contains(pCat) || pCat.contains(cCat)) return true;
          
          String normalize(String s) => s.replaceAll('&', 'and').replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (normalize(cCat) == normalize(pCat)) return true;
          
          return false;
        }).toList();

        // Merge and sort
        final merged = [...explicitPosts, ...filteredLegacy];
        merged.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return merged;
      },
    );
  }

  Future<List<Map<String, dynamic>>> getJoinedChallengesByCategory(String category) async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      // 1. Fetch active and upcoming challenges directly
      final data = await _sb.from('challenges').select();
      final list = List<Map<String, dynamic>>.from(data);
      
      // 2. Filter in Dart: must contain the user UID in 'participants' list AND match category
      return list.where((c) {
        // Status check
        final status = c['status']?.toString().toLowerCase() ?? '';
        if (status == 'ended' || status == 'results_announced') return false;

        // Participation check (Main source of truth)
        final participants = List<String>.from(c['participants'] ?? []);
        if (!participants.contains(uid)) return false;
        
        // Category matching (Extremely flexible)
        final cCat = (c['category']?.toString() ?? '').toLowerCase().trim();
        final pCat = category.toLowerCase().trim();
        
        if (cCat == pCat) return true;
        if (cCat.contains(pCat) || pCat.contains(cCat)) return true;
        
        String normalize(String s) => s.replaceAll('&', 'and').replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (normalize(cCat) == normalize(pCat)) return true;

        // Any word overlap (3+ chars)
        final cWords = cCat.split(RegExp(r'[^a-z0-9]')).where((w) => w.length >= 3).toSet();
        final pWords = pCat.split(RegExp(r'[^a-z0-9]')).where((w) => w.length >= 3).toSet();
        if (cWords.intersection(pWords).isNotEmpty) return true;

        return false;
      }).toList();
    } catch (e) {
      print('SupabaseService.getJoinedChallengesByCategory: $e');
      return [];
    }
  }

  Future<List<PostModel>> searchPosts(String query) async {
    try {
      final data = await _sb.from('posts').select().textSearch('search_vector', query)
          .or('review_status.is.null,review_status.eq.approved')
          .limit(20);
      return data.map((m) => PostModel.fromSupabase(m)).toList();
    } catch (e) {
      print('SupabaseService.searchPosts: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> searchHashtags(String query) async {
    final cleanQuery = query.replaceAll('#', '').trim().toLowerCase();
    try {
      if (cleanQuery.isEmpty) {
        // Fast path: use pre-computed hashtags table if available.
        try {
          final tableRes = await _sb.from('hashtags').select().order('posts_count', ascending: false).limit(10);
          if ((tableRes as List).isNotEmpty) return List<Map<String, dynamic>>.from(tableRes);
        } catch (_) {}
      }
      // Count hashtags live from post captions AND stored tags array.
      List<dynamic> data;
      if (cleanQuery.isEmpty) {
        data = await _sb.from('posts').select('caption, tags').eq('status', 'published').limit(200);
      } else {
        data = await _sb.from('posts').select('caption, tags')
            .eq('status', 'published')
            .ilike('caption', '%#$cleanQuery%')
            .limit(100);
      }
      final tagCounts = <String, int>{};
      for (final row in data) {
        // Extract from caption text
        final caption = (row['caption'] as String? ?? '').toLowerCase();
        for (final match in RegExp(r'#(\w+)').allMatches(caption)) {
          final tag = match.group(1)!;
          if (cleanQuery.isEmpty || tag.startsWith(cleanQuery)) {
            tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
          }
        }
        // Also extract from stored tags array
        final tags = List<String>.from(row['tags'] ?? []);
        for (final tag in tags) {
          final t = tag.toLowerCase();
          if (cleanQuery.isEmpty || t.startsWith(cleanQuery)) {
            tagCounts[t] = (tagCounts[t] ?? 0) + 1;
          }
        }
      }
      if (tagCounts.isEmpty && cleanQuery.isNotEmpty) {
        // Fall back to hashtags table as last resort.
        try {
          final tableRes = await _sb.from('hashtags').select()
              .ilike('name', '%$cleanQuery%')
              .order('posts_count', ascending: false)
              .limit(10);
          return List<Map<String, dynamic>>.from(tableRes);
        } catch (_) {}
        return [];
      }
      final sorted = tagCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      return sorted.take(10).map((e) => <String, dynamic>{'name': e.key, 'posts_count': e.value}).toList();
    } catch (e) {
      debugPrint('SupabaseService.searchHashtags: $e');
      return [];
    }
  }

  Future<List<UserModel>> searchUsers(String query) async {
    final cleanQuery = query.replaceAll('@', '').toLowerCase();
    if (cleanQuery.isEmpty) return [];
    try {
      final res = await _sb.from('users').select()
          .or('display_name.ilike.%$cleanQuery%,username.ilike.%$cleanQuery%')
          .order('followers_count', ascending: false).limit(10);
      return res.map((m) => UserModel.fromSupabase(m)).toList();
    } catch (e) {
      print('SupabaseService.searchUsers: $e');
      return [];
    }
  }

  /// Task 69 — admin-side search over ALL registered users, used by the
  /// "Promote Registered User" flow in the staff dashboard. Unlike
  /// [searchUsers] (name/username only) this also matches the email column,
  /// so the admin can find a person by the exact address they signed up
  /// with — that email is what ties the promotion to their app account and
  /// lets them later log into the staff dashboard with Google or their app
  /// credentials.
  Future<List<UserModel>> searchRegisteredUsers(String query) async {
    final cleanQuery = query.replaceAll('@', '').trim().toLowerCase();
    if (cleanQuery.isEmpty) return [];
    try {
      final res = await _sb.from('users').select()
          .or('display_name.ilike.%$cleanQuery%,username.ilike.%$cleanQuery%,email.ilike.%$cleanQuery%')
          .order('followers_count', ascending: false)
          .limit(15);
      return res.map((m) => UserModel.fromSupabase(m)).toList();
    } catch (e) {
      print('SupabaseService.searchRegisteredUsers: $e');
      return [];
    }
  }

  Future<List<UserModel>> searchUsersForMention(String query) async {
    final cleanQuery = query.replaceAll('@', '').toLowerCase();
    final viewerUid = currentUid;
    try {
      final data = cleanQuery.isEmpty
          ? await _sb.from('users').select().order('followers_count', ascending: false).limit(10)
          : await _sb.from('users').select().ilike('username', '%$cleanQuery%').limit(10);
      var users = data.map((e) => UserModel.fromSupabase(e)).toList();

      // Never suggest the current user to themselves.
      if (viewerUid != null) {
        users = users.where((u) => u.uid != viewerUid).toList();
      }

      // Private accounts: only show in suggestions if the tagger already follows them.
      // (Instagram rule: you can only tag a private user if you follow them.)
      final privateUsers = users.where((u) => u.isPrivate).toList();
      if (privateUsers.isNotEmpty) {
        if (viewerUid == null) {
          users = users.where((u) => !u.isPrivate).toList();
        } else {
          final followingSet = await _getFollowingSet(viewerUid);
          users = users
              .where((u) => !u.isPrivate || followingSet.contains(u.uid))
              .toList();
        }
      }

      return users;
    } catch (e) {
      print('SupabaseService.searchUsersForMention: $e');
      return [];
    }
  }

  /// [forceFresh] skips the cache READ (still refreshes the cache after the
  /// fetch). Callers that MUST observe fresh moderation state — the own
  /// profile poll stream, admin restrict/unrestrict propagation — pass true,
  /// otherwise a previously-cached restricted profile would be served forever
  /// and an admin unrestrict would never reach the user without a re-login.
  Future<UserModel?> getUserProfile(String uid, {bool forceFresh = false}) async {
    if (uid.isEmpty) return null;
    // Serve from cache when available so callers (e.g. repeated FutureBuilders
    // in fast-rebuilding screens) don't keep showing "Loading..." while a fresh
    // fetch is in-flight.
    if (!forceFresh) {
      final cached = _cache['user|$uid'];
      if (cached is UserModel) return cached;
    }
    try {
      final data = await _sb.from('users').select().eq('uid', uid).maybeSingle();
      if (data == null) return null;
      final model = UserModel.fromSupabase(data);
      _cache['user|$uid'] = model;
      return model;
    } catch (e) {
      print('SupabaseService.getUserProfile: $e');
      return null;
    }
  }

  Stream<UserModel?> getUserStream(String uid) {
    return _pollStream<UserModel?>(
      cacheKey: 'user|$uid',
      defaultValue: null,
      interval: const Duration(seconds: 60),
      fetch: () async {
        final data = await _sb.from('users').select().eq('uid', uid).maybeSingle();
        return data == null ? null : UserModel.fromSupabase(data);
      },
    );
  }

  /// Full directory of active users. ONE shared poll (cacheKey without the
  /// query) — the search screen filters this list locally per keystroke,
  /// so results are instant with zero per-keystroke network traffic.
  Stream<List<UserModel>> getUsersDirectoryStream() {
    return _pollStream<List<UserModel>>(
      cacheKey: 'users|directory',
      defaultValue: [],
      interval: const Duration(seconds: 120),
      fetch: () async {
        final data = await _sb
            .from('users')
            .select()
            .neq('status', 'permanently_deleted');
        return data.map((m) => UserModel.fromSupabase(m)).toList();
      },
    );
  }

  /// Admin-filtered user stream (Verified / Pending / Blocked dashboards).
  /// Kept separate from the search directory — admins need server-fresh
  /// moderation fields and their own cache keys.
  Stream<List<UserModel>> getUsersStream({required String searchQuery, String filter = 'All'}) {
    return _pollStream<List<UserModel>>(
      cacheKey: 'users|$searchQuery|$filter',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('users').select().neq('status', 'permanently_deleted');

        var users = data.map((m) => UserModel.fromSupabase(m)).toList();
        if (searchQuery.isNotEmpty) {
          final q = searchQuery.toLowerCase();
          users = users.where((u) =>
            u.name.toLowerCase().contains(q) ||
            u.username.toLowerCase().contains(q)).toList();
        }

        switch (filter) {
          case 'Verified': return users.where((u) => u.isVerified).toList();
          case 'Pending': return users.where((u) => u.verificationStatus == 'pending').toList();
          case 'Blocked': return users.where((u) => u.isBlocked).toList();
          default: return users;
        }
      },
    );
  }

  /// Shabdika 2.0 — prefetch a user's followers + following lists into the
  /// poll cache. Called when a profile opens, so tapping the Followers /
  /// Following stat paints the list INSTANTLY (cached value emitted
  /// synchronously) instead of waiting for a cold two-query fetch.
  Future<void> warmFollowLists(String uid) async {
    try {
      final maps = await _sb.from('follows').select().eq('following_uid', uid);
      final uids = maps.map((m) => m['follower_uid'] as String).toList();
      List<UserModel> followers = [];
      if (uids.isNotEmpty) {
        final data = await _sb.from('users').select().inFilter('uid', uids);
        followers = data.map((m) => UserModel.fromSupabase(m))
            .where((u) => !isEitherBlocked(u.uid))
            .toList();
      }
      _cache['flwers|$uid'] = followers;
      _hydratedKeys.add('flwers|$uid');
      _notifyPollStreams('flwers|$uid', followers);
    } catch (_) {}

    try {
      final maps = await _sb.from('follows').select().eq('follower_uid', uid);
      final uids = maps.map((m) => m['following_uid'] as String).toList();
      List<UserModel> following = [];
      if (uids.isNotEmpty) {
        final data = await _sb.from('users').select().inFilter('uid', uids);
        following = data.map((m) => UserModel.fromSupabase(m))
            .where((u) => !isEitherBlocked(u.uid))
            .toList();
      }
      _cache['flwing_list|$uid'] = following;
      _hydratedKeys.add('flwing_list|$uid');
      _notifyPollStreams('flwing_list|$uid', following);
    } catch (_) {}
  }


  Future<void> updateProfile({String? name, String? bio, String? location, String? username}) async {
    final uid = currentUid;
    if (uid == null) return;
    final Map<String, dynamic> updates = {};
    if (name != null) updates['display_name'] = name;
    if (bio != null) updates['bio'] = bio;
    if (location != null) updates['location'] = location;
    if (username != null && username.isNotEmpty) {
      updates['username'] = '@${username.replaceAll('@', '')}';
    }
    if (updates.isNotEmpty) {
      updates['last_profile_update'] = DateTime.now().toUtc().toIso8601String();
      await _sb.from('users').update(updates).eq('uid', uid);
      await AuthService.instance.loadProfile();
      // Push fresh data immediately so the profile screen reflects changes without waiting for the next poll
      final fresh = await getUserProfile(uid);
      if (fresh != null) {
        _refreshUserInStreams(uid);
      }
      // Shabdika 2.0: award +10 once when the profile becomes complete
      // (bio + username + photo). Idempotent server-side RPC.
      try {
        await _sb.rpc('check_profile_completion', params: {'p_user_uid': uid});
      } catch (e) {
        print('SupabaseService.check_profile_completion: $e');
      }
    }
  }

  /// Evaluates weekly engagement thresholds and awards or removes the three
  /// weekly earned badges: hot_writer, beloved, spark.
  /// Safe to call on every session start — internally rate-limited to once per day
  /// using SharedPreferences so it never spams the DB.
  Future<void> runWeeklyBadgePipeline() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastRun = prefs.getString('badge_pipeline_run');
      final todayKey = DateTime.now().toLocal().toIso8601String().substring(0, 10);
      if (lastRun == todayKey) return; // Already ran today.
      await prefs.setString('badge_pipeline_run', todayKey);

      final since = DateTime.now().toUtc().subtract(const Duration(days: 7));
      final sinceStr = since.toIso8601String();

      // Posts in last 7 days (writing activity).
      final postsThisWeek = await _sb
          .from('posts')
          .select('id')
          .eq('author_uid', uid)
          .eq('status', 'published')
          .filter('original_post_id', 'is', 'null')
          .gte('created_at', sinceStr);

      // Likes received on my posts in last 7 days.
      final likesThisWeek = await _sb
          .from('engagements')
          .select('id')
          .eq('type', 'like')
          .gte('created_at', sinceStr)
          .inFilter('target_id',
              (postsThisWeek as List).map((r) => r['id'] as String).toList());

      // Comments received on my posts in last 7 days.
      final commentsReceivedThisWeek = await _sb
          .from('comments')
          .select('id')
          .gte('created_at', sinceStr)
          .inFilter('post_id',
              (postsThisWeek).map((r) => r['id'] as String).toList());

      // Comments MADE by me in last 7 days (active_commenter badge).
      final commentsMadeThisWeek = await _sb
          .from('comments')
          .select('id')
          .eq('author_uid', uid)
          .gte('created_at', sinceStr);

      // Reposts MADE by me in last 7 days (connector badge).
      final repostsMadeThisWeek = await _sb
          .from('posts')
          .select('id')
          .eq('reposted_by_uid', uid)
          .gte('created_at', sinceStr);

      final postCount         = (postsThisWeek           as List).length;
      final likeCount         = (likesThisWeek            as List).length;
      final commentCount      = (commentsReceivedThisWeek as List).length;
      final commentsMadeCount = (commentsMadeThisWeek     as List).length;
      final repostsMadeCount  = (repostsMadeThisWeek      as List).length;

      final row = await _sb.from('users').select('badges').eq('uid', uid).maybeSingle();
      final currentBadges = List<String>.from(row?['badges'] ?? []);
      final previousBadges = List<String>.from(currentBadges);

      bool changed = false;
      void setBadge(String badge, bool earned) {
        if (earned && !currentBadges.contains(badge)) {
          currentBadges.add(badge);
          changed = true;
        } else if (!earned && currentBadges.contains(badge)) {
          currentBadges.remove(badge);
          changed = true;
        }
      }

      setBadge('hot_writer',        postCount         >= 5);
      setBadge('beloved',           likeCount         >= 20);
      setBadge('spark',             commentCount      >= 10);
      setBadge('active_commenter',  commentsMadeCount >= 5);
      setBadge('connector',         repostsMadeCount  >= 3);

      if (changed) {
        await _sb.from('users').update({'badges': currentBadges}).eq('uid', uid);
        unawaited(AuthService.instance.loadProfile());
        // Fire badge_earned notifications for newly earned badges.
        final newlyEarned = currentBadges.where((b) => !previousBadges.contains(b));
        for (final badge in newlyEarned) {
          unawaited(triggerNotification(
            recipientUid: uid,
            type: 'badge_earned',
            targetId: 'badge_$badge',
            content: badge,
          ));
        }
      }
    } catch (e) {
      print('SupabaseService.runWeeklyBadgePipeline: $e');
    }
  }

  Future<void> updateProfilePrivacy(bool isPrivate) async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('users').update({'is_private': isPrivate}).eq('uid', uid);
    // Update cache immediately so the settings screen reflects instantly.
    final cached = _cache['user|$uid'];
    if (cached is UserModel) {
      final updated = cached.copyWith(isPrivate: isPrivate);
      _cache['user|$uid'] = updated;
      _notifyPollStreams('user|$uid', updated);
    }
    unawaited(AuthService.instance.loadProfile());
  }

  /// Task 38 — per-user voice-calls privacy (Settings → Privacy & Security).
  /// Persisted to users.calls_enabled (DEFAULT true); the server-side guard
  /// in start_voice_call enforces it for every caller.
  Future<void> updateCallsEnabled(bool enabled) async {
    final uid = currentUid;
    if (uid == null) throw Exception('Not signed in');
    await _sb.from('users').update({'calls_enabled': enabled}).eq('uid', uid);
    // Instant cache patch — settings screen + any profile UI reflects at once.
    final cached = _cache['user|$uid'];
    if (cached is UserModel) {
      final updated = cached.copyWith(callsEnabled: enabled);
      _cache['user|$uid'] = updated;
      _notifyPollStreams('user|$uid', updated);
    }
    unawaited(AuthService.instance.loadProfile());
  }

  Future<void> updateProfileImage(String? imagePath) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      String? imageUrl;
      if (imagePath != null) {
        imageUrl = await uploadMedia(file: File(imagePath), path: 'avatars/$uid', bucket: 'profile_images');
      }
      await _sb.from('users').update({'photo_url': imageUrl}).eq('uid', uid);
      await AuthService.instance.loadProfile();
    } catch (e) {
      print('SupabaseService.updateProfileImage: $e');
      rethrow;
    }
  }

  Future<void> updateUserFcmToken(String uid, String? token) async {
    try {
      await _sb.from('users').update({
        'fcm_token': token,
        'last_token_update': DateTime.now().toIso8601String(),
      }).eq('uid', uid);
    } catch (e) {
      print('SupabaseService.updateUserFcmToken: $e');
    }
  }

  Future<void> saveProfileInfo({
    required String name, required String username, required String bio,
    required String location, String? profileImageUrl,
    DateTime? dateOfBirth, // Shabdika 3.0 — collected at sign-up
  }) async {
    final uid = currentUid;
    final email = _sb.auth.currentUser?.email?.toLowerCase();
    if (uid == null) throw Exception('No user UID found');

    // If this email was pre-registered as a staff admin, promote them on the
    // spot — admin role + verified badge — so the badge appears immediately on
    // their first profile view without a separate flow.
    final isPreApprovedAdmin = email != null && await _maybeAutoVerifyAdmin(email);

    final profileData = <String, dynamic>{
      'display_name': name,
      'username': username,
      'bio': bio,
      'location': location,
      'onboarding_complete': true,
      if (profileImageUrl != null) 'photo_url': profileImageUrl,
      // Shabdika 3.0 — date of birth drives the automatic birthday
      // celebration (privacy-safe: the app never exposes the raw date).
      if (dateOfBirth != null)
        'date_of_birth':
            dateOfBirth.toUtc().toIso8601String().substring(0, 10),
      if (isPreApprovedAdmin) 'role': 'admin',
      if (isPreApprovedAdmin) 'is_verified': true,
      // Task 64 — brand the staff member's profile: the Shabdika logo badge
      // renders from users.badges, so a pre-approved admin must carry it from
      // their very first onboarding save (this is what regressed before).
      if (isPreApprovedAdmin) 'badges': ['admin'],
    };

    if (email != null) {
      // Check if a row with this email already exists (migrated Firebase user)
      final existing = await _sb.from('users').select('uid, onboarding_complete').eq('email', email).limit(1);
      if (existing.isNotEmpty) {
        final wasOnboarded = existing.first['onboarding_complete'] == true;
        // UPDATE existing row by email — preserves original UID and all FK references
        await _sb.from('users').update(profileData).eq('email', email);
        await AuthService.instance.loadProfile();
        // Send welcome email if this is the first time they complete onboarding.
        if (!wasOnboarded) {
          unawaited(EmailService.instance.sendWelcomeEmail(email, name));
        }
        return;
      }
    }

    // Brand-new user — insert
    await _sb.from('users').upsert({
      ...profileData,
      'uid': uid,
      if (email != null) 'email': email,
    }, onConflict: 'uid');
    await AuthService.instance.loadProfile();
    // Fire-and-forget welcome email — don't block the onboarding flow.
    if (email != null) {
      unawaited(EmailService.instance.sendWelcomeEmail(email, name));
    }
  }

  Future<bool> isUsernameAvailable(String username) async {
    final res = await _sb.from('users').select('username').eq('username', '@$username').maybeSingle();
    return res == null;
  }

  /// Resolves a username typed with or without '@' (any case) to a user uid.
  ///
  /// The users table contains legacy rows in mixed formats — some with the '@'
  /// prefix ('@rajaji'), some without ('bilas2'), some with spaces ('Writer Ch
  /// Bilal') and mixed casing. A bare `eq('username', '@<typed>')` therefore
  /// failed for most of them, which is why tapping a tag showed "User not
  /// found". Resolution order:
  ///   1. exact match with '@'          → '@rajaji'
  ///   2. exact match without '@'       → 'rajaji'
  ///   3. case-insensitive with/without '@' (ilike)
  ///   4. prefix fallback (covers usernames that contain spaces — a tag typed
  ///      as '@Tabrez' still opens 'Tabrez Ahmad tabrez'); the alphabetically
  ///      first match wins, keeping the result deterministic.
  Future<String?> getUidByUsername(String username) async {
    var raw = username.trim();
    if (raw.startsWith('@')) raw = raw.substring(1);
    raw = raw.trim();
    if (raw.isEmpty) return null;

    // '%' and '_' are wildcards inside ilike patterns — escape them.
    String escapeLike(String s) =>
        s.replaceAll('\\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

    // 1) Exact matches (with and without the '@' prefix).
    for (final candidate in <String>['@$raw', raw]) {
      try {
        final data = await _sb.from('users').select('uid').eq('username', candidate).maybeSingle();
        if (data != null) return data['uid'] as String?;
      } catch (_) {}
    }

    // 2) Case-insensitive exact matches (with and without the '@' prefix).
    for (final candidate in <String>['@$raw', raw]) {
      try {
        final data = await _sb
            .from('users')
            .select('uid')
            .ilike('username', escapeLike(candidate))
            .maybeSingle();
        if (data != null) return data['uid'] as String?;
      } catch (_) {}
    }

    // 3) Prefix fallback — legacy usernames may contain spaces, so a short
    //    tag ('@Tabrez') must still resolve to 'Tabrez Ahmad tabrez'.
    for (final candidate in <String>['@$raw', raw]) {
      try {
        final data = await _sb
            .from('users')
            .select('uid')
            .ilike('username', '${escapeLike(candidate)}%')
            .order('username')
            .limit(1)
            .maybeSingle();
        if (data != null) return data['uid'] as String?;
      } catch (_) {}
    }

    return null;
  }

  Future<void> syncUserCounts(String uid) async {
    try {
      // Authoritative recount via the sync_user_counts RPC (SECURITY DEFINER).
      // ONE round trip: the function counts published non-repost posts exactly
      // (no PostgREST 1000-row response cap — heavy writers like Rida were
      // stuck at "1,000 posts" with client-side row counting) and writes
      // users.public_posts_count + users.posts_count itself. The DB-side
      // users_guard_post_counts trigger additionally re-corrects any capped
      // counter writes still coming from old app builds.
      final res = await _sb.rpc('sync_user_counts', params: {'p_uid': uid});
      int publicCount = 0;
      int totalCount = 0;
      if (res is List && res.isNotEmpty) {
        final row = res.first as Map<dynamic, dynamic>;
        publicCount = (row['public_posts'] as num?)?.toInt() ?? 0;
        totalCount = (row['total_posts'] as num?)?.toInt() ?? 0;
      }

      // Update cache and notify UI listeners instantly
      final userKey = 'user|$uid';
      final cachedUser = _cache[userKey];
      if (cachedUser is UserModel) {
        final updated = cachedUser.copyWith(
            publicPostsCount: publicCount, postsCount: totalCount);
        _cache[userKey] = updated;
        _notifyPollStreams(userKey, updated);
      } else {
        _cache.remove(userKey);
      }
    } catch (_) {}
  }

  Future<void> reactivateAccount() async {
    final uid = currentUid;
    if (uid == null) return;
    // Defensive: refuse self-reactivation if admin has blocked this account.
    final row = await _sb.from('users').select('is_blocked').eq('uid', uid).maybeSingle();
    if (row != null && row['is_blocked'] == true) {
      throw Exception('Account is suspended by an administrator and cannot be reactivated.');
    }
    await _sb.from('users').update({'status': 'active'}).eq('uid', uid);
  }

  Future<void> deactivateAccount() async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('users').update({'status': 'suspended'}).eq('uid', uid);
    await AuthService.instance.signOut();
  }

  Future<void> deleteAccount(String password) async {
    final uid = currentUid;
    if (uid == null) return;
    await AuthService.instance.verifyPassword(password);
    await _sb.from('users').delete().eq('uid', uid);
    await AuthService.instance.signOut();
  }

  Future<void> updateCategories(List<String> categories) async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('users').update({'categories': categories}).eq('uid', uid);
  }

  Future<void> completeOnboarding() async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('users').update({'onboarding_complete': true}).eq('uid', uid);
  }

  Future<bool> isOnboardingComplete() async {
    final uid = currentUid;
    if (uid == null) return false;
    final res = await _sb.from('users').select('onboarding_complete').eq('uid', uid).maybeSingle();
    return res?['onboarding_complete'] ?? false;
  }

  Future<List<Map<String, dynamic>>> getSuggestedWriters() async {
    final uid = currentUid;
    final allBlocked = {..._myBlockedUids, ..._blockedByUids};
    try {
      List<dynamic> data;
      if (uid != null) {
        data = await _sb.from('users').select().neq('uid', uid)
            .order('followers_count', ascending: false).limit(20);
      } else {
        data = await _sb.from('users').select()
            .order('followers_count', ascending: false).limit(20);
      }
      final writers = data.map((e) => e as Map<String, dynamic>).toList();
      if (allBlocked.isEmpty) return writers.take(10).toList();
      return writers
          .where((w) => !allBlocked.contains(w['uid']?.toString()))
          .take(10)
          .toList();
    } catch (e) {
      print('SupabaseService.getSuggestedWriters: $e');
      return [];
    }
  }

  Stream<List<CommentModel>> getCommentsStream(String postId) {
    return _pollStream<List<CommentModel>>(
      cacheKey: commentsCacheKey(postId),
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('comments').select()
            .eq('post_id', postId)
            .order('created_at', ascending: true);
        return data.map((m) => CommentModel.fromSupabase(m)).toList();
      },
    );
  }

  /// IDs of the current user's liked comments for ONE post — fetched as a
  /// single batch (2 light queries per 30 s per open sheet) instead of the
  /// old per-comment poll stream (N queries per 30 s — N = comment count).
  ///
  /// The result is MERGED with pending optimistic flags (clike|… keys):
  /// a poll that started BEFORE a like-tap can otherwise resolve with stale
  /// data and visibly flip the heart back off (the "like kabhi kabhi lagta
  /// hai" bug). Optimistic truth always wins over an in-flight fetch.
  Stream<List<String>> getLikedCommentIdsStream(String postId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(const <String>[]);
    return _pollStream<List<String>>(
      cacheKey: 'clikes|$uid|$postId',
      defaultValue: const <String>[],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final ids = await _sb.from('comments').select('id').eq('post_id', postId);
        final idList = ids.map((e) => e['id'].toString()).toList();
        if (idList.isEmpty) return const <String>[];
        final data = await _sb.from('comment_likes')
            .select('comment_id')
            .eq('user_id', uid)
            .inFilter('comment_id', idList);
        final liked = data.map((e) => e['comment_id'].toString()).toSet();
        // Merge optimistic per-comment flags over the DB truth.
        liked.retainWhere((id) => _cache['clike|$uid|$id'] != false);
        for (final id in idList) {
          if (_cache['clike|$uid|$id'] == true) liked.add(id);
        }
        return liked.toList()..sort();
      },
    );
  }

  /// Cached liked-comment IDs (sync) — used as StreamBuilder initialData so
  /// hearts render in their true state on the first frame.
  List<String> getCachedLikedCommentIds(String postId) {
    final uid = currentUid;
    if (uid == null) return const <String>[];
    final cached = _cache['clikes|$uid|$postId'];
    if (cached is List<String>) return cached;
    return const <String>[];
  }

  /// Instantly adjusts a comment's likesCount in the cached comments list.
  void _adjustCommentLikesInCache(String postId, String commentId, int delta) {
    final key = commentsCacheKey(postId);
    final val = _cache[key];
    if (val is List<CommentModel>) {
      final updated = val
          .map((c) => c.id == commentId
              ? c.copyWith(likesCount: (c.likesCount + delta).clamp(0, 9999999))
              : c)
          .toList();
      _cache[key] = updated;
      _notifyPollStreams(key, updated);
    }
  }

  /// Adds a comment with optimistic UI (temp row goes into the cache and
  /// appears instantly). Returns false when the insert failed so callers can
  /// surface a toast / restore the typed text.
  Future<bool> addComment(String postId, CommentModel comment) async {
    final uid = currentUid;
    if (uid == null) return false;
    
    final cacheKey = commentsCacheKey(postId);
    final cached = _cache[cacheKey] as List<CommentModel>? ?? [];
    
    // Create a temporary ID for the 'posting' comment
    final tempId = 'temp_${DateTime.now().millisecondsSinceEpoch}';
    final tempComment = comment.copyWith(
      id: tempId,
      status: 'posting', // Assuming CommentModel has a status field or similar
    );

    // Optimistic UI: Add the 'posting' comment immediately
    final updated = [tempComment, ...cached];
    _cache[cacheKey] = updated;
    _notifyPollStreams(cacheKey, updated);
    
    _adjustPostStatInCache(postId, 'commentsCount', 1);

    try {
      // Use live profile at insert time — never trust cached UI data for the author fields.
      final profile = AuthService.instance.currentProfile;
      final result = await _sb.from('comments').insert({
        'post_id': postId, 'author_uid': uid,
        'author_name': profile?.name ?? comment.authorName,
        'author_image': profile?.profileImageUrl ?? comment.authorImage,
        'content': comment.content, 'parent_id': comment.parentId,
      }).select().single();
      
      final realComment = CommentModel.fromSupabase(result);
      
      // Replace the 'posting' comment with the real one smoothly
      final latestCached = _cache[cacheKey] as List<CommentModel>? ?? [];
      final finalCmtList = latestCached.map((c) => (c.id == tempId) ? realComment : c).toList();
      _cache[cacheKey] = finalCmtList;
      _notifyPollStreams(cacheKey, finalCmtList);
      
      await _sb.rpc('increment_comments', params: {'post_id': postId});
      unawaited(_upsertWeeklyStats(uid, 'comments_count'));
      _updatePostCommentCount(postId, 1);
      
      // Fire-and-forget: the author notification (+ its getPost round-trip)
      // must never delay the sender's optimistic loop completing.
      unawaited(() async {
        try {
          final post = await getPost(postId);
          if (post != null && post.authorUid != uid) {
            await triggerNotification(
              recipientUid: post.authorUid,
              type: comment.parentId != null ? 'reply' : 'comment',
              targetId: postId,
              content: comment.content,
            );
          }
        } catch (_) {}
      }());
      return true;
    } catch (e) {
      // Revert optimistic add
      final latestCached = _cache[cacheKey] as List<CommentModel>? ?? [];
      final reverted = latestCached.where((c) => c.id != tempId).toList();
      _cache[cacheKey] = reverted;
      _notifyPollStreams(cacheKey, reverted);
      _adjustPostStatInCache(postId, 'commentsCount', -1);
      print('SupabaseService.addComment: $e');
      return false;
    }
  }

  Future<void> updateComment(String postId, String commentId, String text) async {
    try {
      await _sb.from('comments').update({'content': text}).eq('id', commentId);
    } catch (e) {
      print('SupabaseService.updateComment: $e');
      rethrow;
    }
  }

  Future<void> deleteComment(String postId, String commentId) async {
    try {
      await _sb.from('comments').delete().eq('id', commentId);
      await _sb.rpc('decrement_comments', params: {'post_id': postId});
      _updatePostCommentCount(postId, -1);
    } catch (e) {
      print('SupabaseService.deleteComment: $e');
      rethrow;
    }
  }

  /// Like/unlike a comment with INSTANT UI feedback (same optimistic pattern
  /// as [toggleLike] for posts): the heart flips and the count adjusts in the
  /// cache before the network call, then reverts on failure.
  ///
  /// [currentlyLiked] — the UI's known state for this comment. Passing it
  /// avoids a DB round-trip to discover the old state (the old implementation
  /// did select-then-write, so the highlight lagged by a full poll cycle).
  Future<void> toggleCommentLike(String postId, String commentId, {bool? currentlyLiked}) async {
    final uid = currentUid;
    if (uid == null) return;

    final likedKey = 'clike|$uid|$commentId';
    final setKey = 'clikes|$uid|$postId';

    final wasLiked = currentlyLiked ?? (_cache[likedKey] as bool? ?? false);
    final newLiked = !wasLiked;
    final prevSet = (_cache[setKey] as List<String>? ?? const <String>[]).toList();

    // ── Optimistic patch: single-comment flag ──
    _cache[likedKey] = newLiked;
    _notifyPollStreams(likedKey, newLiked);

    // ── Optimistic patch: batch liked-set for this post ──
    final nextSet = [...prevSet];
    if (newLiked) {
      if (!nextSet.contains(commentId)) nextSet.add(commentId);
    } else {
      nextSet.remove(commentId);
    }
    nextSet.sort();
    _cache[setKey] = nextSet;
    _notifyPollStreams(setKey, nextSet);

    // ── Optimistic patch: likes count on the comment itself ──
    _adjustCommentLikesInCache(postId, commentId, newLiked ? 1 : -1);

    try {
      if (wasLiked) {
        await _sb.from('comment_likes').delete()
            .eq('user_id', uid).eq('comment_id', commentId);
        await _sb.rpc('decrement_comment_likes', params: {'comment_id_param': commentId});
      } else {
        try {
          await _sb.from('comment_likes').insert({'user_id': uid, 'comment_id': commentId});
        } on PostgrestException catch (e) {
          // 23505 = already liked (double-tap / lost optimistic state). The
          // like EXISTS — keep the heart ON, only drop the duplicate count
          // bump; never punish the user with a visible revert.
          if (e.code != '23505') rethrow;
          final setNow = List<String>.from(
              _cache[setKey] as List<String>? ?? const <String>[])
            ..remove(commentId);
          _adjustCommentLikesInCache(postId, commentId, -1);
          _cache[setKey] = [...setNow, commentId]..sort();
          _notifyPollStreams(setKey, _cache[setKey]);
          return;
        }
        await _sb.rpc('increment_comment_likes', params: {'comment_id_param': commentId});
      }
    } catch (e) {
      // Revert all three patches on failure
      _cache[likedKey] = wasLiked;
      _notifyPollStreams(likedKey, wasLiked);
      _cache[setKey] = prevSet;
      _notifyPollStreams(setKey, prevSet);
      _adjustCommentLikesInCache(postId, commentId, newLiked ? -1 : 1);
      print('SupabaseService.toggleCommentLike: $e');
    }
  }

  Future<void> followUser(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    // Optimistic cache update so the next stream poll returns the new state.
    _cache['flwing|$uid|$targetUid'] = true;
    _notifyPollStreams('flwing|$uid|$targetUid', true);
    // ALSO update the 'flwstatus|' key — getFollowStatusStream (used by the
    // Follow AND Message buttons) polls THAT key. Without this the Message
    // button only appeared after the next 20s poll cycle.
    _cache['flwstatus|$uid|$targetUid'] = 'following';
    _notifyPollStreams('flwstatus|$uid|$targetUid', 'following');
    
    // Update counts optimistically for both users
    _adjustUserStatInCache(uid, 'followingCount', 1);
    _adjustUserStatInCache(targetUid, 'followersCount', 1);

    // Patch the followers list of the target user if it's currently cached
    final followersKey = 'flwers|$targetUid';
    final cachedFollowers = _cache[followersKey];
    final myProfile = AuthService.instance.currentProfile;
    if (cachedFollowers is List<UserModel> && myProfile != null) {
      if (!cachedFollowers.any((u) => u.uid == uid)) {
        final updated = [myProfile, ...cachedFollowers];
        _cache[followersKey] = updated;
        _notifyPollStreams(followersKey, updated);
      }
    }

    try {
      await _sb.from('follows').insert({'follower_uid': uid, 'following_uid': targetUid});
      await _sb.rpc('increment_following', params: {'user_uid': uid});
      await _sb.rpc('increment_followers', params: {'user_uid': targetUid});
      await triggerNotification(recipientUid: targetUid, type: 'follow', targetId: uid);
    } catch (e) {
      _cache['flwing|$uid|$targetUid'] = false; // revert on error
      _notifyPollStreams('flwing|$uid|$targetUid', false);
      _cache['flwstatus|$uid|$targetUid'] = 'none'; // revert on error
      _notifyPollStreams('flwstatus|$uid|$targetUid', 'none');
      _adjustUserStatInCache(uid, 'followingCount', -1);
      _adjustUserStatInCache(targetUid, 'followersCount', -1);
      print('SupabaseService.followUser: $e');
    }
  }

  Future<void> unfollowUser(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    // Optimistic cache update so the next stream poll returns the new state.
    _cache['flwing|$uid|$targetUid'] = false;
    _notifyPollStreams('flwing|$uid|$targetUid', false);
    // Keep the flwstatus key (Follow/Message button stream) in sync too.
    _cache['flwstatus|$uid|$targetUid'] = 'none';
    _notifyPollStreams('flwstatus|$uid|$targetUid', 'none');

    // Update counts optimistically for both users
    _adjustUserStatInCache(uid, 'followingCount', -1);
    _adjustUserStatInCache(targetUid, 'followersCount', -1);

    // Patch the followers list of the target user if it's currently cached
    final followersKey = 'flwers|$targetUid';
    final cachedFollowers = _cache[followersKey];
    if (cachedFollowers is List<UserModel>) {
      final updated = cachedFollowers.where((u) => u.uid != uid).toList();
      _cache[followersKey] = updated;
      _notifyPollStreams(followersKey, updated);
    }

    try {
      await _sb.from('follows').delete().match({'follower_uid': uid, 'following_uid': targetUid});
      await _sb.rpc('decrement_following', params: {'user_uid': uid});
      await _sb.rpc('decrement_followers', params: {'user_uid': targetUid});
    } catch (e) {
      _cache['flwing|$uid|$targetUid'] = true; // revert on error
      _notifyPollStreams('flwing|$uid|$targetUid', true);
      _cache['flwstatus|$uid|$targetUid'] = 'following'; // revert on error
      _notifyPollStreams('flwstatus|$uid|$targetUid', 'following');
      _adjustUserStatInCache(uid, 'followingCount', 1);
      _adjustUserStatInCache(targetUid, 'followersCount', 1);
      print('SupabaseService.unfollowUser: $e');
    }
  }

  /// Returns the cached follow state without triggering a network call.
  /// Used as [StreamBuilder.initialData] so buttons show the right label instantly.
  bool? getCachedFollowState(String targetUid) {
    final uid = currentUid;
    if (uid == null) return null;
    return _cache['flwing|$uid|$targetUid'] as bool?;
  }

  // ── Follow request system ─────────────────────────────────────────────────

  /// Returns 'following' | 'requested' | 'none' for the current user → [targetUid].
  Stream<String> getFollowStatusStream(String targetUid) {
    final uid = currentUid;
    if (uid == null) return Stream.value('none');
    return _pollStream<String>(
      cacheKey: 'flwstatus|$uid|$targetUid',
      defaultValue: 'none',
      // Task 56 (Disk IO rescue): follow state changes rarely and the UI
      // patches it optimistically on tap — 60 s is plenty (was 20 s).
      interval: const Duration(seconds: 60),
      fetch: () async {
        final followRow = await _sb.from('follows').select()
            .eq('follower_uid', uid).eq('following_uid', targetUid).maybeSingle();
        if (followRow != null) return 'following';
        final reqRow = await _sb.from('follow_requests').select()
            .eq('requester_uid', uid).eq('target_uid', targetUid).maybeSingle();
        return reqRow != null ? 'requested' : 'none';
      },
    );
  }

  String? getCachedFollowStatus(String targetUid) {
    final uid = currentUid;
    if (uid == null) return null;
    return _cache['flwstatus|$uid|$targetUid'] as String?;
  }

  Future<void> sendFollowRequest(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    _cache['flwstatus|$uid|$targetUid'] = 'requested';
    _notifyPollStreams('flwstatus|$uid|$targetUid', 'requested');
    try {
      await _sb.from('follow_requests').insert({'requester_uid': uid, 'target_uid': targetUid});
      await triggerNotification(recipientUid: targetUid, type: 'follow_request', targetId: uid);
    } catch (e) {
      _cache['flwstatus|$uid|$targetUid'] = 'none';
      _notifyPollStreams('flwstatus|$uid|$targetUid', 'none');
      print('SupabaseService.sendFollowRequest: $e');
    }
  }

  Future<void> cancelFollowRequest(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    _cache['flwstatus|$uid|$targetUid'] = 'none';
    _notifyPollStreams('flwstatus|$uid|$targetUid', 'none');
    try {
      await _sb.from('follow_requests').delete()
          .eq('requester_uid', uid).eq('target_uid', targetUid);
    } catch (e) {
      _cache['flwstatus|$uid|$targetUid'] = 'requested';
      _notifyPollStreams('flwstatus|$uid|$targetUid', 'requested');
      print('SupabaseService.cancelFollowRequest: $e');
    }
  }

  /// Accept [requesterUid]'s follow request — moves them into followers.
  Future<void> acceptFollowRequest(String requesterUid) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('follows').insert({'follower_uid': requesterUid, 'following_uid': uid});
      await _sb.from('follow_requests').delete()
          .eq('requester_uid', requesterUid).eq('target_uid', uid);
      await _sb.rpc('increment_following', params: {'user_uid': requesterUid});
      await _sb.rpc('increment_followers', params: {'user_uid': uid});
      // Update the requester's status cache so their button updates.
      _cache['flwstatus|$requesterUid|$uid'] = 'following';
      _notifyPollStreams('flwstatus|$requesterUid|$uid', 'following');
      _adjustUserStatInCache(uid, 'followersCount', 1);
      _adjustUserStatInCache(requesterUid, 'followingCount', 1);
      // Notify the requester that their request was accepted.
      await triggerNotification(recipientUid: requesterUid, type: 'follow_accepted', targetId: uid);
    } catch (e) {
      print('SupabaseService.acceptFollowRequest: $e');
    }
  }

  Future<void> declineFollowRequest(String requesterUid) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('follow_requests').delete()
          .eq('requester_uid', requesterUid).eq('target_uid', uid);
    } catch (e) {
      print('SupabaseService.declineFollowRequest: $e');
    }
  }

  /// Stream of pending follow requests addressed to the current user.
  Stream<List<Map<String, dynamic>>> getPendingFollowRequestsStream() {
    final uid = currentUid;
    if (uid == null) return Stream.value([]);
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'flwreqs|$uid',
      defaultValue: [],
      // Task 56 (Disk IO rescue): follow requests trickle in — 60 s polling
      // is plenty (was 20 s, i.e. 3 queries/min per open profile screen).
      interval: const Duration(seconds: 60),
      fetch: () async {
        final rows = await _sb.from('follow_requests').select()
            .eq('target_uid', uid)
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(rows);
      },
    );
  }

  /// Removes [followerUid] from the current user's followers list.
  /// Patches the followers cache immediately for instant UI removal.
  Future<void> removeFollower(String followerUid) async {
    final uid = currentUid;
    if (uid == null) return;
    // Optimistic: remove from local followers cache so the list updates instantly.
    final followersKey = 'flwers|$uid';
    final cached = _cache[followersKey];
    if (cached is List<UserModel>) {
      final updated = cached.where((u) => u.uid != followerUid).toList();
      _cache[followersKey] = updated;
      _notifyPollStreams(followersKey, updated);
    }
    
    // Update counts optimistically for both users
    _adjustUserStatInCache(uid, 'followersCount', -1);
    _adjustUserStatInCache(followerUid, 'followingCount', -1);
    
    // Also update follow state for the current user viewing that person
    _cache['flwing|$followerUid|$uid'] = false;
    _notifyPollStreams('flwing|$followerUid|$uid', false);

    try {
      await _sb.from('follows').delete().match({'follower_uid': followerUid, 'following_uid': uid});
      await _sb.rpc('decrement_following', params: {'user_uid': followerUid});
      await _sb.rpc('decrement_followers', params: {'user_uid': uid});
    } catch (e) {
      print('SupabaseService.removeFollower: $e');
      // Revert if possible (simple reload is safer for complex state)
      _cache.remove(followersKey);
    }
  }

  Stream<bool> isFollowingStream(String targetUid) {
    final uid = currentUid;
    if (uid == null) return Stream.value(false);
    return _pollStream<bool>(
      cacheKey: 'flwing|$uid|$targetUid',
      defaultValue: false,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('follows').select()
            .eq('follower_uid', uid)
            .eq('following_uid', targetUid)
            .maybeSingle();
        return data != null;
      },
    );
  }

  Stream<List<UserModel>> getFollowersStream(String uid) {
    return _pollStream<List<UserModel>>(
      cacheKey: 'flwers|$uid',
      defaultValue: [],
      fetch: () async {
        final maps = await _sb.from('follows').select().eq('following_uid', uid);
        final uids = maps.map((m) => m['follower_uid'] as String).toList();
        if (uids.isEmpty) return [];
        final data = await _sb.from('users').select().inFilter('uid', uids);
        return data.map((m) => UserModel.fromSupabase(m))
            .where((u) => !isEitherBlocked(u.uid))
            .toList();
      },
    );
  }

  Stream<List<UserModel>> getFollowingStream(String uid) {
    return _pollStream<List<UserModel>>(
      cacheKey: 'flwing_list|$uid',
      defaultValue: [],
      fetch: () async {
        final maps = await _sb.from('follows').select().eq('follower_uid', uid);
        final uids = maps.map((m) => m['following_uid'] as String).toList();
        if (uids.isEmpty) return [];
        final data = await _sb.from('users').select().inFilter('uid', uids);
        return data.map((m) => UserModel.fromSupabase(m))
            .where((u) => !isEitherBlocked(u.uid))
            .toList();
      },
    );
  }

  /// Toggles a like on [postId] (or the original behind a repost). Returns
  /// true when the server state now matches the optimistic patch — callers
  /// revert their local UI when it returns false.
  Future<bool> toggleLike(String postId, {String? originalPostId}) async {
    final uid = currentUid;
    if (uid == null) return false;
    final targetId = originalPostId ?? postId;

    // Task 46 — one in-flight toggle per target: rapid double-taps used to
    // race (both saw "not liked", both inserted, the second hit 23505 and the
    // revert corrupted the optimistic count).
    final lockKey = 'like|$targetId';
    if (_pendingSocialToggles.contains(lockKey)) return false;
    _pendingSocialToggles.add(lockKey);

    // Optimistic social state patch
    final likeKey = 'liked|$uid|$targetId';
    final wasLiked = _cache[likeKey] as bool? ?? false;
    _cache[likeKey] = !wasLiked;
    _notifyPollStreams(likeKey, !wasLiked);
    _adjustPostStatInCache(targetId, 'likesCount', wasLiked ? -1 : 1);

    bool ok = false;
    try {
      final existing = await _sb.from('engagements').select()
          .eq('user_uid', uid).eq('target_id', targetId).eq('type', 'like').maybeSingle();
      if (existing != null) {
        await _sb.from('engagements').delete().eq('id', existing['id']);
        await _rpcRetry('decrement_likes', {'post_id': targetId});
      } else {
        await _sb.from('engagements').insert({'user_uid': uid, 'target_id': targetId, 'type': 'like'});
        await _rpcRetry('increment_likes', {'post_id': targetId});
        final post = await getPost(targetId);
        if (post != null && post.authorUid != uid) {
          await triggerNotification(recipientUid: post.authorUid, type: 'like', targetId: targetId);
        }
      }
      ok = true;
    } catch (e) {
      // Revert on error
      _cache[likeKey] = wasLiked;
      _notifyPollStreams(likeKey, wasLiked);
      _adjustPostStatInCache(targetId, 'likesCount', wasLiked ? 1 : -1);
      print('SupabaseService.toggleLike: $e');
    } finally {
      _pendingSocialToggles.remove(lockKey);
    }

    // Task 46 — self-healing counter: recount from engagements (source of
    // truth) after every confirmed toggle so a past failed increment can
    // never leave "heart filled but count not added" stuck on screen.
    if (ok) unawaited(_reconcileLikeCount(targetId));
    return ok;
  }

  /// Task 46 — recounts engagements for [targetId] and patches every cache to
  /// the exact number, then best-effort heals the denormalised column itself.
  Future<void> _reconcileLikeCount(String targetId) async {
    try {
      int trueCount = 0;
      try {
        final res = await _sb.from('engagements').select('target_id')
            .eq('target_id', targetId).eq('type', 'like').count(CountOption.exact);
        trueCount = res.count ?? 0;
      } catch (_) {
        // Fallback: pull just the ids (fine for typical like counts).
        final rows = await _sb.from('engagements').select('id')
            .eq('target_id', targetId).eq('type', 'like');
        trueCount = rows.length;
      }
      _setPostStatExactInCache(targetId, 'likesCount', trueCount);
      try {
        await _sb.from('posts').update({'likes_count': trueCount}).eq('id', targetId);
      } catch (_) {
        // RLS may forbid non-author updates — the cache patch already fixed
        // what the user sees; the one-time SQL heal fixes the column globally.
      }
    } catch (e) {
      print('SupabaseService._reconcileLikeCount: $e');
    }
  }

  /// Toggles a repost. Returns true when the server state now matches the
  /// optimistic patch — callers revert their local UI when it returns false.
  Future<bool> toggleRepost(PostModel post) async {
    final uid = currentUid;
    if (uid == null) return false;
    final targetId = post.originalPostId ?? post.id;

    // Task 46 — one in-flight toggle per target (see toggleLike).
    final lockKey = 'repost|$targetId';
    if (_pendingSocialToggles.contains(lockKey)) return false;
    _pendingSocialToggles.add(lockKey);

    // Optimistic social state patch
    final rptKey = 'rpted|$uid|$targetId';
    final wasRpted = _cache[rptKey] as bool? ?? false;
    _cache[rptKey] = !wasRpted;
    _notifyPollStreams(rptKey, !wasRpted);
    _adjustPostStatInCache(targetId, 'repostsCount', wasRpted ? -1 : 1);

    bool ok = false;
    try {
      final isReposted = await _sb.from('posts').select()
          .eq('reposted_by_uid', uid).eq('original_post_id', targetId).maybeSingle();
      if (isReposted != null) {
        await _sb.from('posts').delete().eq('id', isReposted['id']);
        await _rpcRetry('decrement_reposts', {'post_id': targetId});
      } else {
        await _sb.from('posts').insert({
          'id': const Uuid().v4(),
          'author_uid': post.authorUid, 'author_name': post.authorName,
          'author_image': post.authorImage, 'title': post.title, 'content': post.content,
          'type': post.type, 'category': post.category, 'cover_image_url': post.coverImageUrl,
          'audio_url': post.audioUrl, 'video_url': post.videoUrl,
          'video_duration_seconds': post.videoDurationSeconds,
          'original_post_id': targetId, 'reposted_by_uid': uid,
          'reposted_by_name': AuthService.instance.currentProfile?.name ?? 'Someone',
          'reposted_by_image': AuthService.instance.currentProfile?.profileImageUrl,
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'is_public': true, 'is_original': false, 'status': 'published',
          'background_color': post.backgroundColor, 'text_color': post.textColor,
        });
        await _rpcRetry('increment_reposts', {'post_id': targetId});
        unawaited(_upsertWeeklyStats(uid, 'reposts_count'));
        if (post.authorUid != uid) {
          await triggerNotification(recipientUid: post.authorUid, type: 'repost', targetId: targetId);
        }
        // Fan-out: notify reposter's followers so they discover the shared content.
        // Pass original author UID so they are excluded (they get the direct notification above).
        unawaited(_fanOutRepostToFollowers(uid, targetId, post.authorUid));
      }
      ok = true;
    } catch (e) {
      // Revert on error
      _cache[rptKey] = wasRpted;
      _notifyPollStreams(rptKey, wasRpted);
      _adjustPostStatInCache(targetId, 'repostsCount', wasRpted ? 1 : -1);
      print('SupabaseService.toggleRepost: $e');
    } finally {
      _pendingSocialToggles.remove(lockKey);
    }

    // Task 46 — self-healing repost counter (same drift guard as likes).
    if (ok) unawaited(_reconcileRepostCount(targetId));
    return ok;
  }

  /// Task 46 — recounts live repost rows for [targetId] and patches caches to
  /// the exact number, then best-effort heals the denormalised column.
  Future<void> _reconcileRepostCount(String targetId) async {
    try {
      int trueCount = 0;
      try {
        final res = await _sb.from('posts').select('id')
            .eq('original_post_id', targetId).eq('is_original', false).eq('is_deleted', false)
            .count(CountOption.exact);
        trueCount = res.count ?? 0;
      } catch (_) {
        final rows = await _sb.from('posts').select('id')
            .eq('original_post_id', targetId).eq('is_original', false).eq('is_deleted', false);
        trueCount = rows.length;
      }
      _setPostStatExactInCache(targetId, 'repostsCount', trueCount);
      try {
        await _sb.from('posts').update({'reposts_count': trueCount}).eq('id', targetId);
      } catch (_) {
        // RLS may forbid non-author updates — cache patch already fixed the UI.
      }
    } catch (e) {
      print('SupabaseService._reconcileRepostCount: $e');
    }
  }

  /// Batch-inserts a 'repost_activity' notification for the reposter's
  /// followers so they see the shared content in their feed.
  ///
  /// Privacy rule: only notify a follower if they can actually access the
  /// original post. A follower can access it when either:
  ///   (a) the original author's profile is public, OR
  ///   (b) the follower also follows the original author (mutual access).
  /// If neither holds (private author + follower doesn't follow them), the
  /// follower cannot open the post, so we skip the notification entirely.
  Future<void> _fanOutRepostToFollowers(String reposterUid, String targetId, String originalAuthorUid) async {
    try {
      // Fetch the reposter's followers (cap at 100 for cheap insert).
      final rows = await _sb
          .from('follows')
          .select('follower_uid')
          .eq('following_uid', reposterUid)
          .limit(100);
      if (rows.isEmpty) return;

      final reposterProfile = await getUserProfile(reposterUid);
      final reposterName = reposterProfile?.name ?? 'Someone';
      final reposterImage = reposterProfile?.profileImageUrl;
      final now = DateTime.now().toUtc().toIso8601String();

      // Check whether the original author is private.
      final authorProfile = await getUserProfile(originalAuthorUid);
      final authorIsPrivate = authorProfile?.isPrivate ?? false;

      // If the original author is private, fetch their followers so we know
      // which of the reposter's followers are allowed to see the post.
      Set<String>? authorFollowerSet;
      if (authorIsPrivate) {
        final authorFollowerRows = await _sb
            .from('follows')
            .select('follower_uid')
            .eq('following_uid', originalAuthorUid);
        authorFollowerSet = authorFollowerRows
            .map((r) => r['follower_uid'] as String?)
            .whereType<String>()
            .toSet();
      }

      final notifications = rows
          .map((r) => r['follower_uid'] as String?)
          .whereType<String>()
          // Exclude the reposter themselves AND the original author
          // (original author already receives a direct 'repost' notification).
          .where((followerUid) =>
              followerUid != reposterUid && followerUid != originalAuthorUid)
          // Privacy gate: skip followers who cannot access a private author's posts.
          .where((followerUid) =>
              !authorIsPrivate || (authorFollowerSet?.contains(followerUid) ?? false))
          .map((followerUid) => {
                'recipient_uid': followerUid,
                'sender_uid': reposterUid,
                'sender_name': reposterName,
                'sender_image': reposterImage,
                'type': 'repost_activity',
                'target_id': targetId,
                'created_at': now,
              })
          .toList();

      if (notifications.isEmpty) return;
      await _sb.from('notifications').insert(notifications);

      // Push to each follower's device so they get a system notification
      // even when the app is backgrounded or killed.
      for (final n in notifications) {
        _dispatchPushNotification(
          recipientUid: n['recipient_uid'] as String,
          senderName: reposterName,
          type: 'repost_activity',
          targetId: targetId,
          senderUid: reposterUid,
        );
      }
    } catch (e) {
      print('SupabaseService._fanOutRepostToFollowers: $e');
    }
  }

  /// Notifies up to 200 followers when a new post is published.
  /// Capped at 200 to keep the insert cheap; large accounts are sampled.
  /// [postType] — 'reel' | 'photo' | text/shayari (drives the "posted a new
  /// reel" wording, Task 64).
  Future<void> _fanOutNewPostToFollowers(String authorUid, String postId, String postTitle, {String postType = 'post'}) async {
    try {
      final rows = await _sb
          .from('follows')
          .select('follower_uid')
          .eq('following_uid', authorUid)
          .limit(200);
      if (rows.isEmpty) return;

      final authorProfile = await getUserProfile(authorUid);
      final authorName = authorProfile?.name ?? 'Someone';
      final authorImage = authorProfile?.profileImageUrl;
      final now = DateTime.now().toUtc().toIso8601String();

      // Task 64 — a reel is NOT "a post": followers get an accurate
      // "posted a new reel" / "posted a new photo" / "posted something new".
      final notifType = switch (postType) {
        'reel' => 'new_reel',
        'photo' => 'new_photo',
        _ => 'new_post',
      };

      final notifications = rows
          .map((r) => r['follower_uid'] as String?)
          .whereType<String>()
          .where((uid) => uid != authorUid)
          .map((uid) => {
                'recipient_uid': uid,
                'sender_uid': authorUid,
                'sender_name': authorName,
                'sender_image': authorImage,
                'type': notifType,
                'target_id': postId,
                'content': postTitle,
                'created_at': now,
              })
          .toList();

      if (notifications.isEmpty) return;
      await _sb.from('notifications').insert(notifications);

      for (final n in notifications) {
        _dispatchPushNotification(
          recipientUid: n['recipient_uid'] as String,
          senderName: authorName,
          type: notifType,
          targetId: postId,
          content: postTitle,
          senderUid: authorUid,
        );
      }
    } catch (e) {
      print('SupabaseService._fanOutNewPostToFollowers: $e');
    }
  }

  Future<void> toggleSavePost(String postId) async {
    final uid = currentUid;
    if (uid == null) return;
    // Optimistic social state patch
    final saveKey = 'saved_s|$uid|$postId';
    final wasSaved = _cache[saveKey] as bool? ?? false;
    _cache[saveKey] = !wasSaved;
    _notifyPollStreams(saveKey, !wasSaved);

    try {
      final existing = await _sb.from('engagements').select()
          .eq('user_uid', uid).eq('target_id', postId).eq('type', 'save').maybeSingle();
      if (existing != null) {
        await _sb.from('engagements').delete().eq('id', existing['id']);
      } else {
        await _sb.from('engagements').insert({'user_uid': uid, 'target_id': postId, 'type': 'save'});
      }
    } catch (e) {
      _cache[saveKey] = wasSaved;
      _notifyPollStreams(saveKey, wasSaved);
      print('SupabaseService.toggleSavePost: $e');
    }
  }

  Stream<bool> isPostLikedStream(String targetId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(false);
    return _pollStream<bool>(
      cacheKey: 'liked|$uid|$targetId',
      defaultValue: false,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('engagements').select()
            .eq('user_uid', uid)
            .eq('target_id', targetId)
            .eq('type', 'like')
            .maybeSingle();
        return data != null;
      },
    );
  }

  Stream<bool> isPostRepostedStream(String targetId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(false);
    return _pollStream<bool>(
      cacheKey: 'rpted|$uid|$targetId',
      defaultValue: false,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('posts').select()
            .eq('reposted_by_uid', uid)
            .eq('original_post_id', targetId)
            .maybeSingle();
        return data != null;
      },
    );
  }

  /// Batch-loads liked / saved / reposted state for a list of post IDs in
  /// three parallel queries instead of 3×N per-post stream subscriptions.
  /// Returns maps of postId → true for each state.
  Future<Map<String, Map<String, bool>>> getBatchSocialState(List<String> postIds) async {
    final uid = currentUid;
    if (uid == null || postIds.isEmpty) return {'liked': {}, 'saved': {}, 'reposted': {}};
    try {
      final results = await Future.wait([
        _sb.from('engagements').select('target_id')
            .eq('user_uid', uid).eq('type', 'like').inFilter('target_id', postIds),
        _sb.from('engagements').select('target_id')
            .eq('user_uid', uid).eq('type', 'save').inFilter('target_id', postIds),
        _sb.from('posts').select('original_post_id')
            .eq('reposted_by_uid', uid).inFilter('original_post_id', postIds),
      ]);
      return {
        'liked':    {for (final r in results[0]) r['target_id']      as String: true},
        'saved':    {for (final r in results[1]) r['target_id']      as String: true},
        'reposted': {for (final r in results[2]) (r['original_post_id'] ?? '') as String: true},
      };
    } catch (e) {
      debugPrint('getBatchSocialState: $e');
      return {'liked': {}, 'saved': {}, 'reposted': {}};
    }
  }

  Stream<bool> isPostSavedStream(String targetId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(false);
    return _pollStream<bool>(
      cacheKey: 'saved_s|$uid|$targetId',
      defaultValue: false,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('engagements').select()
            .eq('user_uid', uid)
            .eq('target_id', targetId)
            .eq('type', 'save')
            .maybeSingle();
        return data != null;
      },
    );
  }

  Stream<List<UserModel>> getPostLikesStream(String postId) {
    return _pollStream<List<UserModel>>(
      cacheKey: 'plikes|$postId',
      defaultValue: [],
      fetch: () async {
        final maps = await _sb.from('engagements').select()
            .eq('target_id', postId)
            .eq('type', 'like');
        final uids = maps.map((m) => m['user_uid'] as String).toList();
        if (uids.isEmpty) return [];
        final usersData = await _sb.from('users').select().inFilter('uid', uids);
        return usersData.map((u) => UserModel.fromSupabase(u)).toList();
      },
    );
  }

  Stream<int> getUnreadNotificationCount() {
    final uid = currentUid;
    if (uid == null) return Stream.value(0);
    return _pollStream<int>(
      cacheKey: 'ncount|$uid',
      defaultValue: 0,
      interval: const Duration(seconds: 60),
      fetch: () async {
        // Task 56 (Disk IO rescue): the badge used to SELECT every unread row
        // WITH ALL COLUMNS just to return data.length — power users have
        // thousands of unread rows (live max: 5,545), re-downloaded every
        // minute. limit(0) + count(exact) returns the count from the
        // Content-Range header and transfers ZERO rows.
        final res = await _sb.from('notifications')
            .select('id')
            .eq('recipient_uid', uid)
            .eq('is_read', false)
            .limit(0)
            .count(CountOption.exact);
        return res.count;
      },
    );
  }

  Stream<List<NotificationModel>> getNotificationsStream() {
    final uid = currentUid;
    if (uid == null) return Stream.value([]);
    return _pollStream<List<NotificationModel>>(
      cacheKey: 'notifs|$uid',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        // Task 56 (Disk IO rescue): this poll re-downloaded the user's ENTIRE
        // notification history every 60 s (live data: avg 464 / max 5,545
        // rows per user). The inbox screen renders a plain ListView nobody
        // scrolls past the first screens, so 150 newest is a transparent cap
        // that bounds the payload permanently.
        final data = await _sb.from('notifications').select()
            .eq('recipient_uid', uid)
            .order('created_at', ascending: false)
            .limit(150);
        final allBlocked = {..._myBlockedUids, ..._blockedByUids};
        return data.map((m) => NotificationModel.fromSupabase(m))
            .where((n) => allBlocked.isEmpty || !allBlocked.contains(n.senderUid))
            .toList();
      },
    );
  }

  Future<void> sendAdminNotificationToUser({
    required String recipientUid,
    required String title,
    required String body,
  }) async {
    try {
      // Use a SECURITY DEFINER RPC so the insert bypasses RLS entirely —
      // direct table inserts fail when the admin's auth.uid() doesn't satisfy
      // the existing notifications INSERT policy.
      await _sb.rpc('send_admin_notification', params: {
        'p_recipient_uid': recipientUid,
        'p_sender_uid': currentUid ?? '',
        'p_title': title,
        'p_body': body,
      });
      // Fire-and-forget FCM push via the same dispatcher every other type uses.
      _dispatchPushNotification(
        recipientUid: recipientUid,
        senderName: title,
        type: 'admin',
        targetId: '',
        content: body,
        senderUid: currentUid,
      );
    } catch (e) {
      debugPrint('SupabaseService.sendAdminNotificationToUser: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getNotificationTemplates() async {
    try {
      final res = await _sb.from('notification_templates').select().order('created_at', ascending: false);
      return List<Map<String, dynamic>>.from(res as List);
    } catch (_) {
      return [];
    }
  }

  Future<void> saveNotificationTemplate({required String name, required String title, required String body}) async {
    try {
      await _sb.from('notification_templates').insert({'name': name, 'title': title, 'body': body});
    } catch (e) {
      debugPrint('SupabaseService.saveNotificationTemplate: $e');
      rethrow;
    }
  }

  Future<void> deleteNotificationTemplate(String id) async {
    try {
      await _sb.from('notification_templates').delete().eq('id', id);
    } catch (e) {
      debugPrint('SupabaseService.deleteNotificationTemplate: $e');
      rethrow;
    }
  }

  Future<void> markNotificationAsRead(String notificationId) async {
    try {
      await _sb.from('notifications').update({'is_read': true}).eq('id', notificationId);
      // Task 64 — the home-screen bell must NEVER lag behind: push the fresh
      // unread count to every listening stream right away.
      await refreshNotificationBadge();
    } catch (e) {
      print('SupabaseService.markNotificationAsRead: $e');
    }
  }

  Future<void> markAllNotificationsRead() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('notifications').update({'is_read': true})
          .eq('recipient_uid', uid).eq('is_read', false);
      // Task 64 — reset the badge instantly (it used to keep showing the old
      // count for up to a full poll cycle after opening the inbox).
      await refreshNotificationBadge();
    } catch (e) {
      print('SupabaseService.markAllNotificationsRead: $e');
    }
  }

  /// Task 64 — selection-based inbox cleanup. Deletes exactly the chosen
  /// notification rows and refreshes the unread badge immediately.
  /// Task 66 — ALSO patches the cached inbox list + pushes it to every
  /// listening stream, so deleted items vanish INSTANTLY (previously the UI
  /// kept showing them until the next 60 s poll — it looked like delete
  /// "did nothing").
  Future<void> deleteNotifications(List<String> ids) async {
    final uid = currentUid;
    if (uid == null || ids.isEmpty) return;
    final removed = Set<String>.from(ids);
    try {
      await _sb.from('notifications').delete()
          .eq('recipient_uid', uid).inFilter('id', ids);
      _pruneCachedNotifications(uid, removed);
      await refreshNotificationBadge();
    } catch (e) {
      print('SupabaseService.deleteNotifications: $e');
      rethrow;
    }
  }

  /// Task 64 — wipes every notification for the current user.
  /// Task 66 — cache patch so the inbox empties instantly.
  Future<void> deleteAllNotifications() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('notifications').delete().eq('recipient_uid', uid);
      _pruneCachedNotifications(uid, null); // null = clear everything
      await refreshNotificationBadge();
    } catch (e) {
      print('SupabaseService.deleteAllNotifications: $e');
      rethrow;
    }
  }

  /// Task 66 — removes [removed] ids (or ALL rows when null) from the cached
  /// notifications list and notifies every listening stream.
  void _pruneCachedNotifications(String uid, Set<String>? removed) {
    final key = 'notifs|$uid';
    final cached = _cache[key];
    if (cached is List<NotificationModel>) {
      final kept = removed == null
          ? const <NotificationModel>[]
          : cached.where((n) => !removed.contains(n.id)).toList();
      _cache[key] = List<NotificationModel>.from(kept);
      _notifyPollStreams(key, _cache[key]);
    }
  }

  /// Task 64 — immediately re-fetch the unread notification count and push it
  /// to every active badge stream (home-screen bell). Without this the badge
  /// kept showing a stale count until the next 60 s poll tick.
  Future<void> refreshNotificationBadge() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      final res = await _sb.from('notifications')
          .select('id')
          .eq('recipient_uid', uid)
          .eq('is_read', false)
          .limit(0)
          .count(CountOption.exact);
      _cache['ncount|$uid'] = res.count;
      _notifyPollStreams('ncount|$uid', res.count);
    } catch (e) {
      print('SupabaseService.refreshNotificationBadge: $e');
    }
  }

  /// Persists the user's FCM device token so the server can push to it.
  Future<void> saveFcmToken(String token) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('users').update({'fcm_token': token}).eq('uid', uid);
    } catch (e) {
      print('SupabaseService.saveFcmToken: $e');
    }
  }

  Future<void> triggerNotification({
    required String recipientUid,
    required String type,
    required String targetId,
    String? content,
  }) async {
    final uid = currentUid;
    if (uid == null || uid == recipientUid) return;
    try {
      final senderProfile = await getUserProfile(uid);
      final senderName = senderProfile?.name ?? 'Someone';
      final senderImage = senderProfile?.profileImageUrl;
      final existing = await _sb.from('notifications').select()
          .eq('recipient_uid', recipientUid).eq('type', type)
          .eq('target_id', targetId).eq('is_read', false).maybeSingle();
      if (existing != null) {
        await _sb.from('notifications').update({
          'count': (existing['count'] as int) + 1,
          'sender_name': senderName,
          'sender_uid': uid,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        }).eq('id', existing['id']);
      } else {
        await _sb.from('notifications').insert({
          'recipient_uid': recipientUid, 'sender_uid': uid, 'sender_name': senderName,
          'sender_image': senderImage, 'type': type, 'target_id': targetId, 'content': content,
        });
      }
      // Dispatch push to the recipient's device even when the app is killed.
      _dispatchPushNotification(
        recipientUid: recipientUid,
        senderName: senderName,
        type: type,
        targetId: targetId,
        content: content,
        senderUid: uid,
      );
    } catch (e) {
      print('SupabaseService.triggerNotification: $e');
    }
  }

  /// Fire-and-forget: look up the recipient's FCM token and invoke the edge
  /// function that calls FCM HTTP v1 API. Errors are silently swallowed so a
  /// Human-readable label for a badge ID.
  String _badgeLabel(String badgeId) {
    const labels = {
      'hot_writer':       'Hot Writer',
      'beloved':          'Beloved',
      'spark':            'Spark',
      'active_commenter': 'Active Commenter',
      'connector':        'Connector',
      'verified':         'Verified Creator',
      'top_voice':        'Top Voice',
      'contest_winner':   'Contest Winner',
      'rising':           'Rising Star',
    };
    return labels[badgeId] ?? badgeId;
  }

  /// missing token never breaks the core notification insert above.
  void _dispatchPushNotification({
    required String recipientUid,
    required String senderName,
    required String type,
    required String targetId,
    String? content,
    String? senderUid,
    Map<String, String> extraData = const {}, // revision 5 — call payloads
  }) async {
    try {
      final rows = await _sb
          .from('users')
          .select('fcm_token')
          .eq('uid', recipientUid)
          .maybeSingle();
      final token = rows?['fcm_token'] as String?;
      if (token == null || token.isEmpty) return;

      String title;
      String body;
      switch (type) {
        case 'like':
          title = 'Someone loves your work!';
          body = '$senderName liked your post';
          break;
        case 'call': // Shabdika 2.0 — voice-call invite (high priority)
          title = senderName;
          body = content ?? 'Incoming voice call 📞';
          break;
        case 'comment':
          title = 'New comment on your post';
          body = '$senderName commented: ${content ?? ''}';
          break;
        case 'follow':
          title = 'New follower!';
          body = '$senderName started following you';
          break;
        case 'repost':
          title = 'Your post was shared!';
          body = '$senderName shared your post';
          break;
        case 'repost_activity':
          title = 'New activity from $senderName';
          body = '$senderName shared a post';
          break;
        case 'reply':
          title = 'New reply on your comment';
          body = '$senderName replied: ${content ?? ''}';
          break;
        case 'follow_request':
          title = 'New follow request';
          body = '$senderName wants to follow you';
          break;
        case 'follow_accepted':
          title = 'Follow request accepted';
          body = '$senderName accepted your follow request';
          break;
        case 'system':
          title = 'शब्दिका';
          body = content ?? 'You have a system notification';
          break;
        case 'admin_warn':
          title = 'A notice from the moderation team';
          body = content ?? 'You have received a moderation notice';
          break;
        case 'vote':
          title = 'New vote on your entry!';
          body = '$senderName voted for your challenge submission';
          break;
        case 'mention':
          final count = int.tryParse(content ?? '1') ?? 1;
          title = 'You were tagged!';
          body = count > 1
              ? '$senderName tagged you and ${count - 1} other${count - 1 == 1 ? '' : 's'} in a post'
              : '$senderName tagged you in a post';
          break;
        case 'live_room':
          title = '$senderName started a podcast! 🎙️';
          body = content != null && content.isNotEmpty ? content : 'Join them now';
          break;
        case 'room_invite':
          title = 'You\'re invited to a live room!';
          body = '$senderName invited you to join: ${content ?? 'Live Room'}';
          break;
        case 'live_room_join_request':
          title = 'New Stage Request 🙋';
          body = '$senderName wants to join your live room: ${content ?? ''}';
          break;
        case 'live_room_speak_request':
          title = 'New Speak Request 🎤';
          body = '$senderName wants to speak in your live room';
          break;
        case 'live_room_accepted':
          title = 'You\'re in! 🎉';
          body = 'Your request to join "${content ?? 'the live room'}" was accepted';
          break;
        case 'streak_milestone':
          final days = content ?? '7';
          title = '$days-day writing streak! 🔥';
          body = 'You\'ve maintained a $days-day streak. Keep the fire burning!';
          break;
        case 'points':
          title = 'Points awarded! ⭐';
          body = content ?? 'You earned new reward points';
          break;
        case 'certificate':
          title = 'Certificate available! 🏆';
          body = content ?? 'Your certificate is ready to view and download';
          break;
        case 'leaderboard':
          title = 'Leaderboard update 🏅';
          body = content ?? 'Check your rank in the monthly rewards';
          break;
        case 'badge_earned':
          final badgeName = _badgeLabel(content ?? '');
          title = 'New badge earned! 🏅';
          body = 'You earned the "$badgeName" badge on शब्दिका';
          break;
        case 'new_post':
          title = '$senderName posted something new';
          body = (content != null && content.isNotEmpty) ? '"$content"' : 'A new piece is waiting for you';
          break;
        // Task 64 — a reel/photo is not "a post": use accurate wording.
        case 'new_reel':
          title = '$senderName posted a new Byte 🎬';
          body = (content != null && content.isNotEmpty) ? '"$content"' : 'Tap to watch';
          break;
        case 'new_photo':
          title = '$senderName posted a new photo 📸';
          body = (content != null && content.isNotEmpty) ? '"$content"' : 'Tap to view';
          break;
        case 'story_mention':
          title = 'Story mention ✨';
          body = '$senderName mentioned you in their story';
          break;
        case 'story_repost':
          title = 'Your story was shared';
          body = '$senderName shared your story to their story';
          break;
        case 'story_share':
          title = 'Your post was shared';
          body = '$senderName shared your post to their story';
          break;
        case 'admin':
          title = senderName;  // admin stores the custom notification title in senderName
          body = content ?? 'You have a message from admin';
          break;
        default:
          title = 'शब्दिका';
          body = content ?? 'You have a new notification';
      }

      await _sb.functions.invoke(
        'send-push-notification',
        body: {
          'token': token,
          'title': title,
          'body': body,
          'data': {
            'type': type,
            'targetId': targetId,
            if (senderUid != null) 'senderUid': senderUid,
            ...extraData,
          },
        },
      );
    } catch (e) {
      print('SupabaseService._dispatchPushNotification: $e');
    }
  }

  /// Shabdika 2.0 — voice-call invite push.
  /// Fired by VoiceCallService.startCall right after the server RPC inserts
  /// the ringing row. Without this the callee's device NEVER wakes up when
  /// the app is backgrounded/terminated (the push pipeline is
  /// client-dispatched for this app — same pattern as likes/comments).
  ///
  /// Revision 5 — the payload now carries the caller's name, avatar and the
  /// call kind, so the callee's BACKGROUND/KILLED isolate can present the
  /// native incoming-call screen (CallKit / full-screen intent) without any
  /// extra database round-trip.
  void dispatchCallPush({
    required String recipientUid,
    required String senderName,
    required String callId,
    required String senderUid,
    String? senderImage,
    String kind = 'voice',
  }) {
    _dispatchPushNotification(
      recipientUid: recipientUid,
      senderName: senderName,
      type: 'call',
      targetId: callId,
      content: 'Incoming ${kind == 'video' ? 'video' : 'voice'} call 📞',
      senderUid: senderUid,
      extraData: {
        'callerName': senderName,
        if (senderImage != null && senderImage.isNotEmpty)
          'callerImage': senderImage,
        'kind': kind,
      },
    );
  }

  Stream<Map<String, dynamic>> getAdminStatsStream() {
    return _pollStream<Map<String, dynamic>>(
      cacheKey: 'astats',
      defaultValue: {'totalUsers': 0, 'totalPosts': 0, 'pendingReports': 0, 'verifiedUsers': 0},
      interval: const Duration(seconds: 30),
      fetch: () async {
        int totalUsers = 0, totalPosts = 0, pendingReports = 0, verifiedUsers = 0;
        try { totalUsers = await _sb.from('users').count(); } catch (_) {}
        try { totalPosts = await _sb.from('posts').count(); } catch (_) {}
        try { pendingReports = (await _sb.from('reports').select('id').eq('status', 'pending')).length; } catch (_) {}
        try { verifiedUsers = (await _sb.from('users').select('uid').eq('is_verified', true)).length; } catch (_) {}
        return {'totalUsers': totalUsers, 'totalPosts': totalPosts, 'pendingReports': pendingReports, 'verifiedUsers': verifiedUsers};
      },
    );
  }

  Stream<List<PostReport>> getPendingReportsStream() {
    return _pollStream<List<PostReport>>(
      cacheKey: 'rpts',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('post_reports').select()
            .eq('status', 'pending')
            .order('created_at', ascending: false);
        return data.map((d) => PostReport.fromSupabase(d)).toList();
      },
    );
  }

  Future<void> resolveReport(
    String reportId,
    String action, {
    required String authorUid,
    required String postId,
  }) async {
    // Mark report resolved
    if (action == 'ignore') {
      await _sb.rpc('admin_ignore_report', params: {'r_id': reportId});
    } else {
      await _sb.from('post_reports').update({'status': 'resolved'}).eq('id', reportId);
    }

    // Act on the content / user via RPC to bypass RLS
    if (action == 'warn_user') {
      await _sb.rpc('admin_warn_user', params: {
        'u_id': authorUid,
        'warn_content': 'Your post has been reviewed by the moderation team and a formal warning has been issued. Please review community guidelines.',
      }).catchError((e) => print('Warn failed: $e'));
    } else if (action == 'delete_post') {
      await _sb.rpc('admin_delete_post', params: {'p_id': postId}).catchError((e) => print('Delete failed: $e'));
      postDeletedNotifier.value = postId;
      
      // Notify them it was deleted
      await _sb.rpc('admin_warn_user', params: {
        'u_id': authorUid,
        'warn_content': 'Your post has been removed by the moderation team for violating community guidelines.',
      }).catchError((_) => null);
    }

    // Refresh reports stream instantly
    try {
      final fresh = await _sb.from('post_reports').select()
          .eq('status', 'pending')
          .order('created_at', ascending: false);
      final list = fresh.map((d) => PostReport.fromSupabase(d)).toList();
      _cache['rpts'] = list;
      _notifyPollStreams('rpts', list);
    } catch (_) {}
  }

  /// Sends a community-guidelines warning notification to a user.
  /// Used by in-app admin moderation (e.g., comment deletion with a warning).
  Future<void> adminWarnUser({
    required String targetUid,
    required String reason,
  }) async {
    try {
      await _sb.rpc('admin_warn_user', params: {
        'u_id': targetUid,
        'warn_content': reason,
      });
      _dispatchPushNotification(
        recipientUid: targetUid,
        senderName: 'Moderation Team',
        type: 'admin_warn',
        targetId: '',
        content: reason,
        senderUid: currentUid,
      );
    } catch (e) {
      print('SupabaseService.adminWarnUser: $e');
    }
  }

  /// Pre-seeds the poll-stream cache with a known profile.
  /// Called before subscribing to getOwnProfileStream() so the first emission
  /// is the real profile rather than the null default value.
  void preSeedUserProfile(UserModel profile) {
    _cache['user|${profile.uid}'] = profile;
  }

  /// Stream of the currently logged-in user's own profile.
  ///
  /// Revision 9 — REAL-TIME moderation propagation. Three layers guarantee an
  /// admin restrict/unrestrict lands on the user's device within seconds:
  ///   1. Supabase Realtime subscription on the own `users` row
  ///      ([watchOwnProfileRow]) pushes the fresh profile the moment the admin
  ///      RPC commits — instant restore, no re-login.
  ///   2. This poll stream now force-refreshes (bypasses the profile cache)
  ///      every 20 s — previously it re-read the SAME cached profile forever,
  ///      so a lifted restriction never reached the app until re-login.
  ///   3. [refreshOwnProfileNow] on app resume (realtime sockets are often
  ///      dead after backgrounding).
  Stream<UserModel?> getOwnProfileStream() {
    final uid = currentUid;
    if (uid == null) return const Stream.empty();
    return _pollStream<UserModel?>(
      cacheKey: 'user|$uid',
      defaultValue: null,
      interval: const Duration(seconds: 20),
      fetch: () => getUserProfile(uid, forceFresh: true),
    );
  }

  // ── Own-profile realtime moderation propagation ───────────────────────────

  /// Subscribes to Supabase Realtime changes on the logged-in user's own
  /// `users` row. When an admin restricts / unrestricts / suspends / unsuspends
  /// the account, the fresh row is pushed into every `user|{uid}` poll stream
  /// and the AuthService profile is re-synced — the restriction overlay and
  /// all entry gates update within a second, WITHOUT a re-login.
  ///
  /// Requires `public.users` to be a member of the `supabase_realtime`
  /// publication (added server-side). If the subscription fails, the method
  /// returns null and the 20 s poll + resume refresh still cover propagation.
  RealtimeChannel? watchOwnProfileRow(String uid) {
    try {
      final channel = _sb.channel('ownprofile_$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'users',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'uid',
            value: uid,
          ),
          callback: (payload) {
            final row = payload.newRecord;
            if (row.isEmpty) {
              // REPLICA IDENTITY quirk — pull the row explicitly.
              _handleOwnProfileRowChange(uid);
              return;
            }
            _applyOwnProfileRow(uid, UserModel.fromSupabase(row));
          },
        )
        ..subscribe();
      return channel;
    } catch (e) {
      debugPrint('watchOwnProfileRow: $e');
      return null;
    }
  }

  /// Teardown for [watchOwnProfileRow].
  Future<void> unsubscribeOwnProfileRow(RealtimeChannel? channel) async {
    if (channel == null) return;
    try {
      await _sb.removeChannel(channel);
    } catch (_) {}
  }

  /// Applies a freshly received own-profile row: refreshes the cache, pushes
  /// into every `user|{uid}` poll stream, patches users-list caches, and —
  /// when a restriction-relevant field changed — re-syncs the AuthService
  /// profile so app-wide gates (create orb, publish flows, login checks)
  /// immediately observe the new state.
  Future<void> _applyOwnProfileRow(String uid, UserModel fresh) async {
    try {
      final old = _cache['user|$uid'];
      final bool banRelevant = old is! UserModel ||
          old.isBlockedByAdmin != fresh.isBlockedByAdmin ||
          old.status != fresh.status ||
          old.blockedUntil != fresh.blockedUntil;
      _cache['user|$uid'] = fresh;
      _notifyPollStreams('user|$uid', fresh);
      _patchUserInListCaches(fresh);
      if (banRelevant) {
        // Re-read the canonical profile (by email, dedup'd) and fire
        // profileNotifier so every listener sees the new restriction state.
        await AuthService.instance.loadProfile();
      }
    } catch (e) {
      debugPrint('_applyOwnProfileRow: $e');
    }
  }

  /// Pulls the own row explicitly (fallback path for [watchOwnProfileRow]).
  Future<void> _handleOwnProfileRowChange(String uid) async {
    try {
      final fresh = await getUserProfile(uid, forceFresh: true);
      if (fresh != null) await _applyOwnProfileRow(uid, fresh);
    } catch (e) {
      debugPrint('_handleOwnProfileRowChange: $e');
    }
  }

  /// Force-refreshes the own profile NOW and pushes it everywhere. Called on
  /// app RESUME: realtime sockets are usually dead after backgrounding, so an
  /// admin unrestrict that happened while the app was in the background must
  /// be picked up the moment the user returns.
  Future<void> refreshOwnProfileNow() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      final fresh = await getUserProfile(uid, forceFresh: true);
      if (fresh != null) await _applyOwnProfileRow(uid, fresh);
    } catch (e) {
      debugPrint('refreshOwnProfileNow: $e');
    }
  }

  Future<void> sendAdminNotification({
    required String recipientUid,
    required String message,
  }) async {
    try {
      await _sb.rpc('admin_warn_user', params: {
        'u_id': recipientUid,
        'warn_content': message,
      });
      _dispatchPushNotification(
        recipientUid: recipientUid,
        senderName: 'Moderation Team',
        type: 'admin_warn',
        targetId: '',
        content: message,
        senderUid: currentUid,
      );
    } catch (e) {
      print('sendAdminNotification via RPC failed: $e');
    }
  }

  Future<void> blockUser(String uid, {Duration? duration, String? reason}) async {
    final expiry = duration != null ? DateTime.now().add(duration).toIso8601String() : null;
    
    try {
      await _sb.rpc('admin_block_user', params: {
        'target_uid': uid,
        'admin_reason': reason ?? 'Violation of community guidelines',
        'expiry_at': expiry,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      // Fallback to direct update if RPC is not yet created
      print('Admin RPC failed, falling back to direct update: $e');
      final row = await _sb.from('users').select('block_count').eq('uid', uid).maybeSingle();
      final currentBlockCount = (row?['block_count'] as int?) ?? 0;
      final res = await _sb.from('users').update({
        'is_blocked': true,
        'block_expires_at': expiry,
        'block_reason': reason,
        'block_count': currentBlockCount + 1,
      }).eq('uid', uid).select().timeout(const Duration(seconds: 10));

      if (res.isEmpty) {
        final exists = await _sb.from('users').select('uid').eq('uid', uid).maybeSingle();
        if (exists == null) throw Exception('No user found with UID $uid');
        throw Exception('RLS Permission Denied: Admin does not have UPDATE rights. Please run the SQL RPC fix.');
      }
    }
    _refreshUserInStreams(uid);
  }

  Future<void> suspendUser(String uid, {String? reason}) async {
    try {
      await _sb.rpc('admin_suspend_user', params: {
        'target_uid': uid,
        'admin_reason': reason ?? 'Violation of community guidelines',
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      // Fallback to direct update if RPC is not yet created
      print('Admin RPC failed, falling back to direct update: $e');
      final row = await _sb.from('users').select('strikes').eq('uid', uid).maybeSingle();
      final currentStrikes = (row?['strikes'] as int?) ?? 0;
      final res = await _sb.from('users').update({
        'status': 'suspended',
        'is_blocked': true,
        'block_reason': reason,
        'strikes': currentStrikes + 1,
      }).eq('uid', uid).select().timeout(const Duration(seconds: 10));

      if (res.isEmpty) {
        final exists = await _sb.from('users').select('uid').eq('uid', uid).maybeSingle();
        if (exists == null) throw Exception('No user found with UID $uid');
        throw Exception('RLS Permission Denied: Admin does not have UPDATE rights. Please run the SQL RPC fix.');
      }
    }
    _refreshUserInStreams(uid);
  }

  Future<void> unsuspendUser(String uid) async {
    try {
      await _sb.rpc('admin_unsuspend_user', params: {'target_uid': uid})
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      print('Admin RPC failed, falling back to direct update: $e');
      await _sb.from('users').update({
        'status': 'active',
        'is_blocked': false,
        'block_reason': null,
        'block_expires_at': null,
      }).eq('uid', uid);
    }
    _refreshUserInStreams(uid);
  }

  Future<void> unblockUser(String uid) async {
    await _sb.from('users').update({'is_blocked': false, 'block_expires_at': null, 'block_reason': null}).eq('uid', uid);
    _refreshUserInStreams(uid);
  }

  // ── User-to-User Blocking ──────────────────────────────────────────────────

  /// Loads the block cache from the database. Call once after login.
  Future<void> loadBlockCache() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      final data = await _sb.from('user_blocks').select('blocker_uid, blocked_uid');
      _myBlockedUids = Set<String>.from(
        data.where((r) => r['blocker_uid'] == uid).map((r) => r['blocked_uid'] as String),
      );
      _blockedByUids = Set<String>.from(
        data.where((r) => r['blocked_uid'] == uid).map((r) => r['blocker_uid'] as String),
      );
    } catch (e) {
      debugPrint('loadBlockCache: $e');
    }
  }

  bool isBlockedByMe(String targetUid) => _myBlockedUids.contains(targetUid);
  bool isBlockedByThem(String targetUid) => _blockedByUids.contains(targetUid);
  bool isEitherBlocked(String targetUid) =>
      _myBlockedUids.contains(targetUid) || _blockedByUids.contains(targetUid);

  /// Blocks [targetUid]: inserts into user_blocks, removes follows/requests both ways.
  Future<void> blockUserByMe(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('user_blocks').upsert(
      {'blocker_uid': uid, 'blocked_uid': targetUid},
      onConflict: 'blocker_uid,blocked_uid',
    );
    _myBlockedUids.add(targetUid);
    _cache['block|$targetUid'] = true;
    _notifyPollStreams('block|$targetUid', true);
    // Signal all screens (home feed, etc.) to purge this user's content instantly.
    userBlockedNotifier.value = targetUid;
    // Remove follows and pending requests in both directions.
    await Future.wait([
      _sb.from('follows').delete().eq('follower_uid', uid).eq('following_uid', targetUid),
      _sb.from('follows').delete().eq('follower_uid', targetUid).eq('following_uid', uid),
      _sb.from('follow_requests').delete().eq('requester_uid', uid).eq('target_uid', targetUid),
      _sb.from('follow_requests').delete().eq('requester_uid', targetUid).eq('target_uid', uid),
    ]);
  }

  /// Unblocks [targetUid]. Both parties can interact again after this.
  Future<void> unblockUserByMe(String targetUid) async {
    final uid = currentUid;
    if (uid == null) return;
    await _sb.from('user_blocks').delete()
        .eq('blocker_uid', uid).eq('blocked_uid', targetUid);
    _myBlockedUids.remove(targetUid);
    _cache['block|$targetUid'] = false;
    _notifyPollStreams('block|$targetUid', false);
  }

  /// Reactive stream that immediately emits on block/unblock actions.
  Stream<bool> isBlockedByMeStream(String targetUid) {
    return _pollStream<bool>(
      cacheKey: 'block|$targetUid',
      defaultValue: isBlockedByMe(targetUid),
      interval: const Duration(seconds: 30),
      fetch: () async => isBlockedByMe(targetUid),
    );
  }

  Stream<List<Map<String, dynamic>>> getMyBlocksStream() {
    final uid = currentUid;
    if (uid == null) return Stream.value([]);
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'myblocks|$uid',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        final data = await _sb.from('user_blocks')
            .select('blocked_uid, created_at')
            .eq('blocker_uid', uid)
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(data);
      },
    );
  }

  /// Permanently deletes a user: blacklists their email and calls a single
  /// SECURITY DEFINER RPC that bypasses RLS to hard-delete all content,
  /// the public.users row, and the auth.users row — nothing can come back.
  Future<void> deleteUserPermanently(String uid, {required String reason}) async {
    // 1. Fetch email before deletion (needed for blacklist).
    final profile = await getUserProfile(uid);
    final email = profile?.email ?? '';

    // 2. Blacklist email first — banned even if the RPC below partially fails.
    if (email.isNotEmpty) {
      await blacklistEmail(email, reason: reason, bannedByUid: currentUid ?? '');
    }

    // 3. One SECURITY DEFINER RPC deletes all content + public.users + auth.users.
    //    Runs as postgres (bypasses every RLS policy) — the only reliable way
    //    for an admin client to delete another user's rows.
    await _sb.rpc('admin_delete_user_permanently', params: {'p_uid': uid});

    // 4. Remove from in-memory caches so the list updates without waiting for poll.
    _removeUserFromCaches(uid);
  }

  Future<void> blacklistEmail(String email, {required String reason, required String bannedByUid}) async {
    final normalised = email.trim().toLowerCase();
    try {
      // Use SECURITY DEFINER RPC — bypasses RLS, runs as the DB owner.
      await _sb.rpc('admin_upsert_email_blacklist', params: {
        'p_email': normalised,
        'p_reason': reason,
        'p_banned_by': bannedByUid,
      });
    } catch (e) {
      // Non-fatal: the user is already marked permanently_deleted.
      // Blacklisting is a secondary safeguard; log and continue.
      print('SupabaseService.blacklistEmail: $e');
    }
  }

  Future<bool> isEmailBlacklisted(String email) async {
    final normalised = email.trim().toLowerCase();
    try {
      // Direct table query is blocked by RLS (FOR ALL USING false).
      // Use the SECURITY DEFINER RPC which bypasses RLS.
      final res = await _sb.rpc('check_email_blacklisted', params: {'p_email': normalised});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  void _removeUserFromCaches(String uid) {
    _cache.remove('user|$uid');
    for (final key in _cache.keys.toList()) {
      final val = _cache[key];
      if (val is List<UserModel>) {
        final filtered = val.where((u) => u.uid != uid).toList();
        if (filtered.length != val.length) {
          _cache[key] = filtered;
          _notifyPollStreams(key, filtered);
        }
      }
    }
    _saveCacheToDisk();
  }

  Future<void> _refreshUserInStreams(String uid) async {
    try {
      // forceFresh — this helper exists to PUSH fresh state into the streams;
      // without the bypass it could re-serve the stale cached profile and
      // silently no-op the very update it was meant to propagate.
      final fresh = await getUserProfile(uid, forceFresh: true);
      if (fresh != null) {
        _cache['user|$uid'] = fresh;
        _notifyPollStreams('user|$uid', fresh);
        _patchUserInListCaches(fresh);
      }
    } catch (e) {
      print('SupabaseService._refreshUserInStreams error: $e');
    }
  }

  /// Replaces a user inside every cached users-list (keys like 'users|q|filter')
  /// so admin views stay correct after block/suspend/unsuspend even across
  /// log-out / log-in cycles where the list cache is read from disk.
  void _patchUserInListCaches(UserModel updated) {
    final keys = _cache.keys.where((k) => k.startsWith('users|')).toList();
    for (final key in keys) {
      final list = _cache[key];
      if (list is List<UserModel>) {
        // Apply filter semantics so a now-blocked user appears in the 'Blocked'
        // filter and disappears from non-matching ones.
        final filterPart = key.split('|').length >= 3 ? key.split('|')[2] : 'All';
        final searchPart = key.split('|').length >= 2 ? key.split('|')[1] : '';
        bool matchesFilter(UserModel u) {
          switch (filterPart) {
            case 'Verified': return u.isVerified;
            case 'Pending': return u.verificationStatus == 'pending';
            case 'Blocked': return u.isBlocked;
            default: return true;
          }
        }
        bool matchesSearch(UserModel u) {
          if (searchPart.isEmpty) return true;
          final q = searchPart.toLowerCase();
          return u.name.toLowerCase().contains(q) || u.username.toLowerCase().contains(q);
        }
        final without = list.where((u) => u.uid != updated.uid).toList();
        final shouldInclude = matchesFilter(updated) && matchesSearch(updated);
        final patched = shouldInclude ? [updated, ...without] : without;
        _cache[key] = patched;
        _notifyPollStreams(key, patched);
      }
    }
    _saveCacheToDisk();
  }

  Stream<List<Map<String, dynamic>>> getStaffAdminsStream() {
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'sadmins',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('staff_admins').select()
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(data);
      },
    );
  }

  Future<void> toggleStaffAdminActive(String id, bool isActive) async {
    // Task 68 — run through the SECURITY DEFINER RPC. The old direct-table
    // write needed the SIGNED-IN app user to have role='admin' (RLS), so
    // deactivating from the PIN-gated dashboard with a writer account
    // silently did nothing. The RPC also re-syncs the badge instantly.
    try {
      await _sb.rpc('admin_staff_set_active',
          params: {'p_id': id, 'p_active': isActive});
      return;
    } catch (e) {
      print('admin_staff_set_active RPC failed, falling back: $e');
    }
    try {
      await _sb.from('staff_admins').update({'is_active': isActive}).eq('id', id);
      final row = await _sb.from('staff_admins').select('email, kind').eq('id', id).maybeSingle();
      final email = (row?['email'] as String?)?.trim().toLowerCase();
      if (email != null && email.isNotEmpty) {
        await syncAdminStatusForEmail(email,
            kind: (row?['kind'] as String?) ?? 'admin');
      }
    } catch (_) {
      rethrow;
    }
  }

  Future<void> deleteStaffAdmin(String id) async {
    // Task 68 — run through the SECURITY DEFINER RPC: deletes the staff row
    // AND demotes the matching app account (role, verification + badge)
    // atomically, regardless of which account is signed in on the device.
    try {
      await _sb.rpc('admin_staff_delete', params: {'p_id': id});
      return;
    } catch (e) {
      print('admin_staff_delete RPC failed, falling back: $e');
    }

    // Fallback (old path): capture the email + kind before deletion so we can
    // demote the corresponding public.users row.
    String? demoteEmail;
    String demoteKind = 'admin';
    try {
      final row = await _sb.from('staff_admins').select('email, kind').eq('id', id).maybeSingle();
      demoteEmail = (row?['email'] as String?)?.trim().toLowerCase();
      demoteKind = (row?['kind'] as String?) ?? 'admin';
    } catch (_) {}

    await _sb.from('staff_admins').delete().eq('id', id);

    if (demoteEmail != null && demoteEmail.isNotEmpty) {
      await syncAdminStatusForEmail(demoteEmail, kind: demoteKind);
    }
  }

  /// Synchronizes a user's staff status with the staff_admins table.
  /// Called: (1) after every login, (2) after creating a staff admin/moderator,
  /// (3) after deleting a staff member. Uses the SECURITY DEFINER RPC so RLS
  /// doesn't block the role/is_verified/badges update.
  /// [kind] — 'admin' → blue tick + Shabdika logo, 'moderator' → green tick.
  Future<void> syncAdminStatusForEmail(String email, {String kind = 'admin'}) async {
    final normalized = email.trim().toLowerCase();
    if (normalized.isEmpty) return;
    try {
      await _sb.rpc('sync_admin_status_for_email', params: {
        'target_email': normalized,
        'p_kind': kind,
      });
    } catch (e) {
      // Fallback: direct update (will succeed only if RLS allows it).
      print('sync_admin_status_for_email RPC missing/failed: $e');
      try {
        final hit = await _sb.from('staff_admins')
            .select('email')
            .eq('email', normalized)
            .eq('is_active', true)
            .maybeSingle();
        if (hit != null) {
          await _sb.from('users').update({
            'role': kind == 'moderator' ? 'moderator' : 'admin',
            'is_verified': true,
          }).eq('email', normalized);
        } else {
          await _sb.from('users').update({
            'role': 'writer',
            'is_verified': false,
          }).eq('email', normalized).or('role.eq.admin,role.eq.moderator');
        }
      } catch (_) {}
    }
    // Invalidate cached profile + user lists so the badge appears immediately.
    _cache.remove('user|${AuthService.instance.currentUid ?? ''}');
    _refreshUsersListCaches();
  }

  /// [kind] — 'admin' (blue tick + Shabdika logo) or 'moderator' (green tick).
  Future<void> createStaffAdmin({required String name, required String email, required String password, required List<String> roles, String kind = 'admin'}) async {
    final normalizedEmail = email.trim().toLowerCase();
    try {
      await _sb.rpc('admin_create_staff', params: {
        'admin_name': name,
        'admin_email': normalizedEmail,
        'admin_password': password,
        'admin_roles': roles,
        'admin_kind': kind,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      print('SupabaseService.createStaffAdmin RPC failed, falling back: $e');
      try {
        await _sb.from('staff_admins').insert({
          'name': name,
          'email': normalizedEmail,
          'password': password,
          'roles': roles,
          'is_active': true,
          'kind': kind,
        });
      } catch (e) {
        print('SupabaseService.createStaffAdmin error: $e');
        final msg = e.toString();
        final isSchemaIssue = (msg.contains('PGRST204') || msg.contains('column') ||
            msg.contains('null value') || msg.contains('foreign key') ||
            msg.contains('does not exist')) && !msg.contains('row-level security');

        if (isSchemaIssue) {
          throw Exception('schema_migration_required');
        }
        rethrow;
      }
    }
    // Auto-promote: if a public.users row already exists for this email,
    // mark them admin/moderator + verified + badge immediately. Uses the
    // SECURITY DEFINER RPC to bypass RLS that would otherwise block role
    // escalation.
    await syncAdminStatusForEmail(normalizedEmail, kind: kind);
    // Push fresh list — wrapped in try-catch so a SELECT-RLS failure doesn't
    // surface as an error after the INSERT already succeeded.
    try {
      final fresh = await _sb.from('staff_admins').select().order('created_at', ascending: false);
      final list = List<Map<String, dynamic>>.from(fresh);
      _cache['sadmins'] = list;
      _notifyPollStreams('sadmins', list);
    } catch (_) {}
  }

  /// Checks whether the given email is registered as a staff admin and applies
  /// admin role + verified badge to their public.users row if so. Called when
  /// new users complete onboarding so admins designated *before* they sign up
  /// still get their badge.
  Future<bool> _maybeAutoVerifyAdmin(String email) async {
    try {
      final hit = await _sb.from('staff_admins')
          .select('email')
          .eq('email', email.trim().toLowerCase())
          .eq('is_active', true)
          .maybeSingle();
      return hit != null;
    } catch (e) {
      print('_maybeAutoVerifyAdmin: $e');
      return false;
    }
  }

  /// Forces all `users|*` list caches to refetch on their next emission so the
  /// admin's verified badge appears in user lists without manual refresh.
  void _refreshUsersListCaches() {
    final keys = _cache.keys.where((k) => k.startsWith('users|')).toList();
    for (final k in keys) {
      _cache.remove(k);
    }
  }

  Future<void> updateStaffAdminRoles(String id, List<String> roles) async {
    await _sb.from('staff_admins').update({'roles': roles}).eq('id', id);
  }

  Future<void> setSuperAdminPin(String pin) async {
    try {
      await _sb.rpc('admin_set_config', params: {
        'config_key': 'super_admin_pin',
        'config_value': pin,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      print('setSuperAdminPin RPC failed, falling back: $e');
      // Direct fallback
      await _sb.from('admin_config').upsert({'key': 'super_admin_pin', 'value': pin});
    }
  }

  Future<Map<String, dynamic>?> authenticateStaffAdmin(String email, String password) async {
    try {
      return await _sb.from('staff_admins').select()
          .eq('email', email).eq('password', password).eq('is_active', true).maybeSingle();
    } catch (e) {
      print('SupabaseService.authenticateStaffAdmin: $e');
      return null;
    }
  }

  /// Task 69 — fetch an ACTIVE staff row by email only (no password).
  /// Used by the staff login's "Continue with Google" flow and by the
  /// app-credentials path: after the user authenticates with Supabase Auth
  /// we only need to know whether that email has been granted staff access,
  /// and with which roles/kind.
  Future<Map<String, dynamic>?> getActiveStaffAdminByEmail(String email) async {
    final normalized = email.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    try {
      return await _sb.from('staff_admins').select()
          .eq('email', normalized)
          .eq('is_active', true)
          .maybeSingle();
    } catch (e) {
      print('SupabaseService.getActiveStaffAdminByEmail: $e');
      return null;
    }
  }

  Future<String?> getSuperAdminPin() async {
    const fallbackPin = '786786';
    try {
      // setSuperAdminPin writes to admin_config as a key-value row
      final data = await _sb.from('admin_config')
          .select('value')
          .eq('key', 'super_admin_pin')
          .maybeSingle();
      final dbPin = data?['value'] as String?;
      return (dbPin != null && dbPin.isNotEmpty) ? dbPin : fallbackPin;
    } catch (e) {
      final msg = e.toString();
      // Suppress expected "table missing" — admin_config is optional, fallback PIN is used
      if (!msg.contains('PGRST205') && !msg.contains('admin_config')) {
        print('SupabaseService.getSuperAdminPin: $e');
      }
      return fallbackPin;
    }
  }

  /// Task 48 — generic admin_config writer (key-value). Used for the store
  /// links the share-landing page shows as download buttons.
  Future<void> setAdminConfigValue(String key, String value) async {
    try {
      await _sb.rpc('admin_set_config', params: {
        'config_key': key,
        'config_value': value,
      }).timeout(const Duration(seconds: 10));
    } catch (e) {
      print('setAdminConfigValue($key) RPC failed, falling back: $e');
      await _sb.from('admin_config').upsert({'key': key, 'value': value});
    }
  }

  /// Task 48 — current store links ('playstore_url' / 'appstore_url').
  /// Missing/empty keys are simply absent from the returned map.
  Future<Map<String, String>> getStoreLinks() async {
    try {
      final rows = await _sb
          .from('admin_config')
          .select('key,value')
          .inFilter('key', ['playstore_url', 'appstore_url']);
      final out = <String, String>{};
      for (final r in (rows as List).cast<Map<String, dynamic>>()) {
        final v = r['value']?.toString() ?? '';
        if (v.isNotEmpty) out[r['key'].toString()] = v;
      }
      return out;
    } catch (e) {
      print('SupabaseService.getStoreLinks: $e');
      return {};
    }
  }

  // ── Shabdika 3.0 — commerce settings (admin_config key/value) ────────────

  /// Reads a single admin_config key; returns [fallback] when missing.
  Future<String> getAdminConfigValue(String key, String fallback) async {
    try {
      final row = await _sb
          .from('admin_config')
          .select('value')
          .eq('key', key)
          .maybeSingle();
      final v = row?['value']?.toString();
      return (v != null && v.isNotEmpty) ? v : fallback;
    } catch (e) {
      print('SupabaseService.getAdminConfigValue($key): $e');
      return fallback;
    }
  }

  /// Coin listing fee for the Shabdika Shop
  /// (v3_settings.shop_listing_coins, default 100 coins).
  Future<int> getShopListingFee() async {
    try {
      final row = await _sb
          .from('v3_settings')
          .select('value')
          .eq('key', 'shop_listing_coins')
          .maybeSingle();
      return int.tryParse(row?['value']?.toString() ?? '') ?? 100;
    } catch (e) {
      print('SupabaseService.getShopListingFee: $e');
      return 100;
    }
  }

  Stream<List<Map<String, dynamic>>> getChallengesStream() {
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'challs',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('challenges').select()
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(data);
      },
    );
  }

  Future<void> createChallenge(String title, String description, String icon) async {
    await _sb.from('challenges').insert({'title': title, 'description': description, 'badge_icon': icon});
  }

  Future<void> createDetailedChallenge({
    required String title, required String description, required String category,
    required String evaluationCriteria, required String rewardBadge,
    required String rewardBadge2nd, required String rewardBadge3rd,
    required String rewardDescription, required DateTime startDate, required DateTime endDate,
    String? prize,
  }) async {
    await _sb.from('challenges').insert({
      'id': const Uuid().v4(),
      'title': title, 'description': description, 'category': category,
      'evaluation_criteria': evaluationCriteria, 'reward_badge': rewardBadge,
      'reward_badge_2nd': rewardBadge2nd, 'reward_badge_3rd': rewardBadge3rd,
      'reward_description': rewardDescription, 'start_date': startDate.toUtc().toIso8601String(),
      'end_date': endDate.toUtc().toIso8601String(), 'prize': prize, 'status': 'upcoming',
      'is_active': true,
    });
  }

  Future<void> deleteChallenge(String id) async { await _sb.from('challenges').delete().eq('id', id); }
  Future<void> startChallenge(String id) async { await _sb.from('challenges').update({'status': 'active', 'is_active': true, 'start_date': DateTime.now().toUtc().toIso8601String()}).eq('id', id); }
  Future<void> endChallenge(String id) async { 
    await _sb.from('challenges').update({'status': 'ended'}).eq('id', id); 
  }
  
  Future<void> announceResults(String id) async { 
    await finalizeChallengeWinners(id);
    await _sb.from('challenges').update({'status': 'results_announced'}).eq('id', id); 
  }

  Future<void> finalizeChallengeWinners(String challengeId) async {
    try {
      // 1. Get Challenge details
      final challRes = await _sb.from('challenges').select().eq('id', challengeId).single();
      final badge1 = challRes['reward_badge']?.toString();
      final badge2 = challRes['reward_badge_2nd']?.toString();
      final badge3 = challRes['reward_badge_3rd']?.toString();

      // 2. Get Votes to determine top 3
      final votes = await _sb.from('challenge_votes').select().eq('challenge_id', challengeId);
      final Map<String, int> authorVotes = {};
      for (final v in votes) {
        final uid = v['author_uid'] as String;
        authorVotes[uid] = (authorVotes[uid] ?? 0) + 1;
      }

      final sortedUids = authorVotes.keys.toList();
      sortedUids.sort((a, b) => authorVotes[b]!.compareTo(authorVotes[a]!));

      final winners = sortedUids.take(3).toList();
      if (winners.isEmpty) return;

      // 3. Update Challenge with winners
      await _sb.from('challenges').update({'winner_uids': winners}).eq('id', challengeId);

      // 4. Award Badges and Notify
      for (int i = 0; i < winners.length; i++) {
        final uid = winners[i];
        final badge = (i == 0) ? badge1 : (i == 1 ? badge2 : badge3);
        
        if (badge != null && badge.isNotEmpty && badge != 'none') {
          // Add badge to user profile if they don't have it
          final user = await getUserProfile(uid);
          if (user != null) {
            final List<String> currentBadges = List<String>.from(user.badges);
            if (!currentBadges.contains(badge)) {
              currentBadges.add(badge);
              await _sb.from('users').update({'badges': currentBadges}).eq('uid', uid);
              _refreshUserInStreams(uid);
            }
          }
        }

        // Send notification
        final rank = i + 1;
        final posStr = rank == 1 ? "1st" : (rank == 2 ? "2nd" : "3rd");
        await triggerNotification(
          recipientUid: uid,
          type: 'system',
          targetId: 'challenge_win_$challengeId',
          content: "🏆 Congratulations! You secured $posStr place in the '${challRes['title']}' challenge! Your special badge has been added to your profile.",
        );
      }
    } catch (e) {
      print('SupabaseService.finalizeChallengeWinners: $e');
    }
  }

  Future<void> joinChallenge(String challengeId) async {
    final uid = currentUid;
    if (uid == null) return;
    
    // Optimistic update for the status button
    final joinKey = 'isjoined|$challengeId';
    _cache[joinKey] = true;
    _notifyPollStreams(joinKey, true);

    // Optimistic update for the participants count/list in the challenge details
    final challKey = 'chall|$challengeId';
    final cachedChall = _cache[challKey];
    if (cachedChall is CommunityChallenge) {
      if (!cachedChall.participants.contains(uid)) {
        final updated = cachedChall.copyWith(
          participants: [...cachedChall.participants, uid]
        );
        _cache[challKey] = updated;
        _notifyPollStreams(challKey, updated);
      }
    }
    
    // Optimistic update for the general challenges lists (pubchalls, challs)
    for (final listKey in ['pubchalls', 'challs']) {
      final list = _cache[listKey];
      if (list is List) {
        bool changed = false;
        final updatedList = list.map((item) {
          if (item is Map<String, dynamic> && item['id'] == challengeId) {
            final parts = List<String>.from(item['participants'] ?? []);
            if (!parts.contains(uid)) {
              parts.add(uid);
              changed = true;
              return {...item, 'participants': parts};
            }
          }
          return item;
        }).toList();
        if (changed) {
          _cache[listKey] = updatedList;
          _notifyPollStreams(listKey, updatedList);
        }
      }
    }

    _saveCacheToDisk();

    try {
      await _sb.rpc('join_challenge', params: {'p_challenge_id': challengeId});
      // Shabdika 2.0: official contest participation bonus (+10, idempotent
      // per contest server-side).
      try {
        await _sb.rpc('award_contest_participation', params: {
          'p_user_uid': uid,
          'p_contest_id': challengeId,
        });
      } catch (e2) {
        print('SupabaseService.award_contest_participation: $e2');
      }
    } catch (e) {
      // Revert on error
      _cache[joinKey] = false;
      _notifyPollStreams(joinKey, false);
      print('SupabaseService.joinChallenge: $e');
    }
  }

  Stream<String?> getUserVoteStream(String challengeId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(null);
    return _pollStream<String?>(
      cacheKey: 'myvote|$challengeId',
      defaultValue: null,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('challenge_votes')
            .select('post_id')
            .eq('challenge_id', challengeId)
            .eq('voter_uid', uid)
            .maybeSingle();
        return data?['post_id'] as String?;
      },
    );
  }

  Stream<bool> isUserJoinedChallengeStream(String challengeId) {
    final uid = currentUid;
    if (uid == null) return Stream.value(false);
    return _pollStream<bool>(
      cacheKey: 'isjoined|$challengeId',
      defaultValue: false,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('challenge_participants')
            .select()
            .eq('challenge_id', challengeId)
            .eq('user_uid', uid)
            .maybeSingle();
        return data != null;
      },
    );
  }

  Stream<CommunityChallenge?> getChallengeStream(String challengeId) {
    return _pollStream<CommunityChallenge?>(
      cacheKey: 'chall|$challengeId',
      defaultValue: null,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('challenges').select()
            .eq('id', challengeId)
            .maybeSingle();
        return data == null ? null : CommunityChallenge.fromSupabase(data);
      },
    );
  }

  Stream<List<Map<String, dynamic>>> getChallengeLeaderboard(String challengeId) {
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'clb|$challengeId',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        final list = await _sb.from('challenge_votes').select()
            .eq('challenge_id', challengeId);
        final Map<String, Map<String, dynamic>> counts = {};
        for (final v in list) {
          final pid = v['post_id'] as String;
          if (!counts.containsKey(pid)) {
            counts[pid] = {'postId': pid, 'authorUid': v['author_uid'], 'authorName': v['author_name'], 'count': 0};
          }
          counts[pid]!['count'] = (counts[pid]!['count'] as int) + 1;
        }
        final result = counts.values.toList();
        result.sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));
        return result;
      },
    );
  }

  Future<void> voteForPost({
    required String challengeId, required String postId,
    required String authorUid, required String authorName,
  }) async {
    final uid = currentUid;
    if (uid == null) throw Exception('Not authenticated');

    // 1. Prevent self-voting
    if (uid == authorUid) {
      throw Exception('Self-voting is not allowed');
    }

    final existing = await _sb.from('challenge_votes').select()
        .eq('challenge_id', challengeId).eq('voter_uid', uid).maybeSingle();
    
    if (existing != null) {
      if (existing['post_id'] == postId) {
        // Toggle off
        await _sb.from('challenge_votes').delete().eq('id', existing['id']);
      } else {
        // Change vote
        await _sb.from('challenge_votes').update({
          'post_id': postId, 'author_uid': authorUid, 'author_name': authorName,
        }).eq('id', existing['id']);
        
        // Notify new author
        await createNotification(
          recipientUid: authorUid,
          type: 'vote',
          senderName: _cache['user|$uid']?.name ?? 'Someone',
          targetId: postId,
          content: 'voted for your challenge entry!',
        );
      }
    } else {
      // New vote
      await _sb.from('challenge_votes').insert({
        'challenge_id': challengeId, 'post_id': postId, 'voter_uid': uid,
        'author_uid': authorUid, 'author_name': authorName,
      });

      // Notify author
      await createNotification(
        recipientUid: authorUid,
        type: 'vote',
        senderName: _cache['user|$uid']?.name ?? 'Someone',
        targetId: postId,
        content: 'voted for your challenge entry!',
      );
    }
  }

  Future<void> createNotification({
    required String recipientUid,
    required String type,
    required String senderName,
    String? targetId,
    String? content,
  }) async {
    final uid = currentUid;
    if (uid == null || uid == recipientUid) return;
    try {
      await _sb.from('notifications').insert({
        'recipient_uid': recipientUid,
        'sender_uid': uid,
        'sender_name': senderName,
        'type': type,
        'target_id': targetId,
        'content': content,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (e) {
      print('SupabaseService.createNotification error: $e');
    }
  }

  Future<void> sendDailyLeaderboardNotification(String challengeId) async {
    print('sendDailyLeaderboardNotification: Implement via Edge Functions');
  }

  Future<void> sendCountdownNotification(String challengeId, String timeRemaining) async {
    print('sendCountdownNotification: Implement via Edge Functions');
  }

  Future<void> startLiveRoom(LiveRoomModel room) async {
    await _sb.from('live_rooms').insert(room.toSupabase());
    // Notify the host's followers that they are live — capped at 100.
    unawaited(_fanOutLiveRoomToFollowers(room.hostUid, room.id, room.title));
  }

  /// Persists a scheduled room. Unlike [startLiveRoom] no "I'm live"
  /// notifications fan out — the room only appears as Upcoming in All
  /// Rooms until the host actually goes live at the scheduled time.
  Future<void> createScheduledRoom(LiveRoomModel room) async {
    await _sb.from('live_rooms').insert(room.toSupabase());
  }

  /// A scheduled room (or a room the host ended) is revived: flip it live
  /// and clear its schedule marker so it never falls back to "Upcoming"
  /// after the session has actually started.
  Future<void> goLiveFromSchedule(String roomId) async {
    await _sb
        .from('live_rooms')
        .update({'is_live': true, 'scheduled_at': null})
        .eq('id', roomId);
    final cached = _cache['lr|$roomId'];
    if (cached is LiveRoomModel) {
      _patchLiveRoomCache(cached.copyWith(
        isLive: true,
        clearScheduledAt: true,
      ));
    }
  }

  Future<void> _fanOutLiveRoomToFollowers(
      String hostUid, String roomId, String roomTitle) async {
    try {
      final rows = await _sb
          .from('follows')
          .select('follower_uid')
          .eq('following_uid', hostUid)
          .limit(100);
      if (rows.isEmpty) return;

      final hostProfile = await getUserProfile(hostUid);
      final hostName = hostProfile?.name ?? 'Someone';
      final hostImage = hostProfile?.profileImageUrl;
      final now = DateTime.now().toUtc().toIso8601String();

      final notifications = rows
          .map((r) => r['follower_uid'] as String?)
          .whereType<String>()
          .where((uid) => uid != hostUid)
          .map((uid) => {
                'recipient_uid': uid,
                'sender_uid': hostUid,
                'sender_name': hostName,
                'sender_image': hostImage,
                'type': 'live_room',
                'target_id': roomId,
                'content': roomTitle,
                'created_at': now,
              })
          .toList();

      if (notifications.isEmpty) return;
      await _sb.from('notifications').insert(notifications);

      // Push notification to each follower's device.
      for (final n in notifications) {
        _dispatchPushNotification(
          recipientUid: n['recipient_uid'] as String,
          senderName: hostName,
          type: 'live_room',
          targetId: roomId,
          content: roomTitle,
          senderUid: hostUid,
        );
      }
    } catch (e) {
      print('SupabaseService._fanOutLiveRoomToFollowers: $e');
    }
  }

  /// Single-room state stream backed by Supabase Realtime instead of polling.
  ///
  /// This was previously a 400ms poll loop — by far the biggest egress source
  /// in the app. Realtime is push-based: zero traffic when the row hasn't
  /// changed, sub-100ms latency when it does. One channel per active room
  /// regardless of how many StreamBuilders subscribe.
  Stream<LiveRoomModel?> getLiveRoomStream(String roomId) {
    final cacheKey = 'lr|$roomId';
    final controller = StreamController<LiveRoomModel?>.broadcast();

    void emit(LiveRoomModel? value) {
      if (cacheKey.isNotEmpty) _cache[cacheKey] = value;
      _notifyPollStreams(cacheKey, value);
      if (!controller.isClosed) controller.add(value);
    }

    controller.onListen = () {
      _activePolls.putIfAbsent(cacheKey, () => []).add(controller);

      // 1) Emit cached value instantly so the UI never flashes empty.
      final cached = _cache[cacheKey];
      if (cached is LiveRoomModel) {
        controller.add(cached);
      } else {
        controller.add(null);
      }

      // 2) One-shot fetch on subscribe to seed/refresh.
      _sb.from('live_rooms').select().eq('id', roomId).maybeSingle().then((data) {
        if (controller.isClosed) return;
        final fresh = data == null ? null : LiveRoomModel.fromSupabase(data);
        emit(fresh);
      }).catchError((e) {
        if (kDebugMode) print('getLiveRoomStream seed: $e');
      });

      // 3) Subscribe to Realtime changes — only ONE channel per room.
      if (!_realtimeChannels.containsKey(roomId)) {
        final channel = _sb.channel('lr_$roomId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'live_rooms',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'id',
              value: roomId,
            ),
            callback: (payload) {
              if (payload.eventType == PostgresChangeEvent.delete) {
                emit(null);
                return;
              }
              final newRecord = payload.newRecord;
              emit(LiveRoomModel.fromSupabase(newRecord));
            },
          )
          ..subscribe();
        _realtimeChannels[roomId] = channel;
      }
    };

    controller.onCancel = () {
      _activePolls[cacheKey]?.remove(controller);
      final remaining = _activePolls[cacheKey]?.length ?? 0;
      if (remaining == 0) {
        _activePolls.remove(cacheKey);
        // Last subscriber gone — tear down the Realtime channel for this room.
        final channel = _realtimeChannels.remove(roomId);
        if (channel != null) {
          _sb.removeChannel(channel);
        }
      }
      controller.close();
    };

    return controller.stream;
  }

  Future<Map<String, dynamic>?> getLiveRoom(String roomId) async {
    try {
      return await _sb.from('live_rooms').select().eq('id', roomId).maybeSingle();
    } catch (e) {
      print('SupabaseService.getLiveRoom: $e');
      return null;
    }
  }

  /// Returns the latest cached LiveRoomModel without hitting the network.
  /// Used when callers need a snapshot of the room (e.g. host UID) at the
  /// moment of an action without waiting on a fetch.
  LiveRoomModel? getCachedLiveRoom(String roomId) {
    final c = _cache['lr|$roomId'];
    return c is LiveRoomModel ? c : null;
  }

  /// Permanently removes a live room from the DB. Used by:
  ///   * the room host to delete their own room
  ///   * an app admin moderating any room
  /// Optionally notifies the host with [hostNotice] and the moderation reason.
  Future<void> deleteLiveRoomPermanently(String roomId, {
    String? hostUid,
    String? hostNotice,
  }) async {
    // Optimistic local cache + Realtime channel teardown so any open subscriber
    // gets `null` immediately and routes back to the feed.
    _patchLiveRoomCache(_buildEndedSentinel(roomId));
    final channel = _realtimeChannels.remove(roomId);
    if (channel != null) {
      try {
        await _sb.removeChannel(channel);
      } catch (_) {}
    }
    try {
      await _sb.from('live_rooms').delete().eq('id', roomId);
    } catch (e) {
      print('deleteLiveRoomPermanently DB: $e');
    }
    _cache.remove('lr|$roomId');
    if (hostUid != null && hostNotice != null && hostNotice.isNotEmpty) {
      await sendAdminNotification(recipientUid: hostUid, message: hostNotice);
    }
  }

  LiveRoomModel _buildEndedSentinel(String roomId) {
    return LiveRoomModel(
      id: roomId,
      title: '',
      hostUid: '',
      hostName: '',
      participants: const [],
      pendingRequests: const [],
      roles: const {},
      createdAt: DateTime.now(),
      isLive: false,
    );
  }

  Stream<List<LiveRoomModel>> getMyLiveRoomsStream() {
    final uid = currentUid;
    if (uid == null) return Stream.value([]);
    return _pollStream<List<LiveRoomModel>>(
      cacheKey: 'myrooms|$uid',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        final data = await _sb.from('live_rooms').select()
            .eq('host_uid', uid)
            .order('created_at', ascending: false);
        return data.map((e) => LiveRoomModel.fromSupabase(e)).toList();
      },
    );
  }

  Stream<List<LiveRoomModel>> getAllRoomsStream() {
    return _pollStream<List<LiveRoomModel>>(
      cacheKey: 'allrooms',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        final data = await _sb.from('live_rooms').select()
            .order('created_at', ascending: false);
        return data.map((e) => LiveRoomModel.fromSupabase(e)).toList();
      },
    );
  }

  Stream<List<LiveRoomModel>> getAllLiveRoomsStream() {
    return _pollStream<List<LiveRoomModel>>(
      cacheKey: 'liverms',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('live_rooms').select()
            .eq('is_live', true)
            .order('created_at', ascending: false);
        return data.map((e) => LiveRoomModel.fromSupabase(e)).toList();
      },
    );
  }

  Future<void> updateRoomLiveStatus(String roomId, bool isLive) async {
    await _sb.from('live_rooms').update({'is_live': isLive}).eq('id', roomId);
  }

  Future<void> endLiveRoom(String roomId) async {
    final cached = _cache['lr|$roomId'];
    if (cached is LiveRoomModel) {
      _patchLiveRoomCache(cached.copyWith(
        isLive: false,
        participants: const [],
        pendingRequests: const [],
      ));
    }
    await _sb.from('live_rooms').update({
      'is_live': false,
      'participants': [],
      'pending_requests': [],
    }).eq('id', roomId);
  }

  Future<void> adminJoinRoom(String roomId) async {
    final uid = currentUid;
    if (uid == null) return;
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final participants = List<String>.from(room['participants'] ?? []);
    if (!participants.contains(uid)) participants.add(uid);
    final roles = Map<String, dynamic>.from(room['roles'] ?? {});
    roles[uid] = 'admin';
    // Revision 5 — visibility fix: keep the room's CURRENT live flag. An
    // admin joining a SCHEDULED (not yet live) room must never force-start
    // it — only the host's explicit go-live flips a scheduled room live.
    await _sb.from('live_rooms').update({
      'participants': participants,
      'roles': roles,
      'is_live': room['is_live'] == true,
    }).eq('id', roomId);
  }

  Future<void> acceptRoomInvitation(String roomId) async {
    final uid = currentUid;
    if (uid == null) return;
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final participants = List<String>.from(room['participants'] ?? []);
    if (!participants.contains(uid)) participants.add(uid);
    final invited = List<String>.from(room['invited_followers'] ?? []);
    invited.remove(uid);
    await _sb.from('live_rooms').update({'participants': participants, 'invited_followers': invited}).eq('id', roomId);
  }

  Future<void> requestToJoinRoom(String roomId) async {
    final uid = currentUid;
    if (uid == null) return;
    
    // Optimistic UI update
    final key = 'lr|$roomId';
    final cached = _cache[key];
    if (cached is LiveRoomModel) {
      if (!cached.pendingRequests.contains(uid)) {
        final updated = cached.copyWith(
          pendingRequests: [...cached.pendingRequests, uid],
        );
        _cache[key] = updated;
        _notifyPollStreams(key, updated);
      }
    }

    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final pending = List<String>.from(room['pending_requests'] ?? []);
      if (!pending.contains(uid)) {
        pending.add(uid);
        await _sb.from('live_rooms').update({'pending_requests': pending}).eq('id', roomId);
      }
      // Notify host — both in-app and push
      final hostUid = room['host_uid'] as String?;
      if (hostUid != null && hostUid.isNotEmpty && hostUid != uid) {
        unawaited(triggerNotification(
          recipientUid: hostUid,
          type: 'live_room_join_request',
          targetId: roomId,
          content: room['title'] as String? ?? 'Live Room',
        ));
      }
    } catch (e) {
      print('SupabaseService.requestToJoinRoom: $e');
    }
  }

  Future<void> requestToSpeak(String roomId) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final roles = Map<String, dynamic>.from(room['roles'] ?? {});
      roles[uid] = 'request_to_speak';
      await _sb.from('live_rooms').update({'roles': roles}).eq('id', roomId);
      _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'roles': roles}));
      // Notify host — both in-app and push
      final hostUid = room['host_uid'] as String?;
      if (hostUid != null && hostUid.isNotEmpty && hostUid != uid) {
        unawaited(triggerNotification(
          recipientUid: hostUid,
          type: 'live_room_speak_request',
          targetId: roomId,
          content: room['title'] as String? ?? 'Live Room',
        ));
      }
    } catch (e) {
      print('SupabaseService.requestToSpeak: $e');
    }
  }

  Future<void> acceptSpeakRequest(String roomId, String targetUid) async {
    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final roles = Map<String, dynamic>.from(room['roles'] ?? {});
      roles[targetUid] = 'speaker';
      await _sb.from('live_rooms').update({'roles': roles}).eq('id', roomId);
      _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'roles': roles}));
      // Notify the approved speaker — both in-app and push
      unawaited(triggerNotification(
        recipientUid: targetUid,
        type: 'live_room_accepted',
        targetId: roomId,
        content: room['title'] as String? ?? 'Live Room',
      ));
    } catch (e) {
      print('SupabaseService.acceptSpeakRequest: $e');
    }
  }

  /// Removes a pending speak request without muting the user.
  /// User stays as a listener and can re-request later.
  Future<void> rejectSpeakRequest(String roomId, String targetUid) async {
    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final roles = Map<String, dynamic>.from(room['roles'] ?? {});
      if (roles[targetUid] == 'request_to_speak') {
        roles[targetUid] = 'listener';
      }
      await _sb.from('live_rooms').update({'roles': roles}).eq('id', roomId);
      _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'roles': roles}));
    } catch (e) {
      print('SupabaseService.rejectSpeakRequest: $e');
    }
  }

  Future<void> leaveRoom(String roomId) async {
    final uid = currentUid;
    if (uid == null) return;
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    // Remove from participants AND clear role so the user has to request again on rejoin.
    final participants = List<String>.from(room['participants'] ?? []);
    participants.remove(uid);
    final roles = Map<String, dynamic>.from(room['roles'] ?? {});
    roles.remove(uid);
    final pending = List<String>.from(room['pending_requests'] ?? []);
    pending.remove(uid);
    await _sb.from('live_rooms').update({
      'participants': participants,
      'roles': roles,
      'pending_requests': pending,
    }).eq('id', roomId);
    _patchLiveRoomCache(LiveRoomModel.fromSupabase({
      ...room,
      'participants': participants,
      'roles': roles,
      'pending_requests': pending,
    }));
  }

  Future<void> kickFromRoom(String roomId, String targetUid) async {
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final participants = List<String>.from(room['participants'] ?? []);
    participants.remove(targetUid);
    final roles = Map<String, dynamic>.from(room['roles'] ?? {});
    roles.remove(targetUid);
    await _sb.from('live_rooms').update({'participants': participants, 'roles': roles}).eq('id', roomId);
    _patchLiveRoomCache(LiveRoomModel.fromSupabase({
      ...room,
      'participants': participants,
      'roles': roles,
    }));
  }

  Future<void> promoteToCoHost(String roomId, String targetUid) async {
    await _sb.from('live_rooms').update({'co_host_uid': targetUid}).eq('id', roomId);
    final cached = _cache['lr|$roomId'];
    if (cached is LiveRoomModel) {
      _patchLiveRoomCache(cached.copyWith(coHostUid: targetUid));
    }
  }

  // Seats are limited by the Zego layout (11 total: 1 host + 1 admin + 9 speakers).
  // Participants (audience) are unlimited — seat allocation is handled by Zego.
  static const int kRoomSeatCap = 11;

  Future<void> acceptJoinRequest(String roomId, String targetUid) async {
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final participants = List<String>.from(room['participants'] ?? []);
    if (!participants.contains(targetUid)) {
      participants.add(targetUid);
    }
    final pending = List<String>.from(room['pending_requests'] ?? []);
    pending.remove(targetUid);
    final roles = Map<String, dynamic>.from(room['roles'] ?? {});
    // User joins as listener — they must request the mic and be approved before speaking.
    roles[targetUid] = 'listener';
    await _sb.from('live_rooms').update({
      'participants': participants,
      'pending_requests': pending,
      'roles': roles,
      'is_live': true,
    }).eq('id', roomId);
    _patchLiveRoomCache(LiveRoomModel.fromSupabase({
      ...room,
      'participants': participants,
      'pending_requests': pending,
      'roles': roles,
      'is_live': true,
    }));
    // Notify the accepted user — both in-app and push
    unawaited(triggerNotification(
      recipientUid: targetUid,
      type: 'live_room_accepted',
      targetId: roomId,
      content: room['title'] as String? ?? 'Live Room',
    ));
  }

  Future<void> muteRoomMember(String roomId, String targetUid) async {
    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final roles = Map<String, dynamic>.from(room['roles'] ?? {});
      // Set to 'muted' — distinct from 'listener' so the UI can show the muted
      // state and the user must request to speak again to be re-approved.
      roles[targetUid] = 'muted';
      await _sb.from('live_rooms').update({'roles': roles}).eq('id', roomId);
      _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'roles': roles}));
    } catch (e) {
      print('SupabaseService.muteRoomMember: $e');
    }
  }

  Future<void> unmuteRoomMember(String roomId, String targetUid) async {
    try {
      final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
      final roles = Map<String, dynamic>.from(room['roles'] ?? {});
      roles[targetUid] = 'speaker';
      await _sb.from('live_rooms').update({'roles': roles}).eq('id', roomId);
      _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'roles': roles}));
    } catch (e) {
      print('SupabaseService.unmuteRoomMember: $e');
    }
  }

  Future<void> rejectJoinRequest(String roomId, String targetUid) async {
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final pending = List<String>.from(room['pending_requests'] ?? []);
    pending.remove(targetUid);
    await _sb.from('live_rooms').update({'pending_requests': pending}).eq('id', roomId);
    _patchLiveRoomCache(LiveRoomModel.fromSupabase({...room, 'pending_requests': pending}));
  }

  // ══ Shabdika 3.0 revision 5 — authoritative seat ledger ══════════════════
  // Seat state used to live ONLY in Zego room attributes, and a client whose
  // attribute snapshot was still loading could happily `take()` a seat that
  // was already occupied remotely — two users on one seat, voice disruption.
  // The ledger is the single source of truth for WHICH seat to take; the
  // Zego take stays as the actual seat mechanism.
  //
  // claimSeat returns the seat index assigned to the current user, or -1
  // when every seat in the range is occupied. It is idempotent — a user who
  // already holds a seat gets that same seat back (rejoins never steal).

  /// Claims the first free seat in [from, to] for the current user.
  /// Returns -1 when the range is full (never overwrites an occupied seat).
  Future<int> claimVoiceRoomSeat(String roomId, {required int from, required int to}) async {
    try {
      final res = await _sb.rpc('voice_room_claim_seat', params: {
        'p_room_id': roomId,
        'p_from_index': from,
        'p_to_index': to,
      });
      final idx = res is num ? res.toInt() : int.tryParse('$res') ?? -1;
      return idx;
    } catch (e) {
      print('SupabaseService.claimVoiceRoomSeat: $e');
      return -1;
    }
  }

  /// Releases the current user's seat claim (leave / kick / dispose).
  Future<void> releaseVoiceRoomSeat(String roomId) async {
    try {
      await _sb.rpc('voice_room_release_seat', params: {'p_room_id': roomId});
    } catch (e) {
      print('SupabaseService.releaseVoiceRoomSeat: $e');
    }
  }

  /// Releases every seat claim in a room (host End Room / admin cleanup).
  Future<void> releaseAllVoiceRoomSeats(String roomId) async {
    try {
      await _sb.rpc('voice_room_release_all', params: {'p_room_id': roomId});
    } catch (e) {
      print('SupabaseService.releaseAllVoiceRoomSeats: $e');
    }
  }

  // ══ Shabdika 3.0 revision 5 — pinned room comments ═══════════════════════
  // Hosts/co-hosts/admins pin one live-room chat comment; every member of
  // the room sees it realtime via the voice_room_pinned_comments table.

  /// Pin a chat comment for the whole room (server checks moderation rights).
  Future<bool> pinVoiceRoomComment({
    required String roomId,
    required String messageId,
    required String senderUid,
    required String senderName,
    String? senderImage,
    required String message,
  }) async {
    try {
      await _sb.rpc('voice_room_pin_comment', params: {
        'p_room_id': roomId,
        'p_message_id': messageId,
        'p_sender_uid': senderUid,
        'p_sender_name': senderName,
        'p_sender_image': senderImage,
        'p_message': message,
      });
      return true;
    } catch (e) {
      print('SupabaseService.pinVoiceRoomComment: $e');
      return false;
    }
  }

  /// Remove the room's pinned comment (server checks moderation rights).
  Future<bool> unpinVoiceRoomComment(String roomId) async {
    try {
      await _sb.rpc('voice_room_unpin_comment', params: {'p_room_id': roomId});
      return true;
    } catch (e) {
      print('SupabaseService.unpinVoiceRoomComment: $e');
      return false;
    }
  }

  /// One pinned comment for a room (null when nothing is pinned).
  Future<Map<String, dynamic>?> getPinnedVoiceRoomComment(String roomId) async {
    try {
      final rows = await _sb
          .from('voice_room_pinned_comments')
          .select()
          .eq('room_id', roomId)
          .limit(1);
      final list = rows as List;
      if (list.isEmpty) return null;
      return Map<String, dynamic>.from(list.first);
    } catch (e) {
      print('SupabaseService.getPinnedVoiceRoomComment: $e');
      return null;
    }
  }

  /// Realtime feed of the room's pinned comment (INSERT = pinned, DELETE =
  /// unpinned). One channel per room — unsubscribe on room exit.
  RealtimeChannel subscribeVoiceRoomPins({
    required String roomId,
    required void Function(Map<String, dynamic>? pin) onPinChanged,
  }) {
    final ch = _sb
        .channel('vrpins_$roomId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'voice_room_pinned_comments',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'room_id',
            value: roomId,
          ),
          callback: (payload) {
            try {
              onPinChanged(Map<String, dynamic>.from(payload.newRecord));
            } catch (e) {
              print('subscribeVoiceRoomPins insert: $e');
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.delete,
          schema: 'public',
          table: 'voice_room_pinned_comments',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'room_id',
            value: roomId,
          ),
          callback: (_) {
            onPinChanged(null);
          },
        )
      ..subscribe();
    return ch;
  }

  /// Updates the single-room cache and notifies any active streams so the UI
  /// reflects the new state instantly without waiting for the next poll.
  void _patchLiveRoomCache(LiveRoomModel updated) {
    final key = 'lr|${updated.id}';
    _cache[key] = updated;
    _notifyPollStreams(key, updated);
    // Also patch any lists that contain this room
    for (final listKey in ['allrooms', 'liverms']) {
      final list = _cache[listKey];
      if (list is List<LiveRoomModel>) {
        final patched = list.map((r) => r.id == updated.id ? updated : r).toList();
        _cache[listKey] = patched;
        _notifyPollStreams(listKey, patched);
      }
    }
  }

  Future<void> inviteFollower(String roomId, String targetUid) async {
    await inviteUserToRoom(roomId, targetUid);
  }

  Future<void> inviteUserToRoom(String roomId, String targetUid) async {
    final room = await _sb.from('live_rooms').select().eq('id', roomId).single();
    final invited = List<String>.from(room['invited_followers'] ?? []);
    if (!invited.contains(targetUid)) {
      invited.add(targetUid);
      await _sb.from('live_rooms').update({'invited_followers': invited}).eq('id', roomId);
      // In-app + push notification to the invited user.
      await triggerNotification(
        recipientUid: targetUid,
        type: 'room_invite',
        targetId: roomId,
        content: room['title'] as String? ?? 'Live Room',
      );
    }
  }

  Future<List<UserModel>> getInvitableUsers() async {
    final uid = currentUid;
    if (uid == null) return [];
    try {
      final data = await _sb.from('users').select().neq('uid', uid).limit(20);
      return data.map((e) => UserModel.fromSupabase(e)).toList();
    } catch (e) {
      print('SupabaseService.getInvitableUsers: $e');
      return [];
    }
  }

  /// Eagerly fetches posts and pre-warms all feed category caches so the
  /// home feed renders instantly on first paint.  Call at app startup.
  Future<void> warmCache() async {
    try {
      final data = await _sb.from('posts').select()
          .order('created_at', ascending: false).limit(50);
      final published = data.map((m) => PostModel.fromSupabase(m))
          .where((p) => p.status == 'published' && !p.isDeleted)
          .toList();
      for (final cat in ['For You', 'Poetry & Ghazal', 'Story', 'Audio']) {
        _cache['posts|$cat|'] = _applyFeedFilter(published, category: cat);
      }
      _cache['posts||'] = _applyFeedFilter(published);
    } catch (_) {}
  }

  // Alias for getUserProfile — used by screens that call getUser()
  Future<UserModel?> getUser(String uid) => getUserProfile(uid);

  /// Called after Google (or any OAuth) sign-in.
  /// Ensures the in-memory profile is resolved by email — no UID changes,
  /// no deletes — so existing FK references (posts, follows, etc.) stay intact.
  Future<void> linkProfileByEmail() async {
    await AuthService.instance.loadProfile();
  }

  Future<void> reportPost({
    required String postId,
    required String reportedUid,
    required String reason,
  }) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('post_reports').insert({
        'post_id': postId,
        'reporter_uid': uid,
        'author_uid': reportedUid,
        'reason': reason,
        'status': 'pending',
      });
      // Increment the reported author's report_count
      try {
        final row = await _sb.from('users').select('report_count').eq('uid', reportedUid).maybeSingle();
        final current = (row?['report_count'] as int?) ?? 0;
        await _sb.from('users').update({'report_count': current + 1}).eq('uid', reportedUid);
        _refreshUserInStreams(reportedUid);
      } catch (_) {}
    } catch (e) {
      print('SupabaseService.reportPost: $e');
    }
  }

  Stream<CommunityChallenge?> getActiveChallengeStream() {
    return _pollStream<CommunityChallenge?>(
      cacheKey: 'activec',
      defaultValue: null,
      interval: const Duration(seconds: 30),
      fetch: () async {
        final list = await _sb.from('challenges').select().limit(50);
        final active = list.where((m) {
          final status = m['status'];
          final isActive = m['is_active'];
          return status == 'active' || (status == null && isActive == true);
        }).toList();
        return active.isEmpty ? null : CommunityChallenge.fromSupabase(active.first);
      },
    );
  }

  Stream<List<Map<String, dynamic>>> getPublicChallengesStream() {
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'pubchalls',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('challenges').select()
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(data);
      },
    );
  }

  Stream<List<UserModel>> getTopVoicesStream() {
    return _pollStream<List<UserModel>>(
      cacheKey: 'topv',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('users').select()
            .order('followers_count', ascending: false)
            .limit(20);
        return data.map((e) => UserModel.fromSupabase(e)).toList();
      },
    );
  }

  Future<bool> checkEmailExists(String email) async {
    try {
      final data = await _sb.from('users').select('uid').eq('email', email).maybeSingle();
      return data != null;
    } catch (e) {
      print('SupabaseService.checkEmailExists: $e');
      return false;
    }
  }

  // ── Admin: all published posts for evergreen selection ─────────────────────
  Stream<List<PostModel>> getAllPostsForAdminStream() {
    return _pollStream<List<PostModel>>(
      cacheKey: 'admin_all_posts',
      defaultValue: [],
      interval: const Duration(seconds: 60),
      fetch: () async {
        final data = await _sb.from('posts').select()
            .eq('status', 'published')
            .eq('is_public', true)
            .order('created_at', ascending: false)
            .limit(300);
        return data.map((m) => PostModel.fromSupabase(m)).toList();
      },
    );
  }

  // ── Announcements ──────────────────────────────────────────────────────────
  Stream<List<Map<String, dynamic>>> getAnnouncementsStream() {
    return _pollStream<List<Map<String, dynamic>>>(
      cacheKey: 'announcements',
      defaultValue: [],
      interval: const Duration(seconds: 30),
      fetch: () async {
        final data = await _sb.from('announcements').select()
            .order('created_at', ascending: false);
        return List<Map<String, dynamic>>.from(data);
      },
    );
  }

  Future<void> createAnnouncement({
    required String? title,
    required String? body,
    required String? imageUrl,
    required String type,
    required List<String> triggerModes,
    int? customIntervalMinutes,
  }) async {
    Map<String, dynamic>? row;
    try {
      final res = await _sb.rpc('admin_create_announcement', params: {
        'ann_title': title,
        'ann_body': body,
        'ann_image_url': imageUrl,
        'ann_type': type,
        'ann_trigger_modes': triggerModes,
        'ann_custom_interval': customIntervalMinutes,
      }).timeout(const Duration(seconds: 10));
      
      if (res is List && res.isNotEmpty) {
        row = Map<String, dynamic>.from(res.first);
      } else if (res is Map) {
        row = Map<String, dynamic>.from(res);
      }
    } catch (e) {
      print('admin_create_announcement RPC failed, falling back: $e');
      final fallback = await _sb.from('announcements').insert({
        'title': title,
        'body': body,
        'image_url': imageUrl,
        'type': type,
        'trigger_modes': triggerModes,
        'custom_interval_minutes': customIntervalMinutes,
        'is_active': true,
      }).select().single();
      row = Map<String, dynamic>.from(fallback);
    }

    if (row != null) {
      newAnnouncementNotifier.value = row;
    }

    try {
      final fresh = await _sb.from('announcements').select().order('created_at', ascending: false);
      final list = List<Map<String, dynamic>>.from(fresh);
      _cache['announcements'] = list;
      _notifyPollStreams('announcements', list);
    } catch (e) {
      print('SupabaseService.createAnnouncement fetch error: $e');
      // If we have the row from the RPC/Insert, add it to cache manually as a fallback
      if (row != null) {
        final list = List<Map<String, dynamic>>.from(_cache['announcements'] ?? []);
        list.insert(0, row);
        _cache['announcements'] = list;
        _notifyPollStreams('announcements', list);
      }
    }
  }

  Future<void> toggleAnnouncementActive(String id, bool isActive) async {
    await _sb.from('announcements').update({'is_active': isActive}).eq('id', id);
    final fresh = await _sb.from('announcements').select().order('created_at', ascending: false);
    final list = List<Map<String, dynamic>>.from(fresh);
    _cache['announcements'] = list;
    _notifyPollStreams('announcements', list);
  }

  Future<void> deleteAnnouncement(String id) async {
    await _sb.from('announcements').delete().eq('id', id);
    final fresh = await _sb.from('announcements').select().order('created_at', ascending: false);
    final list = List<Map<String, dynamic>>.from(fresh);
    _cache['announcements'] = list;
    _notifyPollStreams('announcements', list);
  }

  Future<Map<String, dynamic>?> getLatestActiveAnnouncement() async {
    try {
      final data = await _sb.from('announcements').select()
          .eq('is_active', true)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      return data;
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getTopUsers({
    required DateTime start,
    required DateTime end,
    String metric = 'posts',
    int limit = 20,
  }) async {
    try {
      final result = await _sb.rpc('get_top_users', params: {
        'p_start_date': start.toUtc().toIso8601String(),
        'p_end_date': end.toUtc().toIso8601String(),
        'p_metric': metric,
        'p_limit': limit,
      });
      return List<Map<String, dynamic>>.from(result as List);
    } catch (e) {
      debugPrint('SupabaseService.getTopUsers: $e');
      return [];
    }
  }

  // =========================================================================
  // Task 58 — Social features v2
  // =========================================================================

  // ---- 1. PIN POSTS (max 3, arrangeable) ----------------------------------

  /// Pinned posts of a profile, in the owner-chosen order.
  /// [onlyPublic] strips private posts when someone else views the profile.
  Future<List<PostModel>> getUserPinnedPosts(String uid, {bool onlyPublic = false}) async {
    try {
      // NOTE (postgrest 2.7.0): filters must come BEFORE .order()/.limit() —
      // after those the builder is a PostgrestTransformBuilder without .eq.
      var q = _sb.from('posts').select().eq('author_uid', uid)
          .not('pinned_at', 'is', null)
          .eq('is_deleted', false);
      if (onlyPublic) q = q.eq('is_public', true);
      final data = await q.order('pin_order', ascending: true).limit(3);
      return data.map((m) => PostModel.fromSupabase(m)).toList();
    } catch (e) {
      debugPrint('SupabaseService.getUserPinnedPosts: $e');
      return [];
    }
  }

  /// Pin/unpin toggle. Returns (ok, pinned, error?).
  /// Task 66 — on success the local caches are patched so the pinned badge,
  /// the 3-dots "Unpin" label and the pinned-first grid ALL update instantly.
  Future<(bool ok, bool pinned, String? error)> togglePinPost(String postId) async {
    try {
      final res = await _sb.rpc('toggle_pin_post', params: {'p_post_id': postId});
      final map = Map<String, dynamic>.from(res as Map);
      final ok = map['ok'] == true;
      final pinned = map['pinned'] == true;
      if (ok) {
        _applyLocalPinState(postId, pinned);
        pinnedChangedNotifier.value++;
      }
      return (ok, pinned, map['error'] as String?);
    } catch (e) {
      debugPrint('SupabaseService.togglePinPost: $e');
      return (false, false, 'Could not update pin. Try again.');
    }
  }

  /// Task 66 — instantly reflect a pin-state change in every cached posts
  /// stream (profile grids + single-post detail) without waiting for the
  /// next poll. The pinned timestamp is cosmetic here; the server remains
  /// the source of truth on the next fetch.
  void _applyLocalPinState(String postId, bool pinned) {
    _cache.forEach((key, value) {
      List<PostModel>? patched;
      if (key.startsWith('uposts|') && value is List<PostModel>) {
        final updated = value.map((p) => _patchPin(p, postId, pinned)).toList();
        if (!identical(updated, value)) patched = updated;
      } else if (key.startsWith('post|') && value is PostModel) {
        final updated = _patchPin(value, postId, pinned);
        if (updated != value) {
          _cache[key] = updated;
          _notifyPollStreams(key, updated);
        }
        return;
      }
      if (patched != null) {
        _cache[key] = patched;
        _notifyPollStreams(key, patched);
      }
    });
  }

  PostModel _patchPin(PostModel p, String postId, bool pinned) {
    if (p.id != postId) return p;
    if (pinned) {
      return p.pinnedAt != null ? p : p.copyWith(pinnedAt: DateTime.now());
    }
    // copyWith cannot clear a nullable field — rebuild without pinned_at.
    if (p.pinnedAt == null) return p;
    return PostModel.fromSupabase(p.toSupabase());
  }

  /// Arranges the pinned posts (owner-chosen order). Returns error or null.
  Future<String?> reorderPinnedPosts(List<String> orderedIds) async {
    try {
      await _sb.rpc('reorder_pinned_posts', params: {'p_ordered_ids': orderedIds});
      return null;
    } catch (e) {
      debugPrint('SupabaseService.reorderPinnedPosts: $e');
      return 'Could not save the new order.';
    }
  }

  // ---- 14. MOOD WALLPAPERS (Task 66 — poetry / ghazal editor) --------------

  /// Mood categories the editor shows as filter chips. The admin can add
  /// wallpapers under any of these (or a new mood string).
  static const List<String> kWallpaperMoods = [
    'Love', 'Sad', 'Motivation', 'Night', 'Nature', 'Festive', 'Devotional', 'Royal',
  ];

  /// Active wallpapers for the editor (all moods, sorted).
  Future<List<Map<String, dynamic>>> getWallpapers() async {
    try {
      final data = await _sb.from('wallpapers').select()
          .eq('is_active', true)
          .order('sort', ascending: true)
          .order('created_at', ascending: false);
      return List<Map<String, dynamic>>.from(data);
    } catch (e) {
      debugPrint('SupabaseService.getWallpapers: $e');
      return [];
    }
  }

  /// Admin list — includes paused wallpapers.
  Future<List<Map<String, dynamic>>> getAllWallpapers() async {
    try {
      final data = await _sb.from('wallpapers').select()
          .order('mood', ascending: true)
          .order('sort', ascending: true)
          .order('created_at', ascending: false);
      return List<Map<String, dynamic>>.from(data);
    } catch (e) {
      debugPrint('SupabaseService.getAllWallpapers: $e');
      return [];
    }
  }

  /// Admin — upload an image and register it under [mood]. Returns error or null.
  Future<String?> addWallpaper({required String mood, required File file, String? title}) async {
    try {
      final path = 'wallpapers/${mood.toLowerCase().replaceAll(' ', '-')}/'
          'admin-${DateTime.now().millisecondsSinceEpoch}';
      final url = await uploadMedia(file: file, path: path, bucket: 'post_media');
      await _sb.from('wallpapers').insert({
        'mood': mood,
        'title': title,
        'image_url': url,
        'file_path': path,
        'is_active': true,
      });
      return null;
    } catch (e) {
      debugPrint('SupabaseService.addWallpaper: $e');
      return 'Could not save the wallpaper. Try again.';
    }
  }

  /// Admin — pause / resume a wallpaper (paused rows vanish from the editor).
  Future<String?> setWallpaperActive(String id, bool active) async {
    try {
      await _sb.from('wallpapers').update({'is_active': active}).eq('id', id);
      return null;
    } catch (e) {
      debugPrint('SupabaseService.setWallpaperActive: $e');
      return 'Could not update the wallpaper.';
    }
  }

  /// Admin — permanently remove a wallpaper (row + storage file).
  Future<String?> deleteWallpaper(String id, String? filePath) async {
    try {
      await _sb.from('wallpapers').delete().eq('id', id);
      if (filePath != null && filePath.isNotEmpty) {
        try {
          await _sb.storage.from('post_media').remove([filePath]);
        } catch (_) {/* row already gone — fine */}
      }
      return null;
    } catch (e) {
      debugPrint('SupabaseService.deleteWallpaper: $e');
      return 'Could not delete the wallpaper.';
    }
  }

  // ---- 6. PIN COMMENTS (max 3, post owner or comment author) --------------

  Future<(bool ok, bool pinned, String? error)> togglePinComment(String commentId) async {
    try {
      final res = await _sb.rpc('toggle_pin_comment', params: {'p_comment_id': commentId});
      final map = Map<String, dynamic>.from(res as Map);
      return (map['ok'] == true, map['pinned'] == true, map['error'] as String?);
    } catch (e) {
      debugPrint('SupabaseService.togglePinComment: $e');
      return (false, false, 'Could not update the comment pin.');
    }
  }

  // ---- 11. COMMENT MANAGEMENT (post owner deletes others' comments) -------

  /// Deletes a comment the current user did not write, but owns the post of.
  /// Also removes its replies (server-side) and fixes comments_count.
  Future<(bool ok, String? error)> deleteCommentAsOwner(String commentId) async {
    try {
      final res = await _sb.rpc('delete_comment_as_owner',
          params: {'p_comment_id': commentId});
      final map = Map<String, dynamic>.from(res as Map);
      return (map['ok'] == true, map['error'] as String?);
    } catch (e) {
      debugPrint('SupabaseService.deleteCommentAsOwner: $e');
      return (false, 'Could not delete the comment.');
    }
  }

  // ---- 4/5. LAST SEEN + ACTIVE NOW ----------------------------------------

  Timer? _lastSeenTimer;

  // ── Task 61 — JWT auto-heal ──────────────────────────────────────────────
  // After an app UPDATE (or a long background stretch) the restored access
  // token is frequently expired. Queries then fail with JWT errors and the
  // UI shows "Please sign in to continue" even though the refresh token is
  // perfectly valid. This helper force-refreshes a stale token; every
  // auth-sensitive surface calls it before (and once after) failing.
  Future<bool> _healingRefresh = Future.value(true);

  /// Returns true when a usable session exists afterwards. Cheap no-op while
  /// the token still has >60 s of life left. Concurrent callers share ONE
  /// refresh round-trip.
  Future<bool> ensureFreshSession() async {
    try {
      final s = _sb.auth.currentSession;
      if (s == null) return false;
      final exp = s.expiresAt; // seconds since epoch (nullable)
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (exp != null && exp - nowSec > 60) return true; // still fresh
      // Serialize concurrent heal attempts — one network refresh.
      final prev = _healingRefresh;
      late final Future<bool> mine;
      _healingRefresh = prev.then<bool>((_) async {
        try {
          await _sb.auth.refreshSession();
          return _sb.auth.currentSession != null;
        } catch (e) {
          debugPrint('ensureFreshSession refresh: $e');
          return false;
        }
      });
      mine = _healingRefresh;
      return await mine;
    } catch (e) {
      debugPrint('ensureFreshSession: $e');
      return false;
    }
  }

  /// One-shot heartbeat. Cheap indexed UPDATE on the caller's own row.
  Future<void> touchLastSeen() async {
    if (currentUid == null) return;
    try {
      await _sb.rpc('touch_last_seen');
    } catch (_) {}
  }

  /// Starts the 60 s presence heartbeat (idempotent).
  /// Call once at app start; also fire an immediate touch on app resume.
  void startLastSeenHeartbeat() {
    if (_lastSeenTimer != null) return;
    touchLastSeen();
    _lastSeenTimer = Timer.periodic(const Duration(seconds: 60), (_) => touchLastSeen());
  }

  void stopLastSeenHeartbeat() {
    _lastSeenTimer?.cancel();
    _lastSeenTimer = null;
  }

  /// Accurate last-seen for one user (DM headers refresh on this).
  Future<DateTime?> fetchLastSeen(String uid) async {
    try {
      final data = await _sb.from('users').select('last_seen_at').eq('uid', uid).maybeSingle();
      if (data == null || data['last_seen_at'] == null) return null;
      return TimeUtil.parseSupabaseTs(data['last_seen_at']);
    } catch (_) {
      return null;
    }
  }

  // ---- 7. FONT STYLE -------------------------------------------------------

  Future<void> updateAppFontStyle(String fontName) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.from('users').update({'app_font_style': fontName}).eq('uid', uid);
    } catch (e) {
      debugPrint('SupabaseService.updateAppFontStyle: $e');
    }
  }

  Future<String?> fetchAppFontStyle(String uid) async {
    try {
      final data = await _sb.from('users').select('app_font_style').eq('uid', uid).maybeSingle();
      final v = data?['app_font_style']?.toString();
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  // ---- 12. MUSIC LIBRARY (sounds) ------------------------------------------

  /// TikTok-style sound library feed. [kind] filters 'library' / 'original';
  /// null returns both. [search] filters by title substring (client-side).
  Stream<List<SoundModel>> getSoundsStream({String? kind, String? search, int limit = 200}) {
    return _pollStream<List<SoundModel>>(
      cacheKey: 'sounds|$kind|$search',
      defaultValue: const <SoundModel>[],
      interval: const Duration(seconds: 90),
      fetch: () async {
        // NOTE (postgrest 2.7.0): filters must come BEFORE .order()/.limit().
        var q = _sb.from('sounds').select().eq('is_active', true);
        if (kind != null) q = q.eq('kind', kind);
        final data = await q
            .order('uses_count', ascending: false)
            .order('created_at', ascending: false)
            .limit(limit);
        var sounds = data.map((m) => SoundModel.fromSupabase(m)).toList();
        if (search != null && search.trim().isNotEmpty) {
          final s = search.trim().toLowerCase();
          sounds = sounds
              .where((x) =>
                  x.title.toLowerCase().contains(s) ||
                  (x.authorName ?? '').toLowerCase().contains(s))
              .toList();
        }
        return sounds;
      },
    );
  }

  Future<SoundModel?> getSoundById(String soundId) async {
    try {
      final data = await _sb.from('sounds').select().eq('id', soundId).maybeSingle();
      if (data == null) return null;
      return SoundModel.fromSupabase(data);
    } catch (e) {
      debugPrint('SupabaseService.getSoundById: $e');
      return null;
    }
  }

  /// Public reels that use a given sound (the sound page feed).
  Stream<List<PostModel>> getReelsBySoundStream(String soundId, {int limit = 60}) {
    return _pollStream<List<PostModel>>(
      cacheKey: 'sound-reels|$soundId',
      defaultValue: const <PostModel>[],
      fetch: () async {
        final data = await _sb.from('posts').select()
            .eq('sound_id', soundId)
            .eq('status', 'published')
            .eq('is_deleted', false)
            .eq('is_public', true)
            .order('created_at', ascending: false)
            .limit(limit);
        return data.map((m) => PostModel.fromSupabase(m)).toList();
      },
    );
  }

  /// Registers a published reel's sound:
  ///  - [soundId] != null → attaches that library sound + bumps uses_count
  ///  - [soundId] == null → creates the reel's "original audio" sound
  Future<String?> claimReelSound(String postId, {String? soundId}) async {
    try {
      final res = await _sb.rpc('claim_reel_sound', params: {
        'p_post_id': postId,
        'p_sound_id': soundId,
      });
      final map = Map<String, dynamic>.from(res as Map);
      if (map['ok'] == true) return map['sound_id']?.toString();
      return null;
    } catch (e) {
      debugPrint('SupabaseService.claimReelSound: $e');
      return null;
    }
  }
}
