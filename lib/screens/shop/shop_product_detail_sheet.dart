// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/commerce_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — Shop product detail bottom sheet
//
// Opens when a product card is tapped. Shows the COMPLETE product image at
// its original proportions (BoxFit.contain — never cropped), the full title
// and description, the price, the store name and a styled "Buy Now" button
// that opens the seller's purchase link with url_launcher.
// ═══════════════════════════════════════════════════════════════════════════

class ShopProductDetailSheet extends StatelessWidget {
  final ShopProduct product;
  final VoidCallback? onBuyFailed;

  const ShopProductDetailSheet({super.key, required this.product, this.onBuyFailed});

  /// Opens the detail sheet for [product].
  static Future<void> show(BuildContext context, ShopProduct product) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ShopProductDetailSheet(product: product),
    );
  }

  Future<void> _buy(BuildContext context) async {
    final url = Uri.tryParse(product.buyUrl);
    if (url == null || !(url.scheme == 'http' || url.scheme == 'https')) {
      onBuyFailed?.call();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('This product has an invalid purchase link'),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }
    try {
      final ok = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!ok) {
        onBuyFailed?.call();
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not open the store link'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (_) {
      onBuyFailed?.call();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not open the store link'),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final maxImageHeight = MediaQuery.of(context).size.height * 0.38;
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.9),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  // Complete image, original proportions — BoxFit.contain on a
                  // subtle background so nothing is ever cropped top/bottom.
                  Container(
                    width: double.infinity,
                    constraints: BoxConstraints(maxHeight: maxImageHeight),
                    color: col.inputFill,
                    child: product.imageUrl != null
                        ? InteractiveViewer(
                            maxScale: 3,
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Image.network(
                                product.imageUrl!,
                                fit: BoxFit.contain,
                                errorBuilder: (_, __, ___) => SizedBox(
                                  height: 160,
                                  child: Icon(Icons.image_rounded,
                                      color: Colors.grey, size: 56),
                                ),
                                loadingBuilder: (ctx, child, progress) =>
                                    progress == null
                                        ? child
                                        : SizedBox(
                                            height: 180,
                                            child: const Center(
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: AppConstants
                                                            .goldColor)),
                                          ),
                              ),
                            ),
                          )
                        : SizedBox(
                            height: 160,
                            child: Icon(Icons.image_rounded,
                                color: Colors.grey, size: 56),
                          ),
                  ),
                  Positioned(
                    top: 12,
                    right: 12,
                    child: GestureDetector(
                      onTap: () => Navigator.of(context).pop(),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.45),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.close_rounded,
                            color: Colors.white, size: 18),
                      ),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Price — the hero of the detail view.
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(
                            color:
                                AppConstants.goldColor.withValues(alpha: 0.4)),
                      ),
                      child: Text(product.priceText,
                          style: GoogleFonts.dmSans(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: col.text)),
                    ),
                    const SizedBox(height: 12),
                    Text(product.title,
                        style: GoogleFonts.dmSans(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: col.text)),
                    const SizedBox(height: 8),
                    // Store name
                    Row(
                      children: [
                        const Icon(Icons.storefront_rounded,
                            size: 14, color: AppConstants.goldColor),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                              product.storeName.isEmpty
                                  ? 'Shabdika Store'
                                  : product.storeName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.dmSans(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: col.muted)),
                        ),
                      ],
                    ),
                    if (product.description != null &&
                        product.description!.trim().isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(product.description!,
                          style: GoogleFonts.dmSans(
                              fontSize: 13.5,
                              height: 1.6,
                              color: col.subtext)),
                    ],
                    const SizedBox(height: 20),
                    // Styled Buy Now button
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: product.isSoldOut
                              ? Colors.grey.shade400
                              : AppConstants.goldColor,
                          foregroundColor: product.isSoldOut
                              ? Colors.white
                              : Colors.black,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        onPressed:
                            product.isSoldOut ? null : () => _buy(context),
                        icon: Icon(product.isSoldOut
                            ? Icons.do_not_disturb_rounded
                            : Icons.open_in_new_rounded,
                            size: 19),
                        label: Text(
                          product.isSoldOut
                              ? 'Sold Out'
                              : 'Buy Now — opens seller store',
                          style: GoogleFonts.dmSans(
                              fontWeight: FontWeight.bold, fontSize: 14.5),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Center(
                      child: Text(
                        'You complete the purchase on the seller\'s site — '
                        'Shabdika never handles your payment.',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: col.muted),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
