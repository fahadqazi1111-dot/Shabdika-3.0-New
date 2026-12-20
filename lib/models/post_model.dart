

class PostModel {
  final String id;
  final String authorUid;
  final String authorName;
  final String? authorUsername;
  final String? authorImage;
  final String type; // 'poetry', 'audio', 'photo', 'reel'
  final String? content; 
  final String? audioUrl; 
  final String? videoUrl; // Shabdika 2.0: reels — uploaded MP4 (post_media bucket)
  final String? title;
  final String category;
  final List<String> tags;
  final int likesCount;
  final int commentsCount;
  final int sharesCount;
  final List<String> recentLikes;
  final int reportCount;
  final String status;
  final bool isPublic;
  final String? coverImageUrl;
  final String? fontStyle;

  /// Shabdika 3.0 — text alignment chosen in the writing editor
  /// ('left' | 'center' | 'right'), stored as posts.text_align. Urdu
  /// (Arabic-script) posts auto-select 'right' in the editor; existing posts
  /// without a value keep rendering centered, exactly as before.
  final String? textAlign;
  final String? backgroundMusicUrl;
  final bool isFeatured;
  final bool isEvergreen;
  final DateTime createdAt;
  final String? originalPostId; 
  final String? repostedByUid; 
  final String? repostedByName; 
  final String? repostedByImage; 
  final bool isOriginal; 
  final bool isDeleted;
  final DateTime? originalCreatedAt;
  final int repostsCount;
  final String? backgroundColor;
  final String? textColor;
  final int? audioDurationSeconds;
  final int? videoDurationSeconds; // Shabdika 2.0: reels
  final bool authorIsVerified;
  final bool authorIsAdmin;
  // Task 71 — moderators wear the GREEN tick everywhere; posts carry the
  // author's moderator flag (DB trigger + backfill keep it true for
  // moderators' posts) so feed/reels/detail render green instead of blue.
  final bool authorIsModerator;
  final String? caption;
  final List<String> mentions;
  final String? challengeId;
  final bool ageRestricted; // Task 54: author marked this post 18+
  final String? reviewStatus; // Task 54: null | 'pending' | 'approved' | 'rejected'
  final String? soundId; // Task 58: TikTok-style sounds — `sounds` row this reel uses

  /// Task 60 — Instagram-style pin: set server-side by the pin/unpin RPCs;
  /// read-only here (never sent in toSupabase/toMap so edits can't clobber it).
  final DateTime? pinnedAt;

  /// Shabdika 3.0 — bite view counter (TikTok-style; incremented by the
  /// record_post_view RPC with per-viewer dedupe).
  final int viewsCount;

  /// Shabdika 3.0 — boosting. boostedUntil is in the future while the post is
  /// actively promoted; the feed sorts active boosts to the top and the card
  /// shows a premium "Sponsored" tag.
  final DateTime? boostedUntil;
  final DateTime? boostStartedAt;
  final int boostViewsTarget;
  final int boostCoinsSpent;
  final String? boostPlanName;

  /// Shabdika 3.0 — Collaboration: uids of users who ACCEPTED a collaboration
  /// invite on this post (server-maintained by respond_collab_invite; shown
  /// in the shared avatar stack on cards + included on their profiles).
  final List<String> collaboratorUids;

  /// Transient ONLY: collaborators the creator just picked in the composer —
  /// invited via invite_collaborator right after the post is inserted.
  /// Never serialized in toSupabase.
  final List<String> pendingCollabUids;

  /// Task 60 — transient ONLY: the compressed (pre-mix) local video file kept
  /// by ReelUploadScreen so the finalize step can mix a different audio and
  /// re-upload. Never serialized — lives for this session only.
  final String? localVideoPath;

  PostModel({
    required this.id,
    required this.authorUid,
    required this.authorName,
    this.authorUsername,
    this.authorImage,
    required this.type,
    this.content,
    this.audioUrl,
    this.videoUrl,
    this.title,
    required this.category,
    this.tags = const [],
    this.likesCount = 0,
    this.commentsCount = 0,
    this.sharesCount = 0,
    this.recentLikes = const [],
    this.reportCount = 0,
    this.status = 'published',
    this.isPublic = true,
    this.coverImageUrl,
    this.fontStyle,
    this.textAlign,
    this.backgroundMusicUrl,
    this.isFeatured = false,
    this.isEvergreen = false,
    required this.createdAt,
    this.originalPostId,
    this.repostedByUid,
    this.repostedByName,
    this.repostedByImage,
    this.isOriginal = true,
    this.isDeleted = false,
    this.originalCreatedAt,
    this.repostsCount = 0,
    this.backgroundColor,
    this.textColor,
    this.audioDurationSeconds,
    this.videoDurationSeconds,
    this.authorIsVerified = false,
    this.authorIsAdmin = false,
    this.authorIsModerator = false,
    this.mentions = const [],
    this.caption,
    this.challengeId,
    this.ageRestricted = false,
    this.reviewStatus,
    this.soundId,
    this.pinnedAt,
    this.localVideoPath,
    this.viewsCount = 0,
    this.boostedUntil,
    this.boostStartedAt,
    this.boostViewsTarget = 0,
    this.boostCoinsSpent = 0,
    this.boostPlanName,
    this.collaboratorUids = const [],
    this.pendingCollabUids = const [],
  });

  /// True while this post/reel has a live boost running.
  bool get isBoosted => boostedUntil != null && boostedUntil!.isAfter(DateTime.now());

  PostModel copyWith({
    String? id,
    String? authorUid,
    String? authorName,
    String? authorUsername,
    String? authorImage,
    String? type,
    String? content,
    String? audioUrl,
    String? videoUrl,
    String? title,
    String? category,
    List<String>? tags,
    int? likesCount,
    int? commentsCount,
    int? sharesCount,
    List<String>? recentLikes,
    int? reportCount,
    String? status,
    bool? isPublic,
    String? coverImageUrl,
    String? fontStyle,
    String? textAlign,
    String? backgroundMusicUrl,
    bool? isFeatured,
    bool? isEvergreen,
    DateTime? createdAt,
    String? originalPostId,
    String? repostedByUid,
    String? repostedByName,
    String? repostedByImage,
    bool? isOriginal,
    bool? isDeleted,
    DateTime? originalCreatedAt,
    int? repostsCount,
    String? backgroundColor,
    String? textColor,
    int? audioDurationSeconds,
    int? videoDurationSeconds,
    bool? authorIsVerified,
    bool? authorIsAdmin,
    bool? authorIsModerator,
    List<String>? mentions,
    String? caption,
    String? challengeId,
    bool? ageRestricted,
    String? reviewStatus,
    String? soundId,
    DateTime? pinnedAt,
    String? localVideoPath,
    int? viewsCount,
    DateTime? boostedUntil,
    DateTime? boostStartedAt,
    int? boostViewsTarget,
    int? boostCoinsSpent,
    String? boostPlanName,
    List<String>? collaboratorUids,
    List<String>? pendingCollabUids,
  }) {
    return PostModel(
      id: id ?? this.id,
      authorUid: authorUid ?? this.authorUid,
      authorName: authorName ?? this.authorName,
      authorUsername: authorUsername ?? this.authorUsername,
      authorImage: authorImage ?? this.authorImage,
      type: type ?? this.type,
      content: content ?? this.content,
      audioUrl: audioUrl ?? this.audioUrl,
      videoUrl: videoUrl ?? this.videoUrl,
      title: title ?? this.title,
      category: category ?? this.category,
      tags: tags ?? this.tags,
      likesCount: likesCount ?? this.likesCount,
      commentsCount: commentsCount ?? this.commentsCount,
      sharesCount: sharesCount ?? this.sharesCount,
      recentLikes: recentLikes ?? this.recentLikes,
      reportCount: reportCount ?? this.reportCount,
      status: status ?? this.status,
      isPublic: isPublic ?? this.isPublic,
      coverImageUrl: coverImageUrl ?? this.coverImageUrl,
      fontStyle: fontStyle ?? this.fontStyle,
      textAlign: textAlign ?? this.textAlign,
      backgroundMusicUrl: backgroundMusicUrl ?? this.backgroundMusicUrl,
      isFeatured: isFeatured ?? this.isFeatured,
      isEvergreen: isEvergreen ?? this.isEvergreen,
      createdAt: createdAt ?? this.createdAt,
      originalPostId: originalPostId ?? this.originalPostId,
      repostedByUid: repostedByUid ?? this.repostedByUid,
      repostedByName: repostedByName ?? this.repostedByName,
      repostedByImage: repostedByImage ?? this.repostedByImage,
      isOriginal: isOriginal ?? this.isOriginal,
      isDeleted: isDeleted ?? this.isDeleted,
      originalCreatedAt: originalCreatedAt ?? this.originalCreatedAt,
      repostsCount: repostsCount ?? this.repostsCount,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      textColor: textColor ?? this.textColor,
      audioDurationSeconds: audioDurationSeconds ?? this.audioDurationSeconds,
      videoDurationSeconds: videoDurationSeconds ?? this.videoDurationSeconds,
      authorIsVerified: authorIsVerified ?? this.authorIsVerified,
      authorIsAdmin: authorIsAdmin ?? this.authorIsAdmin,
      authorIsModerator: authorIsModerator ?? this.authorIsModerator,
      mentions: mentions ?? this.mentions,
      caption: caption ?? this.caption,
      challengeId: challengeId ?? this.challengeId,
      ageRestricted: ageRestricted ?? this.ageRestricted,
      reviewStatus: reviewStatus ?? this.reviewStatus,
      soundId: soundId ?? this.soundId,
      pinnedAt: pinnedAt ?? this.pinnedAt,
      localVideoPath: localVideoPath ?? this.localVideoPath,
      viewsCount: viewsCount ?? this.viewsCount,
      boostedUntil: boostedUntil ?? this.boostedUntil,
      boostStartedAt: boostStartedAt ?? this.boostStartedAt,
      boostViewsTarget: boostViewsTarget ?? this.boostViewsTarget,
      boostCoinsSpent: boostCoinsSpent ?? this.boostCoinsSpent,
      boostPlanName: boostPlanName ?? this.boostPlanName,
      collaboratorUids: collaboratorUids ?? this.collaboratorUids,
      pendingCollabUids: pendingCollabUids ?? this.pendingCollabUids,
    );
  }

  factory PostModel.fromSupabase(Map<String, dynamic> data) {
    return PostModel(
      id: data['id']?.toString() ?? '',
      authorUid: data['author_uid'] ?? '',
      authorName: data['author_name'] ?? 'Writer',
      authorUsername: data['author_username'],
      authorImage: data['author_image'],
      type: data['type'] ?? 'poetry',
      content: data['content'],
      audioUrl: data['audio_url'],
      videoUrl: data['video_url'],
      title: data['title'],
      category: data['category'] ?? 'Poetry',
      tags: List<String>.from(data['tags'] ?? []),
      likesCount: data['likes_count'] ?? 0,
      commentsCount: data['comments_count'] ?? 0,
      sharesCount: data['shares_count'] ?? 0,
      recentLikes: List<String>.from(data['recent_likes'] ?? []),
      reportCount: data['report_count'] ?? 0,
      status: data['status'] ?? 'published',
      isPublic: data['is_public'] ?? true,
      coverImageUrl: data['cover_image_url'] ?? data['image_url'],
      fontStyle: data['font_style'],
      textAlign: data['text_align'],
      backgroundMusicUrl: data['background_music_url'],
      isFeatured: data['is_featured'] ?? false,
      isEvergreen: data['is_evergreen'] ?? false,
      createdAt: data['created_at'] != null 
          ? _parseUtc(data['created_at']) 
          : DateTime.now(),
      originalPostId: data['original_post_id'],
      repostedByUid: data['reposted_by_uid'],
      repostedByName: data['reposted_by_name'],
      repostedByImage: data['reposted_by_image'],
      isOriginal: data['is_original'] ?? true,
      isDeleted: data['is_deleted'] ?? false,
      originalCreatedAt: data['original_created_at'] != null ? _parseUtc(data['original_created_at']) : null,
      repostsCount: data['reposts_count'] ?? 0,
      backgroundColor: data['background_color'],
      textColor: data['text_color'],
      audioDurationSeconds: data['audio_duration_seconds'] as int?,
      videoDurationSeconds: data['video_duration_seconds'] as int?,
      authorIsVerified: data['author_is_verified'] ?? false,
      authorIsAdmin: data['author_is_admin'] ?? false,
      authorIsModerator: data['author_is_moderator'] ?? false,
      mentions: List<String>.from(data['mentions'] ?? []),
      caption: data['caption'],
      challengeId: data['challenge_id']?.toString(),
      ageRestricted: data['age_restricted'] ?? false,
      reviewStatus: data['review_status'],
      soundId: data['sound_id']?.toString(),
      pinnedAt: data['pinned_at'] != null ? _parseUtc(data['pinned_at']) : null,
      viewsCount: data['views_count'] ?? 0,
      boostedUntil: data['boosted_until'] != null ? _parseUtc(data['boosted_until']) : null,
      boostStartedAt: data['boost_started_at'] != null ? _parseUtc(data['boost_started_at']) : null,
      boostViewsTarget: data['boost_views_target'] ?? 0,
      boostCoinsSpent: data['boost_coins_spent'] ?? 0,
      boostPlanName: data['boost_plan_name'],
      collaboratorUids: List<String>.from(data['collaborator_uids'] ?? const []),
    );
  }


  Map<String, dynamic> toSupabase() {
    return {
      if (id.isNotEmpty) 'id': id,
      'author_uid': authorUid,
      'author_name': authorName,
      'author_username': authorUsername,
      'author_image': authorImage,
      'type': type,
      'content': content,
      'audio_url': audioUrl,
      'video_url': videoUrl,
      'title': title,
      'category': category,
      'tags': tags,
      'status': status,
      'is_public': isPublic,
      'cover_image_url': coverImageUrl,
      'font_style': fontStyle,
      'text_align': textAlign,
      'background_music_url': backgroundMusicUrl,
      'is_featured': isFeatured,
      'is_evergreen': isEvergreen,
      'original_post_id': originalPostId,
      'is_original': isOriginal,
      'is_deleted': isDeleted,
      'reposts_count': repostsCount,
      'background_color': backgroundColor,
      'text_color': textColor,
      'audio_duration_seconds': audioDurationSeconds,
      'video_duration_seconds': videoDurationSeconds,
      'author_is_verified': authorIsVerified,
      'author_is_admin': authorIsAdmin,
      'author_is_moderator': authorIsModerator,
      'mentions': mentions,
      'caption': caption,
      'challenge_id': challengeId,
      'age_restricted': ageRestricted,
      'sound_id': soundId,
      if (ageRestricted) ...{
        'review_status': reviewStatus,
        'review_requested_at': DateTime.now().toUtc().toIso8601String(),
      },
      'views_count': viewsCount,
    };
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'author_uid': authorUid,
      'author_name': authorName,
      'author_username': authorUsername,
      'author_image': authorImage,
      'type': type,
      'content': content,
      'audio_url': audioUrl,
      'video_url': videoUrl,
      'title': title,
      'category': category,
      'tags': tags,
      'likes_count': likesCount,
      'comments_count': commentsCount,
      'shares_count': sharesCount,
      'recent_likes': recentLikes,
      'report_count': reportCount,
      'status': status,
      'is_public': isPublic,
      'cover_image_url': coverImageUrl,
      'font_style': fontStyle,
      'text_align': textAlign,
      'background_music_url': backgroundMusicUrl,
      'is_featured': isFeatured,
      'is_evergreen': isEvergreen,
      'created_at': createdAt.toIso8601String(),
      'original_post_id': originalPostId,
      'reposted_by_uid': repostedByUid,
      'reposted_by_name': repostedByName,
      'reposted_by_image': repostedByImage,
      'is_original': isOriginal,
      'is_deleted': isDeleted,
      'original_created_at': originalCreatedAt?.toIso8601String(),
      'reposts_count': repostsCount,
      'background_color': backgroundColor,
      'text_color': textColor,
      'audio_duration_seconds': audioDurationSeconds,
      'video_duration_seconds': videoDurationSeconds,
      'author_is_verified': authorIsVerified,
      'author_is_admin': authorIsAdmin,
      'author_is_moderator': authorIsModerator,
      'mentions': mentions,
      'caption': caption,
      'challenge_id': challengeId,
      'age_restricted': ageRestricted,
      'review_status': reviewStatus,
      'sound_id': soundId,
      'views_count': viewsCount,
      'boosted_until': boostedUntil?.toIso8601String(),
      'boost_views_target': boostViewsTarget,
      'boost_coins_spent': boostCoinsSpent,
      'boost_plan_name': boostPlanName,
    };
  }

  /// True when this post is still waiting for the admin review
  /// (only age-restricted posts ever go through review).
  bool get isPendingReview => reviewStatus == 'pending';

  /// True when this post was rejected by the review team.
  bool get isRejected => reviewStatus == 'rejected';

  /// True when this post should be blurred behind an age gate for the
  /// given viewer (author always sees their own posts un-gated in the
  /// detail view; grids still blur to keep the badge visible).
  bool get isAgeGated => ageRestricted && reviewStatus == 'approved';

  String get formattedAuthorUsername {
    if (authorUsername == null || authorUsername!.isEmpty) return "";
    return authorUsername!.startsWith('@') ? authorUsername! : "@$authorUsername";
  }

  static DateTime _parseUtc(dynamic date) {
    if (date == null) return DateTime.now().toUtc();
    // Normalize space separator (Supabase sometimes returns "2024-01-01 10:00:00")
    String dateStr = date.toString().replaceFirst(' ', 'T');
    // Check for a timezone marker only in the TIME portion (after the date, position 10+).
    // Dashes in the DATE part (2024-01-01) must not be mistaken for TZ offsets.
    final timePart = dateStr.length > 10 ? dateStr.substring(10) : '';
    final hasTz = timePart.contains('Z') || timePart.contains('+') || timePart.contains('-');
    if (!hasTz) dateStr = '${dateStr}Z'; // stamp as UTC — Supabase stores UTC
    try {
      return DateTime.parse(dateStr).toUtc();
    } catch (_) {
      return DateTime.now().toUtc();
    }
  }
}

