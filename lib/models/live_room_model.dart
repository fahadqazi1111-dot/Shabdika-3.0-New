

import '../utils/time_util.dart';

class LiveRoomModel {
  final String id;
  final String title;
  final String hostUid;
  final String hostName;
  final String? hostImage;
  final String? roomImageUrl; 
  final String? coHostUid;
  final List<String> participants; // All people in the room
  final List<String> pendingRequests; // People requesting to join
  final Map<String, String> roles; // UID -> Role (host, co-host, speaker, listener)
  final int stageLimit;
  final DateTime createdAt;
  final bool isLive;
  final bool isTalking; // NEW: and UI indicator
  final List<String> invitedFollowers;

  /// Free/Paid entry — coins a listener must pay to enter (0 = free room).
  /// Hosts, co-hosts and invited followers never pay.
  final int entryFeeCoins;

  /// Scheduled go-live time. Non-null + [isLive] false ⇒ the room is a
  /// scheduled room shown with its date/time in All Rooms. Cleared
  /// server-side when the host goes live, so a started room never shows
  /// as scheduled again.
  final DateTime? scheduledAt;

  LiveRoomModel({
    required this.id,
    required this.title,
    required this.hostUid,
    required this.hostName,
    this.hostImage,
    this.roomImageUrl,
    this.coHostUid,
    required this.participants,
    this.pendingRequests = const [],
    required this.roles,
    this.stageLimit = 10,
    required this.createdAt,
    this.isLive = true,
    this.isTalking = false,
    this.invitedFollowers = const [],
    this.entryFeeCoins = 0,
    this.scheduledAt,
  });

  factory LiveRoomModel.fromSupabase(Map<String, dynamic> data) {
    return LiveRoomModel(
      id: data['id']?.toString() ?? '',
      title: data['title'] ?? 'Soulful Voice Room',
      hostUid: data['host_uid'] ?? '',
      hostName: data['host_name'] ?? 'Host',
      hostImage: data['host_image'],
      roomImageUrl: data['cover_image'],
      coHostUid: data['co_host_uid'],
      participants: List<String>.from(data['participants'] ?? []),
      pendingRequests: List<String>.from(data['pending_requests'] ?? []),
      roles: Map<String, String>.from(data['roles'] ?? {}),
      stageLimit: data['stage_limit'] ?? 10,
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
      isLive: data['is_live'] ?? true,
      isTalking: data['is_talking'] ?? false,
      invitedFollowers: List<String>.from(data['invited_followers'] ?? []),
      entryFeeCoins: (data['entry_fee_coins'] as num?)?.toInt() ?? 0,
      scheduledAt: data['scheduled_at'] != null
          ? TimeUtil.parseSupabaseTs(data['scheduled_at'])
          : null,
    );
  }

  Map<String, dynamic> toSupabase() {
    final map = <String, dynamic>{
      'id': id,
      'host_uid': hostUid,
      'title': title,
      'is_live': isLive,
      'participants': participants,
      'pending_requests': pendingRequests,
      'invited_followers': invitedFollowers,
      'roles': roles,
    };
    if (roomImageUrl != null) map['cover_image'] = roomImageUrl;
    if (coHostUid != null) map['co_host_uid'] = coHostUid;
    map['entry_fee_coins'] = entryFeeCoins;
    if (scheduledAt != null) {
      map['scheduled_at'] = scheduledAt!.toUtc().toIso8601String();
    }
    return map;
  }


  LiveRoomModel copyWith({
    String? title,
    String? roomImageUrl,
    String? coHostUid,
    List<String>? participants,
    List<String>? pendingRequests,
    Map<String, String>? roles,
    bool? isLive,
    bool? isTalking,
    List<String>? invitedFollowers,
    DateTime? scheduledAt,
    bool clearScheduledAt = false,
  }) {
    return LiveRoomModel(
      id: id,
      title: title ?? this.title,
      hostUid: hostUid,
      hostName: hostName,
      hostImage: hostImage,
      roomImageUrl: roomImageUrl ?? this.roomImageUrl,
      coHostUid: coHostUid ?? this.coHostUid,
      participants: participants ?? this.participants,
      pendingRequests: pendingRequests ?? this.pendingRequests,
      roles: roles ?? this.roles,
      stageLimit: stageLimit,
      createdAt: createdAt,
      isLive: isLive ?? this.isLive,
      isTalking: isTalking ?? this.isTalking,
      invitedFollowers: invitedFollowers ?? this.invitedFollowers,
      entryFeeCoins: entryFeeCoins,
      scheduledAt: clearScheduledAt ? null : (scheduledAt ?? this.scheduledAt),
    );
  }
}
