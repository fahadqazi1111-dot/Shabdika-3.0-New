import '../utils/time_util.dart';

class Announcement {
  final String id;
  final String? title;
  final String? body;
  final String? imageUrl;
  final String type; // 'text' | 'photo' | 'both'
  final List<String> triggerModes; // 'on_signin','on_signup','hourly','custom'
  final int? customIntervalMinutes;
  final bool isActive;
  final DateTime createdAt;

  Announcement({
    required this.id,
    this.title,
    this.body,
    this.imageUrl,
    this.type = 'text',
    this.triggerModes = const ['on_signin'],
    this.customIntervalMinutes,
    this.isActive = true,
    required this.createdAt,
  });

  bool get hasText => body != null && body!.isNotEmpty;
  bool get hasPhoto => imageUrl != null && imageUrl!.isNotEmpty;
  int get intervalMinutes => customIntervalMinutes ?? 60;

  factory Announcement.fromMap(Map<String, dynamic> data) {
    return Announcement(
      id: data['id']?.toString() ?? '',
      title: data['title'],
      body: data['body'],
      imageUrl: data['image_url'],
      type: data['type'] ?? 'text',
      triggerModes: List<String>.from(data['trigger_modes'] ?? ['on_signin']),
      customIntervalMinutes: data['custom_interval_minutes'],
      isActive: data['is_active'] ?? true,
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
    );
  }

  Map<String, dynamic> toMap() => {
    'title': title,
    'body': body,
    'image_url': imageUrl,
    'type': type,
    'trigger_modes': triggerModes,
    'custom_interval_minutes': customIntervalMinutes,
    'is_active': isActive,
  };
}

class PostReport {
  final String id;
  final String postId;
  final String reporterUid;
  final String authorUid;
  final String reason;
  final String status;
  final DateTime createdAt;

  PostReport({
    required this.id,
    required this.postId,
    required this.reporterUid,
    required this.authorUid,
    required this.reason,
    this.status = 'pending',
    required this.createdAt,
  });

  factory PostReport.fromSupabase(Map<String, dynamic> data) {
    return PostReport(
      id: data['id'] ?? '',
      postId: data['post_id'] ?? '',
      reporterUid: data['reporter_uid'] ?? '',
      authorUid: data['author_uid'] ?? '',
      reason: data['reason'] ?? 'Not specified',
      status: data['status'] ?? 'pending',
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
    );
  }

  Map<String, dynamic> toSupabase() {
    return {
      'post_id': postId,
      'reporter_uid': reporterUid,
      'author_uid': authorUid,
      'reason': reason,
      'status': status,
    };
  }
}


/// Status lifecycle: upcoming → active → ended → results_announced
enum ChallengeStatus { upcoming, active, ended, resultsAnnounced }

class ChallengeBadgeOption {
  final String id;
  final String label;
  final String emoji;
  const ChallengeBadgeOption(this.id, this.label, this.emoji);
}

const kPredefinedBadges = [
  ChallengeBadgeOption('contest_winner_gold',   'Gold Champion',   '🥇'),
  ChallengeBadgeOption('contest_winner_silver', 'Silver Voice',    '🥈'),
  ChallengeBadgeOption('contest_winner_bronze', 'Bronze Poet',     '🥉'),
  ChallengeBadgeOption('top_voice',             'Top Voice',       '🎤'),
  ChallengeBadgeOption('rising_star',           'Rising Star',     '⭐'),
  ChallengeBadgeOption('ghazal_maestro',        'Ghazal Maestro',  '📜'),
  ChallengeBadgeOption('story_champion',        'Story Champion',  '📖'),
  ChallengeBadgeOption('audio_legend',          'Audio Legend',    '🎵'),
  ChallengeBadgeOption('poetic_soul',           'Poetic Soul',     '✨'),
  ChallengeBadgeOption('community_hero',        'Community Hero',  '🏆'),
];

class CommunityChallenge {
  final String id;
  final String title;
  final String description;
  final String badgeIcon;
  final List<String> participants;
  final bool isActive;
  final DateTime createdAt;

  final String evaluationCriteria; // 'votes' | 'likes' | 'engagement'
  final String rewardBadge;        // badge for 1st place
  final String rewardBadge2nd;     // badge for 2nd place
  final String rewardBadge3rd;     // badge for 3rd place
  final String rewardDescription;
  final List<String> winnerUids;
  final DateTime? startDate;
  final DateTime? endDate;

  // New fields
  final String category;    // 'Poetry & Ghazal' | 'Audio' | 'Story' | 'Shayari' etc.
  final String status;      // 'upcoming' | 'active' | 'ended' | 'results_announced'
  final String? prize;
  final String? bannerUrl;
  final String? customBadgeImageUrl; // custom badge image uploaded by admin

  CommunityChallenge({
    required this.id,
    required this.title,
    required this.description,
    required this.badgeIcon,
    this.participants = const [],
    this.isActive = true,
    required this.createdAt,
    this.evaluationCriteria = 'votes',
    this.rewardBadge = 'contest_winner_gold',
    this.rewardBadge2nd = 'contest_winner_silver',
    this.rewardBadge3rd = 'contest_winner_bronze',
    this.rewardDescription = 'Top 3 participants earn exclusive badges',
    this.winnerUids = const [],
    this.startDate,
    this.endDate,
    this.category = 'Poetry & Ghazal',
    this.status = 'upcoming',
    this.prize,
    this.bannerUrl,
    this.customBadgeImageUrl,
  });

  ChallengeStatus get challengeStatus {
    switch (status) {
      case 'active': return ChallengeStatus.active;
      case 'ended': return ChallengeStatus.ended;
      case 'results_announced': return ChallengeStatus.resultsAnnounced;
      default: return ChallengeStatus.upcoming;
    }
  }

  bool get hasStarted => challengeStatus == ChallengeStatus.active ||
      challengeStatus == ChallengeStatus.ended ||
      challengeStatus == ChallengeStatus.resultsAnnounced;

  bool get isAcceptingEntries => challengeStatus == ChallengeStatus.active;

  factory CommunityChallenge.fromSupabase(Map<String, dynamic> data) {
    return CommunityChallenge(
      id: data['id']?.toString() ?? '',
      title: data['title'] ?? '',
      description: data['description'] ?? '',
      badgeIcon: data['badge_icon'] ?? 'stars',
      isActive: data['is_active'] ?? true,
      category: data['category'] ?? 'Poetry',
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
      evaluationCriteria: data['evaluation_criteria'] ?? 'votes',
      rewardBadge: data['reward_badge'] ?? 'contest_winner_gold',
      rewardBadge2nd: data['reward_badge_2nd'] ?? 'contest_winner_silver',
      rewardBadge3rd: data['reward_badge_3rd'] ?? 'contest_winner_bronze',
      rewardDescription: data['reward_description'] ?? '',
      winnerUids: List<String>.from(data['winner_uids'] ?? []),
      startDate: data['start_date'] != null ? TimeUtil.parseSupabaseTs(data['start_date']) : null,
      endDate: data['end_date'] != null ? TimeUtil.parseSupabaseTs(data['end_date']) : null,
      status: data['status'] ?? 'upcoming',
      prize: data['prize'],
      bannerUrl: data['banner_url'],
      customBadgeImageUrl: data['custom_badge_image_url'],
      participants: List<String>.from(data['participants'] ?? []),
    );
  }

  Map<String, dynamic> toSupabase() {
    return {
      'title': title,
      'description': description,
      'badge_icon': badgeIcon,
      'is_active': isActive,
      'category': category,
      'evaluation_criteria': evaluationCriteria,
      'reward_badge': rewardBadge,
      'reward_badge_2nd': rewardBadge2nd,
      'reward_badge_3rd': rewardBadge3rd,
      'reward_description': rewardDescription,
      'winner_uids': winnerUids,
      'start_date': startDate?.toIso8601String(),
      'end_date': endDate?.toIso8601String(),
      'status': status,
      'prize': prize,
      'banner_url': bannerUrl,
      'custom_badge_image_url': customBadgeImageUrl,
      'participants': participants,
    };
  }

  CommunityChallenge copyWith({
    String? id,
    String? title,
    String? description,
    String? badgeIcon,
    List<String>? participants,
    bool? isActive,
    DateTime? createdAt,
    String? evaluationCriteria,
    String? rewardBadge,
    String? rewardBadge2nd,
    String? rewardBadge3rd,
    String? rewardDescription,
    List<String>? winnerUids,
    DateTime? startDate,
    DateTime? endDate,
    String? category,
    String? status,
    String? prize,
    String? bannerUrl,
    String? customBadgeImageUrl,
  }) {
    return CommunityChallenge(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      badgeIcon: badgeIcon ?? this.badgeIcon,
      participants: participants ?? this.participants,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      evaluationCriteria: evaluationCriteria ?? this.evaluationCriteria,
      rewardBadge: rewardBadge ?? this.rewardBadge,
      rewardBadge2nd: rewardBadge2nd ?? this.rewardBadge2nd,
      rewardBadge3rd: rewardBadge3rd ?? this.rewardBadge3rd,
      rewardDescription: rewardDescription ?? this.rewardDescription,
      winnerUids: winnerUids ?? this.winnerUids,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      category: category ?? this.category,
      status: status ?? this.status,
      prize: prize ?? this.prize,
      bannerUrl: bannerUrl ?? this.bannerUrl,
      customBadgeImageUrl: customBadgeImageUrl ?? this.customBadgeImageUrl,
    );
  }
}


