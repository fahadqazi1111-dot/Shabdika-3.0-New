// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — LIVE feature models (multi-host video live + recordings)
//
// Backed by the live_sessions / live_session_hosts / live_comments /
// live_invites tables (migration 20261209000001_shabdika_30_live.sql).
// ═══════════════════════════════════════════════════════════════════════════

class LiveConfig {
  final bool enabled;
  final int maxHosts;
  final int freeMaxHosts;
  final bool recordingGoldOnly;
  final int recordingInAppSeconds;
  final bool youtubeEnabled;

  const LiveConfig({
    required this.enabled,
    required this.maxHosts,
    this.freeMaxHosts = 2,
    this.recordingGoldOnly = true,
    required this.recordingInAppSeconds,
    required this.youtubeEnabled,
  });

  factory LiveConfig.fromMap(Map<String, dynamic> m) => LiveConfig(
        enabled: m['enabled'] == true,
        maxHosts: (m['max_hosts'] as num?)?.toInt() ?? 4,
        freeMaxHosts: (m['free_max_hosts'] as num?)?.toInt() ?? 2,
        recordingGoldOnly: m['recording_gold_only'] != false,
        recordingInAppSeconds: (m['recording_in_app_seconds'] as num?)?.toInt() ?? 300,
        youtubeEnabled: m['youtube_enabled'] == true,
      );

  static const fallback = LiveConfig(
      enabled: true,
      maxHosts: 4,
      freeMaxHosts: 2,
      recordingGoldOnly: true,
      recordingInAppSeconds: 300,
      youtubeEnabled: false);
}

class LiveSession {
  final String id;
  final String title;
  final String hostUid;
  final String hostName;
  final String? hostImage;
  final String status; // live | ended
  final int viewerCount;
  final int peakViewers;
  final int likesCount;
  final int commentsCount;
  final int giftCoins;
  final String recordingStatus;
  final String? recordingError;
  final int? recordingDurationSeconds;
  final DateTime? recordingStartedAt;
  /// 'grid' — every host is merged into the grid video;
  /// 'main' — only the main host's video is recorded, full screen.
  final String recordingLayout;
  final String youtubeStatus;
  final String? youtubeUrl;
  final String? videoUrl;
  final String? thumbnailUrl;
  final DateTime? startedAt;
  final DateTime? endedAt;

  // Rev 18 — "0 minutes" YouTube-live mode. The in-app window stamped on the
  // session at record start; 0 means: nothing is recorded in-app, the main
  // host's stream relays LIVE to YouTube while the room is on air.
  final int recordingInAppSeconds;
  final String? youtubeBroadcastId;

  const LiveSession({
    required this.id,
    required this.title,
    required this.hostUid,
    required this.hostName,
    this.hostImage,
    required this.status,
    this.viewerCount = 0,
    this.peakViewers = 0,
    this.likesCount = 0,
    this.commentsCount = 0,
    this.giftCoins = 0,
    this.recordingStatus = 'none',
    this.recordingError,
    this.recordingDurationSeconds,
    this.recordingStartedAt,
    this.recordingLayout = 'grid',
    this.youtubeStatus = 'none',
    this.youtubeUrl,
    this.videoUrl,
    this.thumbnailUrl,
    this.startedAt,
    this.endedAt,
    this.recordingInAppSeconds = -1,
    this.youtubeBroadcastId,
  });

  bool get isLive => status == 'live';
  bool get hasSavedRecording => recordingStatus == 'saved' && videoUrl != null;
  bool get hasFullEpisode =>
      youtubeStatus == 'done' && (youtubeUrl?.isNotEmpty ?? false);

  /// Revision 5 — true when this session carries a watchable podcast video
  /// (an in-app recording OR a YouTube episode). Podcast sections list any
  /// session where this is true, so a stuck recording_status can never hide
  /// an actually-uploaded video again.
  bool get hasWatchableVideo =>
      (videoUrl?.trim().isNotEmpty ?? false) ||
      (youtubeUrl?.trim().isNotEmpty ?? false);

  static DateTime? _ts(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString())?.toLocal();

  factory LiveSession.fromMap(Map<String, dynamic> d) => LiveSession(
        id: d['id'].toString(),
        title: (d['title'] as String?) ?? 'Live',
        hostUid: (d['host_uid'] as String?) ?? '',
        hostName: (d['host_name'] as String?) ?? 'Writer',
        hostImage: d['host_image'] as String?,
        status: (d['status'] as String?) ?? 'live',
        viewerCount: (d['viewer_count'] as num?)?.toInt() ?? 0,
        peakViewers: (d['peak_viewers'] as num?)?.toInt() ?? 0,
        likesCount: (d['likes_count'] as num?)?.toInt() ?? 0,
        commentsCount: (d['comments_count'] as num?)?.toInt() ?? 0,
        giftCoins: (d['gift_coins'] as num?)?.toInt() ?? 0,
        recordingStatus: (d['recording_status'] as String?) ?? 'none',
        recordingError: d['recording_error'] as String?,
        recordingDurationSeconds:
            (d['recording_duration_seconds'] as num?)?.toInt(),
        recordingStartedAt: _ts(d['recording_started_at']),
        recordingLayout: (d['recording_layout'] as String?) ?? 'grid',
        youtubeStatus: (d['youtube_status'] as String?) ?? 'none',
        youtubeUrl: d['youtube_url'] as String?,
        videoUrl: d['video_url'] as String?,
        // The live column is `thumb_url` (written by live_recording_complete);
        // `thumbnail_url` is kept as a defensive fallback.
        thumbnailUrl: (d['thumb_url'] ?? d['thumbnail_url']) as String?,
        startedAt: _ts(d['started_at']),
        endedAt: _ts(d['ended_at']),
        recordingInAppSeconds:
            (d['recording_in_app_seconds'] as num?)?.toInt() ?? -1,
        youtubeBroadcastId: d['youtube_broadcast_id'] as String?,
      );
}

class LiveHost {
  final String sessionId;
  final String uid;
  final String name;
  final String? image;
  final bool isMain;
  final bool cameraOn;
  final bool micOn;
  final String streamId;
  final DateTime joinedAt;

  /// Optional stage role for display — 'Host' | 'Co-host' | 'Speaker'. Used
  /// by the gift sheet so the sender can pick exactly WHO receives the gift.
  final String? roleLabel;

  const LiveHost({
    required this.sessionId,
    required this.uid,
    required this.name,
    this.image,
    required this.isMain,
    this.cameraOn = true,
    this.micOn = true,
    required this.streamId,
    required this.joinedAt,
    this.roleLabel,
  });

  factory LiveHost.fromMap(Map<String, dynamic> d) => LiveHost(
        sessionId: d['session_id'].toString(),
        uid: (d['uid'] as String?) ?? '',
        name: (d['name'] as String?) ?? 'Writer',
        image: d['image'] as String?,
        isMain: d['is_main'] == true,
        cameraOn: d['camera_on'] != false,
        micOn: d['mic_on'] != false,
        streamId: (d['stream_id'] as String?) ?? '',
        joinedAt: DateTime.tryParse(d['joined_at']?.toString() ?? '')?.toLocal() ??
            DateTime.now(),
      );

  /// A copy of this host with a display role ('Host' | 'Co-host' | …).
  LiveHost copyWithRole(String role) => LiveHost(
        sessionId: sessionId,
        uid: uid,
        name: name,
        image: image,
        isMain: isMain,
        cameraOn: cameraOn,
        micOn: micOn,
        streamId: streamId,
        joinedAt: joinedAt,
        roleLabel: role,
      );
}

/// One row of the live chat rail. [kind] distinguishes plain chat from a gift
/// event (which drives the animated gift banner/overlay in the room).
class LiveComment {
  final int id;
  final String sessionId;
  final String kind; // chat | gift
  final String uid;
  final String name;
  final String? image;
  final String content;
  final String? recipientUid;
  final String? recipientName;
  final String? giftName;
  final String? giftEmoji;
  final String? giftAnimation;
  final int coins;
  final DateTime createdAt;

  const LiveComment({
    required this.id,
    required this.sessionId,
    required this.kind,
    required this.uid,
    required this.name,
    this.image,
    required this.content,
    this.recipientUid,
    this.recipientName,
    this.giftName,
    this.giftEmoji,
    this.giftAnimation,
    this.coins = 0,
    required this.createdAt,
  });

  bool get isGift => kind == 'gift';

  factory LiveComment.fromMap(Map<String, dynamic> d) => LiveComment(
        id: (d['id'] as num?)?.toInt() ?? 0,
        sessionId: d['session_id'].toString(),
        kind: (d['kind'] as String?) ?? 'chat',
        uid: (d['uid'] as String?) ?? '',
        name: (d['name'] as String?) ?? 'Writer',
        image: d['image'] as String?,
        content: (d['content'] as String?) ?? '',
        recipientUid: d['recipient_uid'] as String?,
        recipientName: d['recipient_name'] as String?,
        giftName: d['gift_name'] as String?,
        giftEmoji: d['gift_emoji'] as String?,
        giftAnimation: d['gift_animation'] as String?,
        coins: (d['coins'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse(d['created_at']?.toString() ?? '')?.toLocal() ??
            DateTime.now(),
      );
}

class LiveInvite {
  final String id;
  final String sessionId;
  final String inviteeUid;
  final String inviteeName;
  final String? inviteeImage;
  final String inviterUid;
  final String status; // pending | accepted | declined | expired
  final DateTime createdAt;

  const LiveInvite({
    required this.id,
    required this.sessionId,
    required this.inviteeUid,
    required this.inviteeName,
    this.inviteeImage,
    required this.inviterUid,
    required this.status,
    required this.createdAt,
  });

  bool get isPending => status == 'pending';

  factory LiveInvite.fromMap(Map<String, dynamic> d) => LiveInvite(
        id: d['id'].toString(),
        sessionId: d['session_id'].toString(),
        inviteeUid: (d['invitee_uid'] as String?) ?? '',
        inviteeName: (d['invitee_name'] as String?) ?? 'Writer',
        inviteeImage: d['invitee_image'] as String?,
        inviterUid: (d['inviter_uid'] as String?) ?? '',
        status: (d['status'] as String?) ?? 'pending',
        createdAt: DateTime.tryParse(d['created_at']?.toString() ?? '')?.toLocal() ??
            DateTime.now(),
      );
}

/// One per-host clip of a recorded live session (from live_recording_chunks).
class LiveRecordingChunk {
  final String uid;
  final String name;
  final bool audioOnly;
  final int offsetMs;
  final int durationSeconds;
  final String fileUrl;
  final String? fullFileUrl;
  final int? fullDurationSeconds;
  final int fileSize;

  const LiveRecordingChunk({
    required this.uid,
    required this.name,
    this.audioOnly = false,
    this.offsetMs = 0,
    this.durationSeconds = 0,
    this.fileUrl = '',
    this.fullFileUrl,
    this.fullDurationSeconds,
    this.fileSize = 0,
  });

  factory LiveRecordingChunk.fromMap(Map<String, dynamic> m) =>
      LiveRecordingChunk(
        uid: (m['uid'] as String?) ?? '',
        name: (m['name'] as String?) ?? 'Writer',
        audioOnly: m['audio_only'] == true,
        offsetMs: (m['offset_ms'] as num?)?.toInt() ?? 0,
        durationSeconds: (m['duration_seconds'] as num?)?.toInt() ?? 0,
        fileUrl: (m['file_url'] as String?) ?? '',
        fullFileUrl: m['full_file_url'] as String?,
        fullDurationSeconds:
            (m['full_duration_seconds'] as num?)?.toInt(),
        fileSize: (m['file_size'] as num?)?.toInt() ?? 0,
      );
}

/// Result of the recording claim — everything the device needs to merge the
/// per-host clips into the grid video and (optionally) push the full episode
/// to YouTube.
class LiveRecordingClaim {
  final List<LiveRecordingChunk> chunks;
  final int inAppSeconds;
  final bool youtubeUpload;
  final String youtubePrivacy;
  final String title;
  final String hostName;
  /// 'grid' — merge every host clip into the host grid;
  /// 'main' — only the main host's clip, full screen.
  final String layout;

  const LiveRecordingClaim({
    required this.chunks,
    required this.inAppSeconds,
    required this.youtubeUpload,
    required this.youtubePrivacy,
    required this.title,
    required this.hostName,
    this.layout = 'grid',
  });

  bool get mainOnlyLayout => layout == 'main';

  factory LiveRecordingClaim.fromMap(Map<String, dynamic> m) =>
      LiveRecordingClaim(
        chunks: ((m['chunks'] as List?) ?? const [])
            .map((c) =>
                LiveRecordingChunk.fromMap(Map<String, dynamic>.from(c)))
            .toList(),
        inAppSeconds: (m['in_app_seconds'] as num?)?.toInt() ?? 300,
        youtubeUpload: m['youtube_upload'] == true,
        youtubePrivacy: (m['youtube_privacy'] as String?) ?? 'unlisted',
        title: (m['title'] as String?) ?? 'Live',
        hostName: (m['host_name'] as String?) ?? 'Writer',
        layout: (m['layout'] as String?) ?? 'grid',
      );
}

/// One gift sent inside an AUDIO voice room (`room_gift_events` row, delivered
/// to every client in the room via Supabase realtime). Drives the same
/// animated gift banner/overlay used in the podcast rooms.
class RoomGiftEvent {
  final String id;
  final String roomId;
  final String senderUid;
  final String senderName;
  final String? senderImage;
  final String recipientUid;
  final String recipientName;
  final String giftName;
  final String giftEmoji;
  final int coins;

  /// Particle style of the gift burst — mirrors gifts.animation
  /// (flower | heart | butterfly | music | balloon | twinkle | boom …).
  final String? animation;

  const RoomGiftEvent({
    required this.id,
    required this.roomId,
    required this.senderUid,
    required this.senderName,
    this.senderImage,
    required this.recipientUid,
    required this.recipientName,
    required this.giftName,
    required this.giftEmoji,
    required this.coins,
    this.animation,
  });

  factory RoomGiftEvent.fromMap(Map<String, dynamic> d) => RoomGiftEvent(
        id: (d['id'] ?? '').toString(),
        roomId: (d['room_id'] ?? '').toString(),
        senderUid: (d['sender_uid'] ?? '') as String,
        senderName: (d['sender_name'] ?? 'Writer') as String,
        senderImage: d['sender_image'] as String?,
        recipientUid: (d['recipient_uid'] ?? '') as String,
        recipientName: (d['recipient_name'] ?? 'Host') as String,
        giftName: (d['gift_name'] ?? 'Gift') as String,
        giftEmoji: (d['gift_emoji'] ?? '🎁') as String,
        coins: (d['coins'] as num?)?.toInt() ?? 0,
        animation: d['animation']?.toString(),
      );
}

/// One paid entry into a voice room (`room_entry_payments` row) — the admin's
/// and host's share are already split and recorded per payment.
class RoomEntryPayment {
  final String id;
  final String roomId;
  final String payerUid;
  final String hostUid;
  final int feeCoins;
  final int adminPct;
  final int adminCoins;
  final int hostCoins;
  final DateTime createdAt;

  const RoomEntryPayment({
    required this.id,
    required this.roomId,
    required this.payerUid,
    required this.hostUid,
    required this.feeCoins,
    required this.adminPct,
    required this.adminCoins,
    required this.hostCoins,
    required this.createdAt,
  });

  factory RoomEntryPayment.fromMap(Map<String, dynamic> d) =>
      RoomEntryPayment(
        id: (d['id'] ?? '').toString(),
        roomId: (d['room_id'] ?? '').toString(),
        payerUid: (d['payer_uid'] ?? '') as String,
        hostUid: (d['host_uid'] ?? '') as String,
        feeCoins: (d['fee_coins'] as num?)?.toInt() ?? 0,
        adminPct: (d['admin_pct'] as num?)?.toInt() ?? 0,
        adminCoins: (d['admin_coins'] as num?)?.toInt() ?? 0,
        hostCoins: (d['host_coins'] as num?)?.toInt() ?? 0,
        createdAt:
            DateTime.tryParse(d['created_at']?.toString() ?? '')?.toLocal() ??
                DateTime.now(),
      );
}
