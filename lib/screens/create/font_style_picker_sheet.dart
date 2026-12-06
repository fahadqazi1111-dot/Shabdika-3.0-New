import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_font_controller.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

/// Task 58 — font style picker.
///
/// Lets the user pick an app-wide font (curated Google Fonts list). The
/// choice is applied instantly across the app, persisted on this device and
/// synced to `users.app_font_style` so it follows the account.
Future<void> showFontStylePicker(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const FontStylePickerSheet(),
  );
}

class FontStylePickerSheet extends StatelessWidget {
  const FontStylePickerSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final controller = AppFontController.instance;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.72,
      ),
      decoration: BoxDecoration(
        color: col.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: col.border, borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Text("Font style",
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(
                  "Pick how text looks across the whole app",
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.subtext),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              itemCount: AppFontController.availableFonts.length,
              itemBuilder: (context, i) {
                final fontName = AppFontController.availableFonts[i];
                final selected = controller.font == fontName;
                return GestureDetector(
                  onTap: () {
                    controller.setFont(fontName);
                    SupabaseService.instance.updateAppFontStyle(fontName);
                  },
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppConstants.goldColor.withValues(alpha: 0.10)
                          : col.card,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: selected
                              ? AppConstants.goldColor.withValues(alpha: 0.6)
                              : col.border.withValues(alpha: 0.6)),
                    ),
                    child: Row(
                      children: [
                        // Live preview of each font
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Where words become feelings',
                                style: AppFontController.resolveFont(
                                        fontName,
                                        fontSize: 15,
                                        color: col.text),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                fontName,
                                style: GoogleFonts.dmSans(
                                    fontSize: 11, color: col.subtext),
                              ),
                            ],
                          ),
                        ),
                        if (selected)
                          const Icon(Icons.check_circle_rounded,
                              color: AppConstants.goldColor, size: 22),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
