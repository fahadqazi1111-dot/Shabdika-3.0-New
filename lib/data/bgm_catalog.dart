// BGM (Background Music) catalog for voice recordings.
//
// All tracks are royalty-free instrumentals by Kevin MacLeod (incompetech.com),
// licensed under Creative Commons: By Attribution 4.0.
// Files are hosted on Supabase Storage (post_media/bgm/) and streamed/cached
// on demand — they are NOT bundled in the APK to keep app size small.

class BgmMood {
  final String key;
  final String label;
  final String emoji;
  const BgmMood(this.key, this.label, this.emoji);
}

class BgmTrack {
  final String id;
  final String title;
  final String mood; // BgmMood key
  final String url;
  final int durationSec;
  const BgmTrack({
    required this.id,
    required this.title,
    required this.mood,
    required this.url,
    required this.durationSec,
  });
}

/// What the user picked in the BGM picker sheet.
class BgmSelection {
  /// Display name (track title or custom file name).
  final String title;

  /// Remote track URL (null when a custom local file is used).
  final String? url;

  /// Custom local music file path (user's own upload).
  final String? localPath;

  /// Voice volume multiplier (0.0 - 2.0, 1.0 = original recording).
  final double voiceVolume;

  /// Music volume multiplier (0.0 - 2.0).
  final double musicVolume;

  final bool isCustom;

  const BgmSelection({
    required this.title,
    this.url,
    this.localPath,
    this.voiceVolume = 1.0,
    this.musicVolume = 0.35,
    this.isCustom = false,
  });

  BgmSelection copyWith({double? voiceVolume, double? musicVolume}) {
    return BgmSelection(
      title: title,
      url: url,
      localPath: localPath,
      voiceVolume: voiceVolume ?? this.voiceVolume,
      musicVolume: musicVolume ?? this.musicVolume,
      isCustom: isCustom,
    );
  }
}

class BgmCatalog {
  static const String _base =
      'https://bgfkcspiofokvgkriptv.supabase.co/storage/v1/object/public/post_media/bgm';

  static const String attribution =
      'Music: Kevin MacLeod (incompetech.com) • CC-BY 4.0';

  static const List<BgmMood> moods = [
    BgmMood('all', 'All', '✨'),
    BgmMood('happy', 'Happy', '😄'),
    BgmMood('love', 'Love', '❤️'),
    BgmMood('sad', 'Sad', '🌧️'),
    BgmMood('calm', 'Calm', '🌙'),
    BgmMood('motivate', 'Energy', '⚡'),
    BgmMood('funny', 'Funny', '🎪'),
  ];

  static const List<BgmTrack> tracks = [
    // ── Happy 😄 ──────────────────────────────────────────────
    BgmTrack(
      id: 'happy-carefree',
      title: 'Carefree',
      mood: 'happy',
      url: '$_base/bgm/happy-carefree.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'happy-fluffing-duck',
      title: 'Fluffing a Duck',
      mood: 'happy',
      url: '$_base/bgm/happy-fluffing-duck.mp3',
      durationSec: 67,
    ),
    BgmTrack(
      id: 'happy-wallpaper',
      title: 'Wallpaper',
      mood: 'happy',
      url: '$_base/bgm/happy-wallpaper.mp3',
      durationSec: 120,
    ),
    // ── Love ❤️ ───────────────────────────────────────────────
    BgmTrack(
      id: 'love-almost-in-f',
      title: 'Almost in F',
      mood: 'love',
      url: '$_base/bgm/love-almost-in-f.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'love-canon-in-d',
      title: 'Canon in D',
      mood: 'love',
      url: '$_base/bgm/love-canon-in-d.mp3',
      durationSec: 120,
    ),
    // ── Sad 🌧️ ────────────────────────────────────────────────
    BgmTrack(
      id: 'sad-heartbreaking',
      title: 'Heartbreaking',
      mood: 'sad',
      url: '$_base/bgm/sad-heartbreaking.mp3',
      durationSec: 96,
    ),
    BgmTrack(
      id: 'sad-wounded',
      title: 'Wounded',
      mood: 'sad',
      url: '$_base/bgm/sad-wounded.mp3',
      durationSec: 120,
    ),
    // ── Calm 🌙 ───────────────────────────────────────────────
    BgmTrack(
      id: 'calm-immersed',
      title: 'Immersed',
      mood: 'calm',
      url: '$_base/bgm/calm-immersed.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'calm-meditation',
      title: 'Meditation Impromptu',
      mood: 'calm',
      url: '$_base/bgm/calm-meditation.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'calm-deep-relaxation',
      title: 'Deep Relaxation',
      mood: 'calm',
      url: '$_base/bgm/calm-deep-relaxation.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'calm-dreams-become-real',
      title: 'Dreams Become Real',
      mood: 'calm',
      url: '$_base/bgm/calm-dreams-become-real.mp3',
      durationSec: 120,
    ),
    // ── Energy ⚡ ──────────────────────────────────────────────
    BgmTrack(
      id: 'motivate-electrodoodle',
      title: 'Electrodoodle',
      mood: 'motivate',
      url: '$_base/bgm/motivate-electrodoodle.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'motivate-take-the-lead',
      title: 'Take the Lead',
      mood: 'motivate',
      url: '$_base/bgm/motivate-take-the-lead.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'motivate-crossing-divide',
      title: 'Crossing the Divide',
      mood: 'motivate',
      url: '$_base/bgm/motivate-crossing-divide.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'motivate-rynos-theme',
      title: "Ryno's Theme",
      mood: 'motivate',
      url: '$_base/bgm/motivate-rynos-theme.mp3',
      durationSec: 120,
    ),
    // ── Funny 🎪 ──────────────────────────────────────────────
    BgmTrack(
      id: 'funny-monkeys',
      title: 'Monkeys Spinning Monkeys',
      mood: 'funny',
      url: '$_base/bgm/funny-monkeys.mp3',
      durationSec: 120,
    ),
    BgmTrack(
      id: 'funny-sneaky-snitch',
      title: 'Sneaky Snitch',
      mood: 'funny',
      url: '$_base/bgm/funny-sneaky-snitch.mp3',
      durationSec: 120,
    ),
  ];

  static List<BgmTrack> byMood(String key) {
    if (key == 'all') return tracks;
    return tracks.where((t) => t.mood == key).toList();
  }
}
