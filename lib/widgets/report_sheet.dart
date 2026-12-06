// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/chat_service.dart';
import '../utils/app_theme.dart';
import '../utils/constants.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — reusable "Report content" bottom sheet (Phase 2 safety).
///
/// Usage:
///   await showReportSheet(context,
///       targetType: 'user', targetId: uid, targetLabel: '@username');
/// Returns true when a report was submitted.
/// ─────────────────────────────────────────────────────────────────────────

const List<(String, String)> kReportReasons = [
  ('spam', 'Spam or scam'),
  ('abuse', 'Abusive content'),
  ('harassment', 'Harassment or bullying'),
  ('sexual', 'Sexual content'),
  ('violence', 'Violence or threats'),
  ('other', 'Something else'),
];

Future<bool> showReportSheet(
  BuildContext context, {
  required String targetType,
  required String targetId,
  String? targetLabel,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ReportSheet(
      targetType: targetType,
      targetId: targetId,
      targetLabel: targetLabel,
    ),
  );
  return result == true;
}

class _ReportSheet extends StatefulWidget {
  final String targetType;
  final String targetId;
  final String? targetLabel;

  const _ReportSheet({
    required this.targetType,
    required this.targetId,
    this.targetLabel,
  });

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  String? _reason;
  final TextEditingController _details = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_reason == null || _submitting) return;
    setState(() => _submitting = true);
    try {
      await ChatService.instance.reportContent(
        targetType: widget.targetType,
        targetId: widget.targetId,
        reason: _reason!,
        details: _details.text.trim().isEmpty ? null : _details.text.trim(),
      );
      if (mounted) {
        Navigator.pop(context, true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Report submitted. Team Shabdika will review it.',
                style: GoogleFonts.dmSans()),
            backgroundColor: AppConstants.inkColor,
          ),
        );
      }
    } on ChatException catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(e.message, style: GoogleFonts.dmSans()),
              backgroundColor: Colors.redAccent),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: col.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Report ${widget.targetLabel ?? 'content'}',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold, color: col.text),
              ),
              const SizedBox(height: 4),
              Text('Why are you reporting this?',
                  style: GoogleFonts.dmSans(
                      fontSize: 13, color: col.subtext)),
              const SizedBox(height: 14),
              ...kReportReasons.map(_reasonTile),
              const SizedBox(height: 10),
              TextField(
                controller: _details,
                maxLines: 2,
                maxLength: 500,
                style: GoogleFonts.dmSans(fontSize: 14, color: col.text),
                decoration: InputDecoration(
                  hintText: 'Additional details (optional)',
                  hintStyle: GoogleFonts.dmSans(
                      fontSize: 13, color: col.subtext),
                  filled: true,
                  fillColor: col.inputFill,
                  counterText: '',
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: col.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: AppConstants.inkColor),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  onPressed: _reason == null || _submitting ? null : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: _submitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : Text('Submit report',
                          style: GoogleFonts.dmSans(
                              fontWeight: FontWeight.bold, fontSize: 14.5)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _reasonTile((String, String) item) {
    final col = AppColors.of(context);
    final selected = _reason == item.$1;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => _reason = item.$1),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppConstants.inkColor.withValues(alpha: 0.08)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: selected ? AppConstants.inkColor : col.border),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 18,
              color: selected ? AppConstants.inkColor : col.subtext,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(item.$2,
                  style: GoogleFonts.dmSans(
                      fontSize: 14,
                      color: col.text,
                      fontWeight:
                          selected ? FontWeight.bold : FontWeight.w500)),
            ),
          ],
        ),
      ),
    );
  }
}
