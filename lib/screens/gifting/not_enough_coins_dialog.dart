// ignore_for_file: use_build_context_synchronously

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — "Not enough coins" dialog
//
// Shared by the post gift sheet and the live/podcast gift sheet. Shown when
// the selected gift costs more than the wallet balance (checked client-side
// before sending, and again when the server rejects the spend). Offers a
// direct jump to the Coin Store (WalletScreen); returns true when the user
// chose to go there so the caller can refresh the balance on return.
// ═══════════════════════════════════════════════════════════════════════════

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../utils/constants.dart';
import 'wallet_screen.dart';

Future<bool> showNotEnoughCoinsDialog(
  BuildContext context, {
  required int balance,
  required int needed,
  String? giftLabel,
}) async {
  final missing = needed - balance;
  final goStore = await showDialog<bool>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [Color(0xFF4A145C), Color(0xFF6A0DAD)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: AppConstants.goldColor, width: 1.5),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withValues(alpha: 0.16),
              shape: BoxShape.circle,
              border: Border.all(
                  color: AppConstants.goldColor.withValues(alpha: 0.5)),
            ),
            child: const Icon(Icons.monetization_on_rounded,
                size: 34, color: AppConstants.goldColor),
          ),
          const SizedBox(height: 14),
          Text('Not Enough Coins',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                  color: Colors.white)),
          const SizedBox(height: 8),
          Text(
            giftLabel == null
                ? 'This gift needs $needed coins, but your balance is $balance — $missing more to go.'
                : '$giftLabel needs $needed coins, but your balance is $balance — $missing more to go.',
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
                fontSize: 13.5, color: Colors.white.withValues(alpha: 0.85)),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppConstants.goldColor,
                foregroundColor: const Color(0xFF3A2500),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.storefront_rounded, size: 20),
              label: Text('Go to Coin Store',
                  style: GoogleFonts.dmSans(
                      fontSize: 14, fontWeight: FontWeight.w800)),
            ),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Maybe later',
                style: GoogleFonts.dmSans(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
    ),
  );
  return goStore == true;
}
