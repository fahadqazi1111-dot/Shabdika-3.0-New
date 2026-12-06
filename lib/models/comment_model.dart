import '../utils/time_util.dart';

class CommentModel {
  final String id;
  final String authorUid;
  final String authorName;
  final String? authorImage;
  final String content;
  final int likesCount;
  final DateTime createdAt;
  final String? parentId; // For replies
  final String status; // 'posted', 'posting'
  final String postAuthorUid;
  final DateTime? pinnedAt; // Task 58: pinned comments (max 3 per post)

  CommentModel({
    required this.id,
    required this.authorUid,
    required this.authorName,
    this.authorImage,
    required this.content,
    this.likesCount = 0,
    required this.createdAt,
    this.parentId,
    this.status = 'posted',
    this.postAuthorUid = '',
    this.pinnedAt,
  });

  CommentModel copyWith({
    String? id,
    String? authorUid,
    String? authorName,
    String? authorImage,
    String? content,
    int? likesCount,
    DateTime? createdAt,
    String? parentId,
    String? status,
    String? postAuthorUid,
    DateTime? pinnedAt,
  }) {
    return CommentModel(
      id: id ?? this.id,
      authorUid: authorUid ?? this.authorUid,
      authorName: authorName ?? this.authorName,
      authorImage: authorImage ?? this.authorImage,
      content: content ?? this.content,
      likesCount: likesCount ?? this.likesCount,
      createdAt: createdAt ?? this.createdAt,
      parentId: parentId ?? this.parentId,
      status: status ?? this.status,
      postAuthorUid: postAuthorUid ?? this.postAuthorUid,
      pinnedAt: pinnedAt ?? this.pinnedAt,
    );
  }

  factory CommentModel.fromSupabase(Map<String, dynamic> data) {
    return CommentModel(
      id: data['id']?.toString() ?? '',
      authorUid: data['author_uid'] ?? '',
      authorName: data['author_name'] ?? 'Writer',
      authorImage: data['author_image'],
      content: data['content'] ?? '',
      likesCount: data['likes_count'] ?? 0,
      createdAt: TimeUtil.parseSupabaseTs(data['created_at']),
      parentId: data['parent_id'],
      status: 'posted',
      postAuthorUid: '', // Usually filled from post context if needed
      pinnedAt: data['pinned_at'] != null
          ? TimeUtil.parseSupabaseTs(data['pinned_at'])
          : null,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'author_uid': authorUid,
      'author_name': authorName,
      'author_image': authorImage,
      'content': content,
      'likes_count': likesCount,
      'parent_id': parentId,
    };
  }

  Map<String, dynamic> toSupabase() => toMap();
}
