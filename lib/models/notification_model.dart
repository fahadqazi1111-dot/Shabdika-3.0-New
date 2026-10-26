import '../utils/time_util.dart';

class NotificationModel {
  final String id;
  final String recipientUid;
  final String senderUid;
  final String senderName;
  final String? senderImage;
  final String type; // 'like', 'comment', 'follow', 'reply'
  final String? targetId; // Post ID or Comment ID
  final String? content; // For comment snippets
  final bool isRead;
  final DateTime createdAt;
  
  // Grouping metadata (Enterprise feature)
  final int count; // For "X and {count} others"

  NotificationModel({
    required this.id,
    required this.recipientUid,
    required this.senderUid,
    required this.senderName,
    this.senderImage,
    required this.type,
    this.targetId,
    this.content,
    this.isRead = false,
    required this.createdAt,
    this.count = 1,
  });


  factory NotificationModel.fromSupabase(Map<String, dynamic> data) {
    return NotificationModel(
      id: data['id']?.toString() ?? '',
      recipientUid: data['recipient_uid'] ?? '',
      senderUid: data['sender_uid'] ?? '',
      senderName: data['sender_name'] ?? 'Someone',
      senderImage: data['sender_image'],
      type: data['type'] ?? 'like',
      targetId: data['target_id'],
      content: data['content'],
      isRead: data['is_read'] ?? false,
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
      count: data['count'] ?? 1,
    );
  }
}
