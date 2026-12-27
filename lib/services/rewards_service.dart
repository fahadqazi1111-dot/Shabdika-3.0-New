import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/award_certificate.dart';
import 'supabase_service.dart'; // rev 25 — sanitizeStorageFileName

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Rewards & Certificates service.
///
/// Read-model layer for the reward system added in Phase 1:
///   • Points summary + history (backed by get_points_summary / get_points_history)
///   • Monthly leaderboard (get_monthly_leaderboard)
///   • Competitions, winners and certificates (public + "My Certificates")
///
/// All point AWARDS happen server-side (see migration
/// 20261025000001_shabdika_20_phase1.sql). This service never inserts into
/// points_ledger directly — it only reads, and calls audited RPCs.
/// ─────────────────────────────────────────────────────────────────────────

class RewardsService {
  RewardsService._();
  static final RewardsService instance = RewardsService._();

  SupabaseClient get _sb => Supabase.instance.client;

  String? get currentUid => _sb.auth.currentUser?.id;

  // ── Models ───────────────────────────────────────────────────────────────

  static Map<String, dynamic>? _mapOf(dynamic v) =>
      v is Map<String, dynamic> ? v : (v is Map ? Map<String, dynamic>.from(v) : null);

  // ── Points summary ───────────────────────────────────────────────────────

  Future<PointsSummary?> getPointsSummary(String uid) async {
    try {
      final res = await _sb.rpc('get_points_summary', params: {'p_user_uid': uid});
      final map = _mapOf(res);
      if (map == null) return null;
      return PointsSummary.fromMap(map);
    } catch (e) {
      debugPrint('RewardsService.getPointsSummary: $e');
      return null;
    }
  }

  Future<List<LedgerEntry>> getPointsHistory(String uid, {int limit = 30, int offset = 0}) async {
    try {
      final res = await _sb.rpc('get_points_history', params: {
        'p_user_uid': uid,
        'p_limit': limit,
        'p_offset': offset,
      });
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(LedgerEntry.fromMap).toList();
    } catch (e) {
      debugPrint('RewardsService.getPointsHistory: $e');
      return [];
    }
  }

  Future<List<LeaderboardEntry>> getMonthlyLeaderboard({DateTime? month, int limit = 20}) async {
    try {
      final params = <String, dynamic>{'p_limit': limit};
      if (month != null) {
        params['p_month'] =
            '${month.year}-${month.month.toString().padLeft(2, '0')}-01';
      }
      final res = await _sb.rpc('get_monthly_leaderboard', params: params);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(LeaderboardEntry.fromMap).toList();
    } catch (e) {
      debugPrint('RewardsService.getMonthlyLeaderboard: $e');
      return [];
    }
  }

  // ── Competitions & certificates (public) ─────────────────────────────────

  Future<List<Competition>> getCompetitions({bool publishedOnly = true}) async {
    try {
      var query = _sb.from('competitions').select();
      if (publishedOnly) query = query.eq('status', 'published');
      final res = await query.order('competition_date', ascending: false);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(Competition.fromMap).toList();
    } catch (e) {
      debugPrint('RewardsService.getCompetitions: $e');
      return [];
    }
  }

  /// Winners of a competition, each carrying its published certificates.
  Future<List<CompetitionWinner>> getCompetitionWinners(String competitionId) async {
    try {
      final winnersRes = await _sb
          .from('competition_winners')
          .select()
          .eq('competition_id', competitionId)
          .order('display_order', ascending: true)
          .order('rank_position', ascending: true);
      final winnerRows = (winnersRes as List).cast<Map<String, dynamic>>();
      if (winnerRows.isEmpty) return [];

      final winnerIds = winnerRows.map((w) => w['id'] as String).toList();
      List<Map<String, dynamic>> certRows = [];
      try {
        final certsRes = await _sb
            .from('certificates')
            .select()
            .inFilter('winner_id', winnerIds)
            .eq('approval_state', 'approved');
        certRows = (certsRes as List).cast<Map<String, dynamic>>();
      } catch (_) {}

      final certsByWinner = <String, List<CertificateItem>>{};
      for (final c in certRows) {
        final cert = CertificateItem.fromMap(c);
        certsByWinner.putIfAbsent(cert.winnerId, () => []).add(cert);
      }

      return winnerRows
          .map((w) => CompetitionWinner.fromMap(w, certsByWinner[w['id']] ?? const []))
          .toList();
    } catch (e) {
      debugPrint('RewardsService.getCompetitionWinners: $e');
      return [];
    }
  }

  /// All certificates linked to [uid]'s account (for "My Certificates").
  Future<List<MyCertificate>> getMyCertificates(String uid) async {
    try {
      final res = await _sb
          .from('competition_winners')
          .select('*, competitions(*), certificates(*)')
          .eq('user_uid', uid)
          .order('created_at', ascending: false);
      final rows = (res as List).cast<Map<String, dynamic>>();
      final out = <MyCertificate>[];
      for (final row in rows) {
        final competition = _mapOf(row['competitions']);
        final certs = (row['certificates'] as List?) ?? const [];
        for (final c in certs) {
          final map = _mapOf(c);
          if (map == null) continue;
          final cert = CertificateItem.fromMap(map);
          if (cert.approvalState != 'approved') continue;
          out.add(MyCertificate(
            certificate: cert,
            winner: CompetitionWinner.fromMap(row, const []),
            competitionTitle: competition?['title'] as String? ?? 'Competition',
            competitionDate: competition?['competition_date'] as String?,
          ));
        }
      }
      return out;
    } catch (e) {
      debugPrint('RewardsService.getMyCertificates: $e');
      return [];
    }
  }

  /// Authorized download: authorizes + audits via RPC, then mints a short-lived
  /// signed URL from the private `certificates` bucket.
  Future<String?> getCertificateDownloadUrl(CertificateItem cert) async {
    try {
      await _sb.rpc('get_certificate_download_url', params: {
        'p_certificate_id': cert.id,
        'p_viewer_uid': currentUid,
      });
      final signed = await _sb.storage
          .from('certificates')
          .createSignedUrl(cert.storagePath, 600);
      return signed;
    } catch (e) {
      debugPrint('RewardsService.getCertificateDownloadUrl: $e');
      return null;
    }
  }

  /// Original-quality authorized download of the raw certificate file.
  /// The storage RLS policy gates access; audit logging happens via
  /// [getCertificateDownloadUrl] when previewing.
  Future<Uint8List> downloadCertificateBytes(String storagePath) async {
    return _sb.storage.from('certificates').download(storagePath);
  }

  // ── Admin: competition CRUD ──────────────────────────────────────────────

  /// Returns (id, error). When no live session exists the insert would run
  /// as anon and fail with a confusing RLS error — surface the real reason.
  Future<(String?, String?)> createCompetition(Map<String, dynamic> data) async {
    if (_sb.auth.currentSession == null) {
      return (null, 'Session expired — please log in again with your admin account');
    }
    try {
      final res = await _sb
          .from('competitions')
          .insert({...data, 'created_by': currentUid})
          .select('id')
          .single();
      return (res['id'] as String?, null);
    } catch (e) {
      debugPrint('RewardsService.createCompetition: $e');
      return (null, _shortError(e));
    }
  }

  Future<(bool, String?)> updateCompetition(String id, Map<String, dynamic> data) async {
    if (_sb.auth.currentSession == null) {
      return (false, 'Session expired — please log in again with your admin account');
    }
    try {
      await _sb.from('competitions').update({...data, 'updated_at': DateTime.now().toUtc().toIso8601String()}).eq('id', id);
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.updateCompetition: $e');
      return (false, _shortError(e));
    }
  }

  Future<(bool, String?)> deleteCompetition(String id) async {
    if (_sb.auth.currentSession == null) {
      return (false, 'Session expired — please log in again with your admin account');
    }
    try {
      await _sb.from('competitions').delete().eq('id', id);
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.deleteCompetition: $e');
      return (false, _shortError(e));
    }
  }

  Future<String?> addWinner({
    required String competitionId,
    String? userUid,
    required String publicName,
    String awardCategory = 'Winner',
    int? rankPosition,
    int displayOrder = 0,
  }) async {
    try {
      final res = await _sb.from('competition_winners').insert({
        'competition_id': competitionId,
        'user_uid': userUid,
        'public_name': publicName,
        'award_category': awardCategory,
        'rank_position': rankPosition,
        'display_order': displayOrder,
      }).select('id').single();
      return res['id'] as String?;
    } catch (e) {
      debugPrint('RewardsService.addWinner: $e');
      return null;
    }
  }

  Future<bool> deleteWinner(String winnerId) async {
    try {
      await _sb.from('competition_winners').delete().eq('id', winnerId);
      return true;
    } catch (e) {
      debugPrint('RewardsService.deleteWinner: $e');
      return false;
    }
  }

  /// Uploads the certificate file to the private bucket and registers the row.
  Future<CertificateItem?> uploadCertificate({
    required String winnerId,
    required List<int> fileBytes,
    required String fileName,
    required String uploadedBy,
    String certType = 'winner',
    String visibility = 'public',
  }) async {
    try {
      final ext = fileName.split('.').last.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      final fileType = ext == 'pdf' ? 'pdf' : (ext == 'png' ? 'png' : 'jpg');
      // rev 25 — sanitize the key (Storage rejects non-ASCII keys: InvalidKey)
      final safeName = SupabaseService.sanitizeStorageFileName(fileName);
      final path = '$winnerId/${DateTime.now().millisecondsSinceEpoch}_$safeName';

      // uploadBinary requires Uint8List — wrap the List<int> parameter.
      await _sb.storage.from('certificates').uploadBinary(
          path, Uint8List.fromList(fileBytes),
          fileOptions: const FileOptions(upsert: false, contentType: 'application/octet-stream'));

      final res = await _sb.from('certificates').insert({
        'winner_id': winnerId,
        'storage_path': path,
        'file_type': fileType,
        'cert_type': certType,
        'visibility': visibility,
        'approval_state': 'approved',
        'uploaded_by': uploadedBy,
      }).select().single();
      return CertificateItem.fromMap(Map<String, dynamic>.from(res));
    } catch (e) {
      debugPrint('RewardsService.uploadCertificate: $e');
      return null;
    }
  }

  Future<bool> deleteCertificate(String certificateId, String storagePath) async {
    try {
      await _sb.from('certificates').delete().eq('id', certificateId);
      try {
        await _sb.storage.from('certificates').remove([storagePath]);
      } catch (_) {}
      return true;
    } catch (e) {
      debugPrint('RewardsService.deleteCertificate: $e');
      return false;
    }
  }

  /// Publish/unpublish: toggles certificate visibility (public | private).
  Future<bool> setCertificateVisibility(String certificateId, String visibility) async {
    try {
      await _sb.from('certificates').update({'visibility': visibility}).eq('id', certificateId);
      return true;
    } catch (e) {
      debugPrint('RewardsService.setCertificateVisibility: $e');
      return false;
    }
  }

  // ── Small audited award helpers (used by other flows) ────────────────────

  Future<void> recordShare(String postId) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.rpc('record_share', params: {'p_user_uid': uid, 'p_post_id': postId});
    } catch (e) {
      debugPrint('RewardsService.recordShare: $e');
    }
  }

  Future<void> checkStreakBonus() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.rpc('check_streak_bonus', params: {'p_user_uid': uid});
    } catch (e) {
      debugPrint('RewardsService.checkStreakBonus: $e');
    }
  }

  Future<void> checkProfileCompletion() async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.rpc('check_profile_completion', params: {'p_user_uid': uid});
    } catch (e) {
      debugPrint('RewardsService.checkProfileCompletion: $e');
    }
  }

  Future<void> awardContestParticipation(String challengeId) async {
    final uid = currentUid;
    if (uid == null) return;
    try {
      await _sb.rpc('award_contest_participation',
          params: {'p_user_uid': uid, 'p_contest_id': challengeId});
    } catch (e) {
      debugPrint('RewardsService.awardContestParticipation: $e');
    }
  }

  // ── Monthly awards (PRD §3.2) ────────────────────────────────────────────

  /// One user's monthly awards ("Monthly Awards" badge data).
  /// Empty list on failure — the badge simply stays hidden.
  Future<List<MonthlyAward>> getMonthlyAwards(String uid) async {
    try {
      final res = await _sb.rpc('get_monthly_awards', params: {'p_user_uid': uid});
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(MonthlyAward.fromMap).toList();
    } catch (e) {
      debugPrint('RewardsService.getMonthlyAwards: $e');
      return [];
    }
  }

  /// Admin: all awards of one month (with profile info joined server-side).
  /// Returns (null, errorText) when the load itself failed (RPC missing /
  /// not an admin / network) so the UI can surface the REAL reason.
  Future<(List<MonthlyAward>?, String?)> adminListMonthlyAwards(int year, int month) async {
    try {
      final res = await _sb.rpc('admin_list_monthly_awards',
          params: {'p_year': year, 'p_month': month});
      final rows = (res as List).cast<Map<String, dynamic>>();
      return (rows.map(MonthlyAward.fromMap).toList(), null);
    } catch (e) {
      debugPrint('RewardsService.adminListMonthlyAwards: $e');
      return (null, _shortError(e));
    }
  }

  /// Admin: give a user a monthly award. The RPC is idempotent per
  /// (user, category, year, month), publishes the award immediately and
  /// AUTO-ISSUES a certificate with the default template.
  Future<(bool, String?)> awardMonthlyAward({
    required String userUid,
    required String category,
    required int year,
    required int month,
    int points = 50,
    String? note,
  }) async {
    try {
      await _sb.rpc('award_monthly_award', params: {
        'p_user_uid': userUid,
        'p_category': category,
        'p_year': year,
        'p_month': month,
        'p_points': points,
        'p_note': note,
      });
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.awardMonthlyAward: $e');
      return (false, _shortError(e));
    }
  }

  /// Admin: remove a monthly award COMPLETELY — the award row, its
  /// auto-issued certificate, the +points ledger entry (points are reversed)
  /// and the notification. Server-side cascade via admin_delete_monthly_award.
  Future<(bool, String?)> adminDeleteMonthlyAward(String awardId) async {
    try {
      await _sb.rpc('admin_delete_monthly_award', params: {'p_award_id': awardId});
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.adminDeleteMonthlyAward: $e');
      return (false, _shortError(e));
    }
  }

  static String _shortError(Object e) {
    var s = e.toString().replaceFirst(RegExp(r'^\w+\(?'), '').replaceAll(RegExp(r'\)?$'), '');
    s = s.replaceFirst('Failure code: ', '').trim();
    if (s.length > 140) s = '${s.substring(0, 140)}…';
    return s;
  }

  // ── Award certificates (auto-issued on monthly awards) ─────────────────

  /// The signed-in user's award certificates (rendered in-app from the
  /// default or per-certificate template).
  Future<List<AwardCertificate>> getMyAwardCertificates(String uid) async {
    try {
      final res = await _sb
          .from('award_certificates')
          .select('*, certificate_templates(id, slug, name, config)')
          .eq('user_uid', uid)
          .order('created_at', ascending: false);
      final rows = (res as List).cast<Map<String, dynamic>>();
      return rows.map(AwardCertificate.fromMap).toList();
    } catch (e) {
      debugPrint('RewardsService.getMyAwardCertificates: $e');
      return [];
    }
  }

  // ── Admin: certificate templates & issued certificates ─────────────────

  /// Returns (templates, error). Sessionless calls fail as anon and would
  /// otherwise be swallowed into an empty list ("No templates yet").
  Future<(List<CertificateTemplateInfo>?, String?)> adminListCertificateTemplates() async {
    if (_sb.auth.currentSession == null) {
      return (null, 'Session expired — please log in again with your admin account');
    }
    try {
      final res = await _sb.rpc('admin_list_certificate_templates');
      final rows = (res as List).cast<Map<String, dynamic>>();
      return (rows.map(CertificateTemplateInfo.fromMap).toList(), null);
    } catch (e) {
      debugPrint('RewardsService.adminListCertificateTemplates: $e');
      return (null, _shortError(e));
    }
  }

  Future<(bool, String?)> adminUpsertCertificateTemplate({
    String? id,
    required String name,
    String? description,
    Map<String, dynamic>? config,
    bool? isActive,
  }) async {
    try {
      await _sb.rpc('admin_upsert_certificate_template', params: {
        'p_id': id,
        'p_name': name,
        'p_description': description,
        'p_config': config,
        'p_is_active': isActive,
      });
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.adminUpsertCertificateTemplate: $e');
      return (false, _shortError(e));
    }
  }

  Future<(bool, String?)> adminSetDefaultCertificateTemplate(String templateId) async {
    try {
      await _sb.rpc('admin_set_default_certificate_template',
          params: {'p_template_id': templateId});
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.adminSetDefaultCertificateTemplate: $e');
      return (false, _shortError(e));
    }
  }

  Future<(bool, String?)> adminDeleteCertificateTemplate(String templateId) async {
    try {
      await _sb.rpc('admin_delete_certificate_template',
          params: {'p_template_id': templateId});
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.adminDeleteCertificateTemplate: $e');
      return (false, _shortError(e));
    }
  }

  Future<(List<IssuedCertificateInfo>?, String?)> adminListAwardCertificates({int limit = 100}) async {
    if (_sb.auth.currentSession == null) {
      return (null, 'Session expired — please log in again with your admin account');
    }
    try {
      final res =
          await _sb.rpc('admin_list_award_certificates', params: {'p_limit': limit});
      final rows = (res as List).cast<Map<String, dynamic>>();
      return (rows.map(IssuedCertificateInfo.fromMap).toList(), null);
    } catch (e) {
      debugPrint('RewardsService.adminListAwardCertificates: $e');
      return (null, _shortError(e));
    }
  }

  Future<(bool, String?)> adminRevokeAwardCertificate(String certificateId) async {
    try {
      await _sb.rpc('admin_revoke_award_certificate',
          params: {'p_certificate_id': certificateId});
      return (true, null);
    } catch (e) {
      debugPrint('RewardsService.adminRevokeAwardCertificate: $e');
      return (false, _shortError(e));
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Data models
// ═══════════════════════════════════════════════════════════════════════════

class PointsSummary {
  final int totalPoints;
  final int monthlyPoints;
  final String monthlyMonth;
  final int? rank;
  final List<PointsBreakdown> breakdown;
  final int streakDays;
  final int streakCyclesCompleted;

  const PointsSummary({
    required this.totalPoints,
    required this.monthlyPoints,
    required this.monthlyMonth,
    this.rank,
    required this.breakdown,
    required this.streakDays,
    required this.streakCyclesCompleted,
  });

  factory PointsSummary.fromMap(Map<String, dynamic> map) {
    final breakdownRaw = (map['breakdown'] as List?) ?? const [];
    return PointsSummary(
      totalPoints: (map['total_points'] as num?)?.toInt() ?? 0,
      monthlyPoints: (map['monthly_points'] as num?)?.toInt() ?? 0,
      monthlyMonth: (map['monthly_month'] as String?) ?? '',
      rank: (map['rank'] as num?)?.toInt(),
      breakdown: breakdownRaw
          .whereType<Map>()
          .map((m) => PointsBreakdown.fromMap(Map<String, dynamic>.from(m)))
          .toList(),
      streakDays: (map['streak_days'] as num?)?.toInt() ?? 0,
      streakCyclesCompleted: (map['streak_cycles_completed'] as num?)?.toInt() ?? 0,
    );
  }
}

class PointsBreakdown {
  final String eventType;
  final int points;
  final int events;

  const PointsBreakdown({required this.eventType, required this.points, required this.events});

  factory PointsBreakdown.fromMap(Map<String, dynamic> map) => PointsBreakdown(
        eventType: (map['event_type'] as String?) ?? '',
        points: (map['points'] as num?)?.toInt() ?? 0,
        events: (map['events'] as num?)?.toInt() ?? 0,
      );

  String get label {
    switch (eventType) {
      case 'post':
        return 'Published posts';
      case 'like':
        return 'Likes given';
      case 'comment':
        return 'Meaningful comments';
      case 'shares_batch':
        return 'Shares (every 3)';
      case 'streak_bonus_30':
        return '30-day streak bonus';
      case 'first_publication':
        return 'First publication';
      case 'profile_complete':
        return 'Profile completion';
      case 'contest_participation':
        return 'Contest participation';
      case 'monthly_award':
        return 'Monthly award';
      case 'admin_adjustment':
        return 'Admin adjustment';
      default:
        return eventType.replaceAll('_', ' ');
    }
  }
}

class LedgerEntry {
  final int id;
  final String eventType;
  final int points;
  final String? description;
  final DateTime createdAt;

  const LedgerEntry({
    required this.id,
    required this.eventType,
    required this.points,
    this.description,
    required this.createdAt,
  });

  factory LedgerEntry.fromMap(Map<String, dynamic> map) => LedgerEntry(
        id: (map['id'] as num?)?.toInt() ?? 0,
        eventType: (map['event_type'] as String?) ?? '',
        points: (map['points'] as num?)?.toInt() ?? 0,
        description: map['description'] as String?,
        createdAt: DateTime.tryParse((map['created_at'] as String?) ?? '')?.toLocal() ??
            DateTime.now(),
      );

  String get label {
    if (description != null && description!.isNotEmpty) return description!;
    return PointsBreakdown(eventType: eventType, points: points, events: 1).label;
  }
}

class LeaderboardEntry {
  final int rank;
  final String uid;
  final String? displayName;
  final String? username;
  final String? photoUrl;
  final bool isVerified;
  final int monthlyPoints;

  const LeaderboardEntry({
    required this.rank,
    required this.uid,
    this.displayName,
    this.username,
    this.photoUrl,
    required this.isVerified,
    required this.monthlyPoints,
  });

  factory LeaderboardEntry.fromMap(Map<String, dynamic> map) => LeaderboardEntry(
        rank: (map['rank'] as num?)?.toInt() ?? 0,
        uid: (map['user_uid'] as String?) ?? '',
        displayName: (map['display_name'] as String?) ?? 'Writer',
        username: map['username'] as String?,
        photoUrl: map['photo_url'] as String?,
        isVerified: (map['is_verified'] as bool?) ?? false,
        monthlyPoints: (map['monthly_points'] as num?)?.toInt() ?? 0,
      );
}

class MonthlyAward {
  final String category;
  final int year;
  final int month;
  final int points;
  final String? note;
  final DateTime? awardedAt;

  // Admin listing extras (get_monthly_awards leaves these null).
  final String? id;
  final String? userUid;
  final String? displayName;
  final String? username;
  final String? photoUrl;

  const MonthlyAward({
    required this.category,
    required this.year,
    required this.month,
    required this.points,
    this.note,
    this.awardedAt,
    this.id,
    this.userUid,
    this.displayName,
    this.username,
    this.photoUrl,
  });

  factory MonthlyAward.fromMap(Map<String, dynamic> map) => MonthlyAward(
        category: (map['category'] as String?) ?? '',
        year: (map['year'] as num?)?.toInt() ?? 0,
        month: (map['month'] as num?)?.toInt() ?? 0,
        points: (map['points'] as num?)?.toInt() ?? 0,
        note: map['note'] as String?,
        awardedAt: DateTime.tryParse((map['awarded_at'] as String?) ?? '')?.toLocal(),
        id: map['id'] as String?,
        userUid: map['user_uid'] as String?,
        displayName: map['display_name'] as String?,
        username: map['username'] as String?,
        photoUrl: map['photo_url'] as String?,
      );

  String get categoryLabel {
    switch (category) {
      case 'writer_of_the_month':
        return 'Writer of the Month';
      case 'consistent_writer':
        return 'Consistent Writer';
      case 'community_champion':
        return 'Community Champion';
      case 'rising_writer':
        return 'Rising Writer';
      case 'best_voice_creator':
        return 'Best Voice Creator';
      default:
        return category.replaceAll('_', ' ');
    }
  }

  String get monthLabel {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    if (month < 1 || month > 12) return '$month/$year';
    return '${months[month - 1]} $year';
  }

  /// Best display name: live profile name, else the stored public snapshot.
  String get bestName {
    final n = (displayName != null && displayName!.trim().isNotEmpty)
        ? displayName
        : (username != null && username!.trim().isNotEmpty ? username : null);
    return n ?? 'Writer';
  }
}

class Competition {
  final String id;
  final String title;
  final String? description;
  final String? competitionDate; // yyyy-mm-dd
  final String? theme;
  final String? language;
  final String status;
  final String? artworkUrl;

  const Competition({
    required this.id,
    required this.title,
    this.description,
    this.competitionDate,
    this.theme,
    this.language,
    required this.status,
    this.artworkUrl,
  });

  factory Competition.fromMap(Map<String, dynamic> map) => Competition(
        id: (map['id'] as String?) ?? '',
        title: (map['title'] as String?) ?? 'Untitled',
        description: map['description'] as String?,
        competitionDate: map['competition_date'] as String?,
        theme: map['theme'] as String?,
        language: map['language'] as String?,
        status: (map['status'] as String?) ?? 'draft',
        artworkUrl: map['artwork_url'] as String?,
      );
}

class CertificateItem {
  final String id;
  final String winnerId;
  final String storagePath;
  final String fileType;
  final String certType;
  final String visibility;
  final String approvalState;

  const CertificateItem({
    required this.id,
    required this.winnerId,
    required this.storagePath,
    required this.fileType,
    required this.certType,
    required this.visibility,
    required this.approvalState,
  });

  factory CertificateItem.fromMap(Map<String, dynamic> map) => CertificateItem(
        id: (map['id'] as String?) ?? '',
        winnerId: (map['winner_id'] as String?) ?? '',
        storagePath: (map['storage_path'] as String?) ?? '',
        fileType: (map['file_type'] as String?) ?? 'pdf',
        certType: (map['cert_type'] as String?) ?? 'winner',
        visibility: (map['visibility'] as String?) ?? 'public',
        approvalState: (map['approval_state'] as String?) ?? 'approved',
      );

  bool get isImage => fileType != 'pdf';
}

class CompetitionWinner {
  final String id;
  final String competitionId;
  final String? userUid;
  final String publicName;
  final String awardCategory;
  final int? rankPosition;
  final int displayOrder;
  final List<CertificateItem> certificates;

  const CompetitionWinner({
    required this.id,
    required this.competitionId,
    this.userUid,
    required this.publicName,
    required this.awardCategory,
    this.rankPosition,
    required this.displayOrder,
    required this.certificates,
  });

  factory CompetitionWinner.fromMap(Map<String, dynamic> map, List<CertificateItem> certificates) =>
      CompetitionWinner(
        id: (map['id'] as String?) ?? '',
        competitionId: (map['competition_id'] as String?) ?? '',
        userUid: map['user_uid'] as String?,
        publicName: (map['public_name'] as String?) ?? 'Winner',
        awardCategory: (map['award_category'] as String?) ?? 'Winner',
        rankPosition: (map['rank_position'] as num?)?.toInt(),
        displayOrder: (map['display_order'] as num?)?.toInt() ?? 0,
        certificates: certificates,
      );
}

class MyCertificate {
  final CertificateItem certificate;
  final CompetitionWinner winner;
  final String competitionTitle;
  final String? competitionDate;

  const MyCertificate({
    required this.certificate,
    required this.winner,
    required this.competitionTitle,
    this.competitionDate,
  });
}

/// A certificate template as returned by admin_list_certificate_templates.
class CertificateTemplateInfo {
  final String id;
  final String slug;
  final String name;
  final String? description;
  final CertificateTemplateConfig config;

  /// The raw config jsonb — sent back verbatim on update/duplicate.
  final Map<String, dynamic> configMap;
  final bool isPremium;
  final bool isActive;
  final bool isDefault;
  final int sortOrder;
  final int issuedCount;

  const CertificateTemplateInfo({
    required this.id,
    required this.slug,
    required this.name,
    required this.description,
    required this.config,
    required this.configMap,
    required this.isPremium,
    required this.isActive,
    required this.isDefault,
    required this.sortOrder,
    required this.issuedCount,
  });

  factory CertificateTemplateInfo.fromMap(Map<String, dynamic> map) {
    final rawConfig = map['config'];
    final configMap = rawConfig is Map ? Map<String, dynamic>.from(rawConfig) : <String, dynamic>{};
    final config = configMap.isNotEmpty
        ? CertificateTemplateConfig.fromMap(configMap)
        : CertificateTemplateConfig.fallback;
    return CertificateTemplateInfo(
      id: (map['id'] as String?) ?? '',
      slug: (map['slug'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'Template',
      description: map['description'] as String?,
      config: config,
      configMap: configMap,
      isPremium: (map['is_premium'] as bool?) ?? true,
      isActive: (map['is_active'] as bool?) ?? true,
      isDefault: (map['is_default'] as bool?) ?? false,
      sortOrder: (map['sort_order'] as num?)?.toInt() ?? 0,
      issuedCount: (map['issued_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One issued award certificate as returned by admin_list_award_certificates.
class IssuedCertificateInfo {
  final String id;
  final String certificateCode;
  final String userUid;
  final String winnerName;
  final String? username;
  final String category;
  final String categoryLabel;
  final DateTime? month;
  final int? points;
  final String? note;
  final String? templateId;
  final String? templateName;
  final DateTime? createdAt;

  const IssuedCertificateInfo({
    required this.id,
    required this.certificateCode,
    required this.userUid,
    required this.winnerName,
    required this.category,
    required this.categoryLabel,
    required this.month,
    required this.createdAt,
    this.username,
    this.points,
    this.note,
    this.templateId,
    this.templateName,
  });

  factory IssuedCertificateInfo.fromMap(Map<String, dynamic> map) => IssuedCertificateInfo(
        id: (map['id'] as String?) ?? '',
        certificateCode: (map['certificate_code'] as String?) ?? '',
        userUid: (map['user_uid'] as String?) ?? '',
        winnerName: (map['winner_name'] as String?) ?? '',
        username: map['username'] as String?,
        category: (map['category'] as String?) ?? '',
        categoryLabel: (map['category_label'] as String?) ?? '',
        month: map['month'] == null ? null : DateTime.tryParse(map['month'].toString()),
        points: (map['points'] as num?)?.toInt(),
        note: map['note'] as String?,
        templateId: map['template_id'] as String?,
        templateName: map['template_name'] as String?,
        createdAt:
            map['created_at'] == null ? null : DateTime.tryParse(map['created_at'].toString()),
      );
}
