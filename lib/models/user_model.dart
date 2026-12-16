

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

  /// Shabdika 3.0 revision 1 — admin-added (ghost) followers. Kept SEPARATE
  /// from [followersCount] (which already includes it for display) so the
  /// followers list can show the privacy note and admin tools can see the
  /// exact added amount.
  final int adminFollowersCount;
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

  // ── Shabdika 3.0 — commerce & identity ────────────────────────────────────

  /// Date of birth collected at sign-up. NEVER displayed to other users —
  /// the app only exposes a privacy-safe "birthday today" boolean via RPC.
  final DateTime? dateOfBirth;

  /// Coin wallet balance (1 coin ≈ 1 INR internally; prices shown in USD).
  final int coinBalance;

  /// Gifter level (0 = none, 1–7) — computed server-side on every gift.
  final int gifterLevel;

  /// Lifetime coins sent as gifts (drives the gifter level).
  final int totalCoinsGifted;

  /// Available creator earnings in USD (gifts minus withdrawn amounts).
  final double earningsBalanceUsd;

  /// Lifetime creator earnings in USD.
  final double totalEarningsUsd;

  /// Total gifts received (count).
  final int totalGiftsReceived;

  /// Shabdika Gold — the GOLDEN badge flag (users.is_gold). Active Gold
  /// subscribers (and admins) show the gold verification tick beside their
  /// name; the blue tick stays independent (users.is_verified).
  final bool isGold;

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
    this.adminFollowersCount = 0,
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
    this.dateOfBirth,
    this.coinBalance = 0,
    this.gifterLevel = 0,
    this.totalCoinsGifted = 0,
    this.earningsBalanceUsd = 0,
    this.totalEarningsUsd = 0,
    this.totalGiftsReceived = 0,
    this.isGold = false,
  });

  /// Full factory from Supabase public.users row.
  factory UserModel.fromSupabase(Map<String, dynamic> data) {
    final int postsCount = data['posts_count'] ?? 0;
    final String role = data['role'] ?? 'writer';
    final bool rawIsVerified = data['is_verified'] ?? false;

    // Shabdika 3.0 — the automatic "100 posts = verified" rule has been
    // REMOVED. Writers no longer earn the blue tick by publishing volume.
    // Verification is now manual only: admins/moderators keep whatever the
    // staff sync (sync_admin_status_for_email) set on their row.
    final bool verified = rawIsVerified;

    return UserModel(
      uid: data['uid'] as String? ?? '',
      name: data['display_name'] as String? ?? data['name'] as String? ?? '',
      username: data['username'] as String? ?? '',
      email: data['email'] as String? ?? '',
      bio: data['bio'] as String?,
      profileImageUrl: data['photo_url'] as String? ?? data['profile_image_url'] as String?,
      location: data['location'] as String?,
      categories: List<String>.from(data['categories'] ?? []),
      // Shabdika 3.0 revision 1 — the DISPLAYED follower count includes the
      // admin-added (ghost) followers. Genuine followers remain separate in
      // the database (followers_count vs admin_followers_count); ghost
      // followers never appear as profiles in the followers list.
      followersCount: ((data['followers_count'] as num?)?.toInt() ?? 0) +
          ((data['admin_followers_count'] as num?)?.toInt() ?? 0),
      adminFollowersCount:
          (data['admin_followers_count'] as num?)?.toInt() ?? 0,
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
      dateOfBirth: data['date_of_birth'] != null ? DateTime.tryParse(data['date_of_birth'].toString()) : null,
      coinBalance: data['coin_balance'] as int? ?? 0,
      gifterLevel: data['gifter_level'] as int? ?? 0,
      totalCoinsGifted: data['total_coins_gifted'] as int? ?? 0,
      earningsBalanceUsd: _toDouble(data['earnings_balance_usd']),
      totalEarningsUsd: _toDouble(data['total_earnings_usd']),
      totalGiftsReceived: data['total_gifts_received'] as int? ?? 0,
      isGold: data['is_gold'] as bool? ?? false,
    );
  }

  static double _toDouble(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString()) ?? 0;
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
    int? adminFollowersCount,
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
    DateTime? dateOfBirth,
    int? coinBalance,
    int? gifterLevel,
    int? totalCoinsGifted,
    double? earningsBalanceUsd,
    double? totalEarningsUsd,
    int? totalGiftsReceived,
    bool? isGold,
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
      adminFollowersCount: adminFollowersCount ?? this.adminFollowersCount,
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
      dateOfBirth: dateOfBirth ?? this.dateOfBirth,
      coinBalance: coinBalance ?? this.coinBalance,
      gifterLevel: gifterLevel ?? this.gifterLevel,
      totalCoinsGifted: totalCoinsGifted ?? this.totalCoinsGifted,
      earningsBalanceUsd: earningsBalanceUsd ?? this.earningsBalanceUsd,
      totalEarningsUsd: totalEarningsUsd ?? this.totalEarningsUsd,
      totalGiftsReceived: totalGiftsReceived ?? this.totalGiftsReceived,
      isGold: isGold ?? this.isGold,
    );
  }

  // ── Shabdika 3.0 restriction semantics — ban vs time-boxed restriction ────
  //
  // The server stores BOTH a permanent admin ban and a temporary restriction
  // in the same columns (is_blocked / block_expires_at / block_reason):
  //   • is_blocked = true + block_expires_at = null  → PERMANENT ban
  //     (admin_restrict_user always sets an expiry; suspendUser sets none, so
  //     an is_blocked WITHOUT expiry is an indefinite moderation suspension)
  //   • is_blocked = true + block_expires_at = future → TIME-BOXED restriction
  //     (admin restriction page / automatic daily-limit restriction). The user
  //     STAYS inside the app — browsing and commenting keep working; only
  //     publishing, Bytes, likes and shares are gated until the expiry.

  /// PERMANENT ban — the ONLY state that shows the BannedScreen / locks the
  /// user out of the app entirely.
  bool get isPermanentlyBanned => isBlockedByAdmin && blockedUntil == null;

  /// TIME-BOXED restriction that is still active. The user keeps full access
  /// to browsing/commenting; create/like/share entry points show the
  /// restriction popup until [blockedUntil].
  bool get hasActiveTimeRestriction {
    if (!isBlockedByAdmin) return false;
    final u = blockedUntil;
    return u != null && u.isAfter(DateTime.now());
  }

  /// is_blocked whose expiry has already passed. The server sweep
  /// (sweep_expired_restrictions) clears these rows; the client must never
  /// treat them as active.
  bool get hasExpiredBlock {
    if (!isBlockedByAdmin || blockedUntil == null) return false;
    return !blockedUntil!.isAfter(DateTime.now());
  }

  bool get isBlocked {
    if (isPermanentlyBanned) return true;
    if (status == 'suspended') return true;
    if (hasActiveTimeRestriction) return true;
    return false;
  }

  /// Task 71 fix — a writer is a MODERATOR when their role OR their badges
  /// mark them as one. The "Promote Registered User" flow syncs the badge
  /// (sync_admin_status), not the role, so both sources must be honoured or
  /// promoted moderators keep showing a blue tick in search / contact info.
  bool get isModerator => role == 'moderator' || badges.contains('moderator');

  String get formattedUsername => username.startsWith('@') ? username : "@$username";

  /// Shabdika 3.0 — birthday celebration: true when the stored DOB matches
  /// today's month + day (any year). Used for the profile pill, feed pills
  /// and the balloon animation on the owner's own profile.
  bool get isBirthdayToday {
    final dob = dateOfBirth;
    if (dob == null) return false;
    final now = DateTime.now();
    return dob.month == now.month && dob.day == now.day;
  }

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
      'date_of_birth': dateOfBirth?.toIso8601String().substring(0, 10),
      'coin_balance': coinBalance,
      'gifter_level': gifterLevel,
      'total_coins_gifted': totalCoinsGifted,
      'earnings_balance_usd': earningsBalanceUsd,
      'total_earnings_usd': totalEarningsUsd,
      'total_gifts_received': totalGiftsReceived,
      'is_gold': isGold,
    };
  }
}
