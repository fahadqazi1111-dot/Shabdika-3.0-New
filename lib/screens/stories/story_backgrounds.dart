// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Phase 3: visual mapping for story background themes.
///
/// Keys must match StoriesService.backgroundKeys and the `stories.background_key`
/// CHECK constraint in supabase/migrations/20261027000001_shabdika_20_phase3_stories.sql
/// ('midnight','sunset','rose','forest','ocean','amber','slate','plum').
/// Both the create screen and the viewer render through this single mapping
/// so a story looks exactly the same everywhere.
/// ─────────────────────────────────────────────────────────────────────────
class StoryBackgrounds {
  StoryBackgrounds._();

  static const Map<String, List<Color>> _gradients = {
    'midnight': [Color(0xFF141E30), Color(0xFF000000)], // deep navy → black
    'sunset': [Color(0xFFF7971E), Color(0xFFE84393)], // orange → pink
    'rose': [Color(0xFFFF758C), Color(0xFFC31432)], // rose → crimson
    'forest': [Color(0xFF43A047), Color(0xFF1B5E20)], // green → dark green
    'ocean': [Color(0xFF00897B), Color(0xFF1565C0)], // teal → blue
    'amber': [Color(0xFFFFB300), Color(0xFFF4511E)], // amber → orange
    'slate': [Color(0xFF4B5563), Color(0xFF1F2937)], // slate grey
    'plum': [Color(0xFF6A1B9A), Color(0xFFC2185B)], // purple → magenta
  };

  static const Map<String, String> _labels = {
    'midnight': 'Midnight',
    'sunset': 'Sunset',
    'rose': 'Rose',
    'forest': 'Forest',
    'ocean': 'Ocean',
    'amber': 'Amber',
    'slate': 'Slate',
    'plum': 'Plum',
  };

  /// Colors for a key — falls back to midnight for unknown keys.
  static List<Color> colors(String key) =>
      _gradients[key] ?? _gradients['midnight']!;

  /// Brand-consistent diagonal gradient used by every story surface.
  static LinearGradient gradient(String key) => LinearGradient(
        colors: colors(key),
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );

  /// Human label shown under the picker swatches.
  static String label(String key) => _labels[key] ?? 'Midnight';
}
