import 'package:intl/intl.dart';

class FormatUtil {
  static String formatCount(int count) {
    if (count < 1000) return count.toString();
    if (count < 10000) {
      // Between 1000 and 9999, use commas (e.g., 9,235)
      return NumberFormat('#,##0').format(count);
    } else if (count < 1000000) {
      // e.g. 10.1k, 143.9k
      double num = count / 1000.0;
      return '${num.toStringAsFixed(1).replaceAll('.0', '')}k';
    } else {
      // e.g. 1.2M
      double num = count / 1000000.0;
      return '${num.toStringAsFixed(1).replaceAll('.0', '')}M';
    }
  }

  static String formatLikeString({
    required int likesCount,
    required bool isLikedByMe,
    String? followedUserWhoLiked,
  }) {
    if (likesCount <= 0) return "";
    
    if (isLikedByMe) {
      if (likesCount == 1) return "1 like"; // User requested: "if i liked my own than it should show 1 like"
      if (followedUserWhoLiked != null) {
        if (likesCount == 2) return "Liked by $followedUserWhoLiked and 1 other";
        return "Liked by $followedUserWhoLiked and ${formatCount(likesCount - 1)} others";
      }
      return "Liked by you and ${formatCount(likesCount - 1)} others";
    }
    
    if (followedUserWhoLiked != null) {
      if (likesCount == 1) return "Liked by $followedUserWhoLiked";
      return "Liked by $followedUserWhoLiked and ${formatCount(likesCount - 1)} others";
    }
    
    if (likesCount == 1) return "1 like";
    return "${formatCount(likesCount)} likes";
  }

  static int hexToColor(String? hexString) {
    if (hexString == null || hexString.isEmpty) return 0xFFFDF9F3; // Default parchment
    final buffer = StringBuffer();
    if (hexString.length == 6 || hexString.length == 7) buffer.write('ff');
    buffer.write(hexString.replaceFirst('#', ''));
    try {
      return int.parse(buffer.toString(), radix: 16);
    } catch (e) {
      return 0xFFFDF9F3;
    }
  }
}

