import 'package:flutter/material.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Award certificate models.
///
/// • [CertificateTemplateConfig] — the visual recipe stored in
///   `certificate_templates.config` (jsonb). The renderer widget
///   (award_certificate_view.dart) turns this into the on-screen design.
///   All certificate wording is ENGLISH ONLY.
/// • [AwardCertificate] — one row of `award_certificates`: a certificate
///   auto-issued when an admin gives a monthly award.
/// ─────────────────────────────────────────────────────────────────────────

class CertificateTemplateConfig {
  final bool dark;
  final Color paperTop;
  final Color paperBottom;
  final Color headerTop;
  final Color headerBottom;
  final Color accent;
  final Color accentSoft;
  final Color titleColor;
  final Color textColor;
  final Color nameColor;
  final Color pillBg;
  final Color pillBorder;

  /// double | lace | columns | deco | ribbon
  final String frame;

  /// gold | laurel | medal | star | wax
  final String seal;

  /// feather | laurel | quill | star | trophy
  final String watermark;

  /// flourish | leaf | diamond | swirl | none
  final String corners;

  const CertificateTemplateConfig({
    required this.dark,
    required this.paperTop,
    required this.paperBottom,
    required this.headerTop,
    required this.headerBottom,
    required this.accent,
    required this.accentSoft,
    required this.titleColor,
    required this.textColor,
    required this.nameColor,
    required this.pillBg,
    required this.pillBorder,
    required this.frame,
    required this.seal,
    required this.watermark,
    required this.corners,
  });

  static Color _hex(String? value, String fallback) {
    Color parse(String hex) {
      var v = hex.trim().replaceFirst('#', '');
      if (v.length == 6) v = 'FF$v';
      final p = int.tryParse(v, radix: 16);
      return p == null ? const Color(0xFFD4A017) : Color(p);
    }

    if (value == null || value.trim().isEmpty) return parse(fallback);
    return parse(value);
  }

  /// Ivory Prestige look — used whenever no template is attached.
  static const CertificateTemplateConfig fallback = CertificateTemplateConfig(
    dark: false,
    paperTop: Color(0xFFFFFDF6),
    paperBottom: Color(0xFFF3E7CC),
    headerTop: Color(0xFF3B1E6E),
    headerBottom: Color(0xFF241047),
    accent: Color(0xFFD4A017),
    accentSoft: Color(0xFFB8860B),
    titleColor: Color(0xFF2A1450),
    textColor: Color(0xFF5F5233),
    nameColor: Color(0xFF8A6D1D),
    pillBg: Color(0xFFF7EFD9),
    pillBorder: Color(0xFFD4A017),
    frame: 'double',
    seal: 'gold',
    watermark: 'feather',
    corners: 'flourish',
  );

  factory CertificateTemplateConfig.fromMap(Map<String, dynamic> map) {
    String pick(String key, String fallback) =>
        (map[key] as String?)?.trim().isNotEmpty == true
            ? (map[key] as String).trim()
            : fallback;
    return CertificateTemplateConfig(
      dark: (map['dark'] as bool?) ?? false,
      paperTop: _hex(map['paperTop'] as String?, '#FFFDF6'),
      paperBottom: _hex(map['paperBottom'] as String?, '#F3E7CC'),
      headerTop: _hex(map['headerTop'] as String?, '#3B1E6E'),
      headerBottom: _hex(map['headerBottom'] as String?, '#241047'),
      accent: _hex(map['accent'] as String?, '#D4A017'),
      accentSoft: _hex(map['accentSoft'] as String?, '#B8860B'),
      titleColor: _hex(map['titleColor'] as String?, '#2A1450'),
      textColor: _hex(map['textColor'] as String?, '#5F5233'),
      nameColor: _hex(map['nameColor'] as String?, '#8A6D1D'),
      pillBg: _hex(map['pillBg'] as String?, '#F7EFD9'),
      pillBorder: _hex(map['pillBorder'] as String?, '#D4A017'),
      frame: pick('frame', 'double'),
      seal: pick('seal', 'gold'),
      watermark: pick('watermark', 'feather'),
      corners: pick('corners', 'flourish'),
    );
  }
}

class AwardCertificate {
  final String id;
  final String certificateCode;
  final String userUid;
  final String winnerName;
  final String? username;
  final String category;
  final String categoryLabel;
  final DateTime month;
  final int? points;
  final String? note;
  final String? templateId;
  final String? templateName;
  final CertificateTemplateConfig templateConfig;
  final DateTime? createdAt;

  const AwardCertificate({
    required this.id,
    required this.certificateCode,
    required this.userUid,
    required this.winnerName,
    required this.category,
    required this.categoryLabel,
    required this.month,
    required this.templateConfig,
    this.username,
    this.points,
    this.note,
    this.templateId,
    this.templateName,
    this.createdAt,
  });

  static const List<String> _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  String get monthLabel => '${_monthNames[month.month - 1]} ${month.year}';

  factory AwardCertificate.fromMap(Map<String, dynamic> map) {
    DateTime? parseDate(dynamic v) =>
        v == null ? null : DateTime.tryParse(v.toString());

    final tpl = map['certificate_templates'];
    Map<String, dynamic> tplMap = const {};
    if (tpl is Map) tplMap = Map<String, dynamic>.from(tpl);

    final rawConfig = tplMap['config'];
    final config = rawConfig is Map
        ? CertificateTemplateConfig.fromMap(Map<String, dynamic>.from(rawConfig))
        : CertificateTemplateConfig.fallback;

    final monthRaw = map['month'];
    final month = monthRaw is DateTime
        ? monthRaw
        : DateTime.tryParse(monthRaw?.toString() ?? '') ?? DateTime.now();

    return AwardCertificate(
      id: (map['id'] as String?) ?? '',
      certificateCode: (map['certificate_code'] as String?) ?? '',
      userUid: (map['user_uid'] as String?) ?? '',
      winnerName: (map['winner_name'] as String?) ?? 'Writer',
      username: map['username'] as String?,
      category: (map['category'] as String?) ?? '',
      categoryLabel: (map['category_label'] as String?) ?? 'Monthly Award',
      month: month,
      points: (map['points'] as num?)?.toInt(),
      note: (map['note'] as String?)?.trim().isEmpty == true
          ? null
          : (map['note'] as String?)?.trim(),
      templateId: tplMap['id'] as String? ?? map['template_id'] as String?,
      templateName: (tplMap['name'] as String?) ?? 'Ivory Prestige',
      templateConfig: config,
      createdAt: parseDate(map['created_at']),
    );
  }
}
