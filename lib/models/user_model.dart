

import '../utils/time_util.dart';

class UserModel {
  final String uid;
  final String name;
  final String username;
  final String email;
  final String? bio;
  final String? profileImageUrl;
  final String? location;
  final List<String> categories;
  final int followersCount;
  final int followingCount;
  final int postsCount;
  final int publicPostsCount;
  final bool isVerified;
  final String role; // 'admin', 'writer'
  final String status; // 'active', 'suspended', 'warned'
  final String verificationStatus; // 'none', 'pending', 'approved', 'rejected'
  final int strikes;
  final List<String> badges; // e.g. ['verified', 'top_voice', 'contest_winner', 'rising']
  final DateTime? lastProfileUpdate;
  final DateTime createdAt;
  final DateTime? blockedUntil;
  final int blockCount;
  final int reportCount;
  final bool onboardingComplete;
  final String? blockReason;
  final bool isBlockedByAdmin;
  final bool isPrivate;

  /// Task 38 — per-user calls privacy. When false, other users cannot call
  /// this account (start_voice_call rejects with "This user has turned off
  /// calls"). Default true for legacy rows / cached maps without the key.
  final bool callsEnabled;

  UserModel({
    required this.uid,
    required this.name,
    required this.username,
    required this.email,
    this.bio,
    this.profileImageUrl,
    this.location,
    required this.categories,
    this.followersCount = 0,
    this.followingCount = 0,
    this.postsCount = 0,
    this.publicPostsCount = 0,
    this.isVerified = false,
    this.role = 'writer',
    this.status = 'active',
    this.verificationStatus = 'none',
    this.strikes = 0,
    this.badges = const [],
    this.lastProfileUpdate,
    required this.createdAt,
    this.blockedUntil,
    this.blockCount = 0,
    this.reportCount = 0,
    this.onboardingComplete = false,
    this.blockReason,
    this.isBlockedByAdmin = false,
    this.isPrivate = false,
    this.callsEnabled = true,
  });

  /// Full factory from Supabase public.users row.
  factory UserModel.fromSupabase(Map<String, dynamic> data) {
    final int postsCount = data['posts_count'] ?? 0;
    final String role = data['role'] ?? 'writer';
    final bool rawIsVerified = data['is_verified'] ?? false;
    
    // Strict Policy Enforcement:
    // Admins + moderators keep their manual verification (Task 64 —
    // moderators wear the green tick via role/is_verified).
    // Writers MUST have 100+ posts.
    final bool verified =
        (role == 'admin' || role == 'moderator') ? rawIsVerified : (postsCount >= 100);

    return UserModel(
      uid: data['uid'] as String? ?? '',
      name: data['display_name'] as String? ?? data['name'] as String? ?? '',
      username: data['username'] as String? ?? '',
      email: data['email'] as String? ?? '',
      bio: data['bio'] as String?,
      profileImageUrl: data['photo_url'] as String? ?? data['profile_image_url'] as String?,
      location: data['location'] as String?,
      categories: List<String>.from(data['categories'] ?? []),
      followersCount: data['followers_count'] ?? 0,
      followingCount: data['following_count'] ?? 0,
      postsCount: postsCount,
      publicPostsCount: data['public_posts_count'] ?? 0,
      isVerified: verified,
      role: role,
      status: data['status'] ?? 'active',
      verificationStatus: data['verification_status'] ?? 'none',
      strikes: data['strikes'] ?? 0,
      badges: List<String>.from(data['badges'] ?? []),
      lastProfileUpdate: data['last_profile_update'] != null ? DateTime.tryParse(data['last_profile_update']) : null,
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
      blockedUntil: () {
        // Service writes block_expires_at; some legacy rows may use blocked_until
        final raw = data['block_expires_at'] ?? data['blocked_until'];
        return raw != null ? DateTime.tryParse(raw.toString()) : null;
      }(),
      blockCount: data['block_count'] ?? 0,
      reportCount: data['report_count'] ?? 0,
      blockReason: data['block_reason'] as String?,
      isBlockedByAdmin: data['is_blocked'] as bool? ?? false,
      onboardingComplete: (data['onboarding_complete'] as bool? ?? false) ||
          ((data['username'] as String?)?.isNotEmpty == true &&
              (data['display_name'] as String? ?? data['name'] as String?)?.isNotEmpty == true),
      isPrivate: data['is_private'] as bool? ?? false,
      callsEnabled: data['calls_enabled'] as bool? ?? true,
    );
  }


  UserModel copyWith({
    String? name,
    String? username,
    String? email,
    String? bio,
    String? profileImageUrl,
    String? location,
    List<String>? categories,
    int? followersCount,
    int? followingCount,
    int? postsCount,
    int? publicPostsCount,
    bool? isVerified,
    String? role,
    String? status,
    DateTime? lastProfileUpdate,
    DateTime? blockedUntil,
    int? blockCount,
    int? reportCount,
    String? blockReason,
    bool? isBlockedByAdmin,
    bool? isPrivate,
    bool? callsEnabled,
  }) {
    return UserModel(
      uid: uid,
      name: name ?? this.name,
      username: username ?? this.username,
      email: email ?? this.email,
      bio: bio ?? this.bio,
      profileImageUrl: profileImageUrl ?? this.profileImageUrl,
      location: location ?? this.location,
      categories: categories ?? this.categories,
      followersCount: followersCount ?? this.followersCount,
      followingCount: followingCount ?? this.followingCount,
      postsCount: postsCount ?? this.postsCount,
      publicPostsCount: publicPostsCount ?? this.publicPostsCount,
      isVerified: isVerified ?? this.isVerified,
      role: role ?? this.role,
      status: status ?? this.status,
      verificationStatus: verificationStatus,
      strikes: strikes,
      badges: badges,
      lastProfileUpdate: lastProfileUpdate ?? this.lastProfileUpdate,
      createdAt: createdAt,
      blockedUntil: blockedUntil ?? this.blockedUntil,
      blockCount: blockCount ?? this.blockCount,
      reportCount: reportCount ?? this.reportCount,
      blockReason: blockReason ?? this.blockReason,
      isBlockedByAdmin: isBlockedByAdmin ?? this.isBlockedByAdmin,
      isPrivate: isPrivate ?? this.isPrivate,
      callsEnabled: callsEnabled ?? this.callsEnabled,
    );
  }

  bool get isBlocked {
    if (isBlockedByAdmin) return true;
    if (status == 'suspended') return true;
    if (blockedUntil != null && blockedUntil!.isAfter(DateTime.now())) return true;
    return false;
  }

  /// Task 71 fix — a writer is a MODERATOR when their role OR their badges
  /// mark them as one. The "Promote Registered User" flow syncs the badge
  /// (sync_admin_status), not the role, so both sources must be honoured or
  /// promoted moderators keep showing a blue tick in search / contact info.
  bool get isModerator => role == 'moderator' || badges.contains('moderator');

  String get formattedUsername => username.startsWith('@') ? username : "@$username";

  Map<String, dynamic> toMap() {
    return {
      'uid': uid,
      'display_name': name,
      'username': username,
      'email': email,
      'bio': bio,
      'photo_url': profileImageUrl,
      'location': location,
      'categories': categories,
      'followers_count': followersCount,
      'following_count': followingCount,
      'posts_count': postsCount,
      'public_posts_count': publicPostsCount,
      'is_verified': isVerified,
      'role': role,
      'status': status,
      'verification_status': verificationStatus,
      'strikes': strikes,
      'badges': badges,
      'last_profile_update': lastProfileUpdate?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
      'block_expires_at': blockedUntil?.toIso8601String(),
      'block_count': blockCount,
      'report_count': reportCount,
      'onboarding_complete': onboardingComplete,
      'block_reason': blockReason,
      'is_blocked': isBlockedByAdmin,
      'is_private': isPrivate,
      'calls_enabled': callsEnabled,
    };
  }
}
