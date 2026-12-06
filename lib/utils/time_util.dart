import 'package:intl/intl.dart';

class TimeUtil {
  /// Parses a Supabase timestamp string as UTC, regardless of whether the
  /// returned string carries an explicit timezone suffix.
  /// Supabase always stores UTC; strings without 'Z' / '+' are still UTC values.
  static DateTime parseSupabaseTs(dynamic raw) {
    if (raw == null) return DateTime.now().toUtc();
    String s = raw.toString().replaceFirst(' ', 'T');
    // Only the TIME portion (past position 10) can hold a timezone indicator.
    // Dashes in the DATE part (2024-01-01) must not be treated as TZ offsets.
    final timePart = s.length > 10 ? s.substring(10) : '';
    final hasTz =
        timePart.contains('Z') || timePart.contains('+') || timePart.contains('-');
    if (!hasTz) s = '${s}Z'; // stamp as UTC
    try {
      return DateTime.parse(s).toUtc();
    } catch (_) {
      return DateTime.now().toUtc();
    }
  }

  static String formatRelative(DateTime dateTime) {
    // Ensure we are comparing UTC to UTC to avoid timezone offset bugs (e.g. 4h/5h offset)
    final postTime = dateTime.isUtc ? dateTime : dateTime.toUtc();
    final now = DateTime.now().toUtc();
    final diff = now.difference(postTime);
    final absSeconds = diff.inSeconds.abs();

    if (absSeconds < 5) return "just now";
    if (absSeconds < 60) return "${absSeconds}s";
    
    final absMinutes = diff.inMinutes.abs();
    if (absMinutes < 60) return "${absMinutes}m";
    
    final absHours = diff.inHours.abs();
    if (absHours < 24) return "${absHours}h";
    
    final absDays = diff.inDays.abs();
    if (absDays < 7) return "${absDays}d";
    
    return DateFormat('d MMM').format(postTime.toLocal());
  }

  static String formatNotification(DateTime dateTime) {
    final now = DateTime.now();
    final diff = now.difference(dateTime);

    if (diff.isNegative || diff.inSeconds < 5) return "just now";
    if (diff.inSeconds < 60) return "${diff.inSeconds}s";
    if (diff.inMinutes < 60) return "${diff.inMinutes}m";
    if (diff.inHours < 24) return "${diff.inHours}h";
    if (diff.inDays < 7) return "${diff.inDays}d";
    return DateFormat('d MMM').format(dateTime);
  }

  /// Exact upload date & time, e.g. "5 Nov 2026, 1:12 AM".
  static String formatExact(DateTime dateTime) {
    final local = dateTime.toLocal();
    return DateFormat('d MMM yyyy, h:mm a').format(local);
  }

  /// Compact exact stamp for overlays, e.g. "5 Nov, 1:12 AM".
  static String formatExactShort(DateTime dateTime) {
    final local = dateTime.toLocal();
    return DateFormat('d MMM, h:mm a').format(local);
  }

  /// Instagram-style last-seen line for DM headers.
  /// [lastSeen] must already be a UTC-agnostic DateTime (parsed via parseSupabaseTs).
  static String formatLastSeen(DateTime? lastSeen, {DateTime? nowUtc}) {
    if (lastSeen == null) return 'Offline';
    final DateTime last = lastSeen.toUtc();
    final DateTime now = (nowUtc ?? DateTime.now()).toUtc();
    final diff = now.difference(last);
    if (diff.inMinutes < 2) return 'Active now';
    final local = last.toLocal();
    final today = DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1));
    final clock = DateFormat('h:mm a').format(local);
    if (local.year == today.year && local.month == today.month && local.day == today.day) {
      return 'Active today at $clock';
    }
    if (local.year == yesterday.year && local.month == yesterday.month && local.day == yesterday.day) {
      return 'Active yesterday at $clock';
    }
    return 'Last seen ${DateFormat('d MMM yyyy').format(local)}';
  }

  /// Task 61 — SHORT presence line for the DM AppBar. The full wording
  /// ("Active today at 3:45 PM") is too long for the header row and used to
  /// overflow; the complete sentence lives on the WhatsApp-style contact
  /// info page (ContactInfoScreen) instead.
  static String formatLastSeenShort(DateTime? lastSeen, {DateTime? nowUtc}) {
    if (lastSeen == null) return 'Offline';
    final DateTime last = lastSeen.toUtc();
    final DateTime now = (nowUtc ?? DateTime.now()).toUtc();
    final diff = now.difference(last);
    if (diff.inMinutes < 2) return 'Active now';
    if (diff.inMinutes < 60) return 'Active ${diff.inMinutes}m ago';
    final local = last.toLocal();
    final today = DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1));
    final clock = DateFormat('h:mm a').format(local);
    if (local.year == today.year && local.month == today.month && local.day == today.day) {
      return 'Active $clock';
    }
    if (local.year == yesterday.year && local.month == yesterday.month && local.day == yesterday.day) {
      return 'Active yesterday $clock';
    }
    return 'Seen ${DateFormat('d MMM').format(local)}';
  }
}
