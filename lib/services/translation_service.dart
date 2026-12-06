// ignore_for_file: avoid_print

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Post translation + language detection
//
// Detects the script of a written post (Devanagari → Hindi, Arabic-Urdu
// script → Urdu, Roman script → Roman Hindi/Urdu heuristics, Latin-English)
// and offers only the meaningful translations:
//   Hindi            → English + Urdu
//   Urdu             → Hindi + English
//   English          → Hindi + Urdu
//   Roman Hindi/Urdu → English + Hindi + Urdu
//
// Translation runs through the public Google Translate web endpoint (no API
// key needed) with a graceful failure path.
// ═══════════════════════════════════════════════════════════════════════════

enum PostLanguage { hindi, urdu, romanHindiUrdu, english, unknown }

class TranslationOption {
  final String label; // e.g. "English", "اردو (Urdu)"
  final String targetCode; // google translate code
  const TranslationOption(this.label, this.targetCode);
}

class TranslationService {
  TranslationService._();
  static final TranslationService instance = TranslationService._();

  static const _endpoint =
      'https://translate.googleapis.com/translate_a/single';

  // ─────────────────────────────────────────────────────────────────────────
  // DETECTION
  // ─────────────────────────────────────────────────────────────────────────

  /// Detects the language of [text] using script ranges + Roman-Urdu/Hindi
  /// word heuristics.
  static PostLanguage detect(String text) {
    final t = text.trim();
    if (t.isEmpty) return PostLanguage.unknown;

    int devanagari = 0, arabicScript = 0, latin = 0;
    for (final rune in t.runes) {
      if (rune >= 0x0900 && rune <= 0x097F) {
        devanagari++;
      } else if ((rune >= 0x0600 && rune <= 0x06FF) ||
          (rune >= 0x0750 && rune <= 0x077F) ||
          rune == 0x200C ||
          rune == 0x200D) {
        arabicScript++;
      } else if ((rune >= 0x0041 && rune <= 0x007A) ||
          (rune >= 0x00C0 && rune <= 0x024F)) {
        latin++;
      }
    }

    // Script dominance decides for native scripts.
    if (devanagari >= 4 && devanagari >= arabicScript) return PostLanguage.hindi;
    if (arabicScript >= 4 && arabicScript > devanagari) return PostLanguage.urdu;

    // Pure roman text — is it Roman Hindi/Urdu or plain English?
    if (latin >= 4) {
      return _isRomanIndic(t) ? PostLanguage.romanHindiUrdu : PostLanguage.english;
    }
    return PostLanguage.unknown;
  }

  /// Heuristic Roman Hindi/Urdu detector — matches common transliterated
  /// words as whole tokens (dil, hai, kya, mohabbat, zindagi, ...).
  static bool _isRomanIndic(String text) {
    const markers = {
      // Roman Urdu / Hindi core words
      'hai', 'hain', 'hoon', 'hu', 'ho', 'kya', 'kyun', 'kyu', 'nahi', 'nahin',
      'main', 'mein', 'tum', 'tumhara', 'aap', 'apna', 'mera',
      'meri', 'tera', 'teri', 'uska', 'uski', 'iska', 'isko', 'yeh', 'ye',
      'woh', 'wo', 'ka', 'ki', 'ke', 'ko', 'se', 'par', 'bhi', 'hi', 'toh',
      'to', 'aur', 'ya', 'jab', 'tab', 'kab', 'ab', 'phir', 'fir', 'koi',
      'kuch', 'sab', 'dil', 'aankh', 'aankhein', 'aankhen', 'pyaar',
      'pyar', 'mohabbat', 'ishq', 'dard', 'khushi', 'gham', 'gam', 'zindagi',
      'zamana', 'waqt', 'raat', 'din', 'subah', 'shaam', 'chaand', 'chand',
      'suraj', 'saawan', 'baadal', 'hawa', 'aag', 'roshni', 'andhera',
      'khwaab', 'khwab', 'sapna', 'yaad', 'yaadein', 'intezaar', 'intezar',
      'sabar', 'dua', 'khuda', 'rab', 'bhagwan', 'allah', 'insaan', 'log',
      'mann', 'man', 'dimaag', 'jaan', 'jan', 'dosti', 'dost', 'ghar',
      'shehar', 'gaon', 'raasta', 'rasta', 'naam', 'baat', 'baatein', 'lafz',
      'shabd', 'kalam', 'kavita', 'ghazal', 'nazm', 'shayari', 'shayar',
      'karta', 'karti', 'karna', 'kar', 'hota', 'hoti', 'hote', 'raha',
      'rahi', 'rahe', 'jata', 'jati', 'aata', 'aati', 'mujhe', 'mujhko',
      'tujhe', 'hum', 'ham', 'humara', 'hamara', 'kisko', 'kahan', 'kahaan',
      'idhar', 'udhar', 'aaj', 'kal', 'parso', 'abhi', 'tabhi',
      'bilkul', 'zaroor', 'shayad', 'magar', 'lekin', 'haan', 'haanji',
      'accha', 'acha', 'theek', 'sahi', 'galat', 'sach', 'jhooth',
    };
    final words =
        text.toLowerCase().replaceAll(RegExp(r'[^\w\s]'), ' ').split(RegExp(r'\s+'));
    if (words.isEmpty) return false;
    int hits = 0;
    for (final w in words) {
      if (markers.contains(w)) hits++;
    }
    // A couple of matches in a short post is already a strong signal.
    return hits >= 2 || (hits >= 1 && words.length <= 6);
  }

  /// The translation options offered for a post written in [lang].
  ///
  /// Revision 1 — every written post now offers meaningful targets:
  ///   Hindi            → English + Urdu
  ///   Urdu             → Hindi + English
  ///   English          → Hindi + Urdu
  ///   Roman Hindi/Urdu → English + Hindi + Urdu (mixed roman script is
  ///                      detected via the transliteration heuristics — it
  ///                      is never treated as plain English)
  static List<TranslationOption> optionsFor(PostLanguage lang) {
    switch (lang) {
      case PostLanguage.hindi:
        return const [
          TranslationOption('English', 'en'),
          TranslationOption('اردو (Urdu)', 'ur'),
        ];
      case PostLanguage.urdu:
        return const [
          TranslationOption('English', 'en'),
          TranslationOption('हिन्दी (Hindi)', 'hi'),
        ];
      case PostLanguage.english:
        return const [
          TranslationOption('हिन्दी (Hindi)', 'hi'),
          TranslationOption('اردو (Urdu)', 'ur'),
        ];
      case PostLanguage.romanHindiUrdu:
        return const [
          TranslationOption('English', 'en'),
          TranslationOption('हिन्दी (Hindi)', 'hi'),
          TranslationOption('اردو (Urdu)', 'ur'),
        ];
      default:
        return const [];
    }
  }

  /// Human-readable name of the detected language (shown on the button).
  static String detectedLabel(PostLanguage lang) {
    switch (lang) {
      case PostLanguage.hindi:
        return 'Hindi';
      case PostLanguage.urdu:
        return 'Urdu';
      case PostLanguage.romanHindiUrdu:
        return 'Roman Hindi/Urdu';
      case PostLanguage.english:
        return 'English';
      default:
        return 'Unknown';
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // TRANSLATION
  // ─────────────────────────────────────────────────────────────────────────

  /// Translates [text] into [target] ('en', 'hi', 'ur'). Keeps paragraphs
  /// and newlines intact. Throws a StateError on failure.
  static Future<String> translate(String text, String target) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return text;

    final uri = Uri.parse(_endpoint).replace(queryParameters: {
      'client': 'gtx',
      'sl': 'auto',
      'tl': target,
      'dt': 't',
      'q': trimmed,
    });

    try {
      final resp = await http
          .get(uri, headers: {'User-Agent': 'ShabdikaApp/3.0'})
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        throw StateError('translate HTTP ${resp.statusCode}');
      }
      final data = jsonDecode(utf8.decode(resp.bodyBytes));
      // Shape: [[["chunk","orig",...],[...]], ...]
      if (data is List && data.isNotEmpty && data[0] is List) {
        final buf = StringBuffer();
        for (final seg in data[0]) {
          if (seg is List && seg.isNotEmpty && seg[0] is String) {
            buf.write(seg[0]);
          }
        }
        final out = buf.toString();
        if (out.trim().isNotEmpty) return out;
      }
      throw StateError('translate: unexpected response shape');
    } catch (e) {
      debugPrint('TranslationService.translate failed: $e');
      rethrow;
    }
  }
}
