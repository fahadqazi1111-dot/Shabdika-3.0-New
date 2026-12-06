// ignore_for_file: use_build_context_synchronously

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/commerce_models.dart';
import '../../services/supabase_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import '../../utils/time_util.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Shop Products Management
//
// Wired to the deployed shop admin RPCs:
//   • admin_list_shop_products()  — every listing (active or not)
//   • admin_upsert_shop_product() — add new admin listings (p_id = null,
//     NO coin listing fee — that fee only lives in the user-facing
//     shop_list_product_wallet RPC) / edit / restore listings
//   • admin_delete_shop_product() — remove a listing permanently
//   • the coin listing fee lives in v3_settings.shop_listing_coins
//     (editable from Coin Store Management — mirrored here for quick access)
//   • product images upload to the same shop storage pattern the user-facing
//     listing flow uses: bucket post_media, path shop/products/<owner>
//     (see CoinService.createShopProduct) — admin products therefore appear
//     in the same shop grid.
// ═══════════════════════════════════════════════════════════════════════════

class ShopProductsAdminPage extends StatefulWidget {
  const ShopProductsAdminPage({super.key});

  @override
  State<ShopProductsAdminPage> createState() => _ShopProductsAdminPageState();
}

class _ShopProductsAdminPageState extends State<ShopProductsAdminPage> {
  List<ShopProduct>? _products;
  bool _loading = true;
  int _fee = 100;
  String? _busyId;
  final _sb = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await _sb.rpc('admin_list_shop_products');
      final fee = await SupabaseService.instance.getShopListingFee();
      if (!mounted) return;
      setState(() {
        _products = (rows as List)
            .map((r) => ShopProduct.fromSupabase(Map<String, dynamic>.from(r)))
            .toList();
        _fee = fee;
        _loading = false;
      });
    } catch (e) {
      debugPrint('ShopProductsAdmin load: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  Future<void> _editProduct(ShopProduct p) async {
    final titleCtrl = TextEditingController(text: p.title);
    final descCtrl = TextEditingController(text: p.description ?? '');
    final priceCtrl = TextEditingController(text: p.priceValue.toString());
    final labelCtrl = TextEditingController(text: p.priceLabel ?? '');
    final buyCtrl = TextEditingController(text: p.buyUrl);
    final storeCtrl = TextEditingController(text: p.storeName);
    final sortCtrl = TextEditingController(text: '100');
    bool active = p.isActive;
    bool soldOut = p.isSoldOut;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text('Edit "${p.title}"',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 18, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(labelText: 'Title')),
              const SizedBox(height: 10),
              TextField(
                  controller: storeCtrl,
                  decoration: const InputDecoration(labelText: 'Store name')),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: TextField(
                      controller: priceCtrl,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Price value')),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                      controller: labelCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Price label')),
                ),
              ]),
              const SizedBox(height: 10),
              TextField(
                  controller: buyCtrl,
                  decoration:
                      const InputDecoration(labelText: 'Purchase URL')),
              const SizedBox(height: 10),
              TextField(
                  controller: descCtrl,
                  maxLines: 2,
                  decoration:
                      const InputDecoration(labelText: 'Description')),
              const SizedBox(height: 10),
              TextField(
                  controller: sortCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Sort order')),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Active', style: GoogleFonts.dmSans(fontSize: 14)),
                value: active,
                activeColor: AppConstants.goldColor,
                onChanged: (v) => setD(() => active = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title:
                    Text('Sold out', style: GoogleFonts.dmSans(fontSize: 14)),
                value: soldOut,
                activeColor: Colors.redAccent,
                onChanged: (v) => setD(() => soldOut = v),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.black),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true) return;

    setState(() => _busyId = p.id);
    try {
      await _sb.rpc('admin_upsert_shop_product', params: {
        'p_id': p.id,
        'p_title': titleCtrl.text.trim(),
        'p_description': descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
        'p_price_label': labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
        'p_price_value': double.tryParse(priceCtrl.text.trim()) ?? 0,
        'p_image_url': p.imageUrl,
        'p_buy_url': buyCtrl.text.trim(),
        'p_is_active': active,
        'p_is_sold_out': soldOut,
        'p_sort': int.tryParse(sortCtrl.text.trim()) ?? 100,
        'p_currency': p.currency,
        'p_store_name': storeCtrl.text.trim(),
      });
      _toast('Listing updated');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Admin "Add Product" — a brand-new listing created directly by the
  /// admin. Saved through admin_upsert_shop_product with p_id = null
  /// (no coin listing fee — that fee is only charged by the user-facing
  /// shop_list_product_wallet RPC). Image uploads reuse the exact shop
  /// storage pattern (bucket post_media, path shop/products/<owner>), so
  /// admin products appear in the same shop grid.
  Future<void> _addProduct() async {
    final titleCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final storeCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final buyCtrl = TextEditingController();
    final sortCtrl = TextEditingController(text: '100');
    String currency = 'INR';
    File? imageFile;
    bool active = true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Future<void> pickImage() async {
            final picked = await ImagePicker().pickImage(
              source: ImageSource.gallery,
              maxWidth: 1440,
              imageQuality: 88,
            );
            if (picked == null) return;
            setD(() => imageFile = File(picked.path));
          }

          return AlertDialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text('Add Product',
                style: GoogleFonts.playfairDisplay(
                    fontSize: 19, fontWeight: FontWeight.bold)),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  // ── Image picker (same storage pattern as user listings) ──
                  GestureDetector(
                    onTap: pickImage,
                    child: Container(
                      height: 110,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: _pickerFill(),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: AppConstants.goldColor
                                .withValues(alpha: 0.4)),
                      ),
                      child: imageFile != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.file(imageFile!,
                                  fit: BoxFit.cover))
                          : Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.add_photo_alternate_rounded,
                                    color: AppConstants.goldColor, size: 28),
                                const SizedBox(height: 6),
                                Text('Pick product image',
                                    style: GoogleFonts.dmSans(
                                        fontSize: 11.5, color: Colors.grey)),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                      controller: titleCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Title')),
                  const SizedBox(height: 10),
                  TextField(
                      controller: storeCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Store name')),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: TextField(
                          controller: priceCtrl,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(
                              labelText: 'Price value')),
                    ),
                    const SizedBox(width: 10),
                    // Currency selector — price label is composed the same
                    // way the user listing flow does it (CoinService).
                    Expanded(
                      child: SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'INR', label: Text('₹ INR')),
                          ButtonSegment(value: 'USD', label: Text('\$ USD')),
                        ],
                        selected: {currency},
                        onSelectionChanged: (s) =>
                            setD(() => currency = s.first),
                        style: ButtonStyle(
                          textStyle: WidgetStatePropertyAll(
                              GoogleFonts.dmSans(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    'Price label (auto-composed): ${_composePriceLabel(currency, double.tryParse(priceCtrl.text) ?? 0)}',
                    style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: AppConstants.goldColor,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                      controller: buyCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Purchase URL (store link)')),
                  const SizedBox(height: 10),
                  TextField(
                      controller: descCtrl,
                      maxLines: 2,
                      decoration:
                          const InputDecoration(labelText: 'Description')),
                  const SizedBox(height: 10),
                  TextField(
                      controller: sortCtrl,
                      keyboardType: TextInputType.number,
                      decoration:
                          const InputDecoration(labelText: 'Sort order')),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Active',
                        style: GoogleFonts.dmSans(fontSize: 14)),
                    value: active,
                    activeColor: AppConstants.goldColor,
                    onChanged: (v) => setD(() => active = v),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Admin-created products carry no coin listing fee.',
                    style: GoogleFonts.dmSans(
                        fontSize: 10.5,
                        color: Colors.grey,
                        fontStyle: FontStyle.italic),
                  ),
                ]),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppConstants.goldColor,
                    foregroundColor: Colors.black),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Publish Product'),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || !mounted) return;

    final title = titleCtrl.text.trim();
    final buyUrl = buyCtrl.text.trim();
    final price = double.tryParse(priceCtrl.text.trim());
    if (title.isEmpty || buyUrl.isEmpty || price == null || price < 0) {
      _toast('Title, purchase URL and a valid price are required', error: true);
      return;
    }

    // Price label — composed exactly like the user listing flow does it.
    final priceLabel = _composePriceLabel(currency, price);

    setState(() => _busyId = 'new');
    String? imageUrl;
    if (imageFile != null) {
      try {
        final owner =
            _sb.auth.currentUser?.id ?? 'admin';
        imageUrl = await SupabaseService.instance.uploadMedia(
          file: imageFile!,
          path: 'shop/products/$owner',
          bucket: 'post_media',
        );
      } catch (e) {
        debugPrint('ShopProductsAdmin image upload: $e');
        _toast('Image upload failed — publishing without an image');
      }
    }

    try {
      await _sb.rpc('admin_upsert_shop_product', params: {
        'p_id': null,
        'p_title': title,
        'p_description':
            descCtrl.text.trim().isEmpty ? null : descCtrl.text.trim(),
        'p_price_label': priceLabel,
        'p_price_value': price,
        'p_image_url': imageUrl,
        'p_buy_url': buyUrl,
        'p_is_active': active,
        'p_is_sold_out': false,
        'p_sort': int.tryParse(sortCtrl.text.trim()) ?? 100,
        'p_currency': currency,
        'p_store_name': storeCtrl.text.trim(),
      });
      _toast('Product published — it is live in the shop grid');
      await _load();
    } catch (e) {
      _toast('Publish failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Same price-label composition the shop uses (CoinService.createShopProduct):
  /// USD → \$12.34, INR → ₹1234.
  String _composePriceLabel(String currency, double price) {
    if (currency == 'USD') return '\$${price.toStringAsFixed(2)}';
    return '₹${price.toStringAsFixed(0)}';
  }

  Color _pickerFill() => AppColors.of(context).inputFill;

  Future<void> _deleteProduct(ShopProduct p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Delete "${p.title}"?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(
            'The listing is removed permanently. The listing fee is not refunded automatically — refund manually via the wallet if needed.',
            style: GoogleFonts.dmSans(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _sb.rpc('admin_delete_shop_product', params: {'p_id': p.id});
      _toast('Listing deleted');
      _load();
    } catch (e) {
      _toast('Delete failed: $e', error: true);
    }
  }

  Future<void> _editFee() async {
    final ctrl = TextEditingController(text: '$_fee');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Listing fee (coins)',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: 'e.g. 100'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.goldColor,
                  foregroundColor: Colors.black),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final fee = int.tryParse(ctrl.text.trim());
    if (fee == null || fee < 0) {
      _toast('Enter a valid fee (0 or more)', error: true);
      return;
    }
    try {
      await _sb.rpc('admin_finance_settings_set',
          params: {'p_settings': {'shop_listing_coins': '$fee'}});
      _toast('Listing fee updated to $fee coins');
      _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Shabdika Shop Products',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('All listings — edit, remove violations, manage the listing fee',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
          const SizedBox(height: 10),
          Row(children: [
            SizedBox(
              height: 40,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.goldColor,
                  foregroundColor: Colors.black,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _addProduct,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text('Add Product',
                    style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold, fontSize: 12.5)),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: AppConstants.goldColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: AppConstants.goldColor.withOpacity(0.4)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.sell_rounded,
                    size: 16, color: AppConstants.goldColor),
                const SizedBox(width: 6),
                Text('Listing fee: $_fee coins',
                    style: GoogleFonts.dmSans(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
              ]),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _editFee,
              child: Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: col.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: col.border),
                ),
                child: Icon(Icons.edit_rounded, size: 16, color: col.subtext),
              ),
            ),
          ]),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : _products == null || _products!.isEmpty
                ? Center(
                    child: Text('No products listed yet',
                        style: GoogleFonts.dmSans(color: col.muted)))
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: _products!.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) =>
                        _buildProductRow(col, _products![i]),
                  ),
      ),
    ]);
  }

  Widget _buildProductRow(AppColors col, ShopProduct p) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: p.imageUrl != null
              ? Image.network(p.imageUrl!,
                  width: 52,
                  height: 52,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                      width: 52,
                      height: 52,
                      color: col.inputFill,
                      child: const Icon(Icons.image_rounded,
                          color: Colors.grey, size: 20)))
              : Container(
                  width: 52,
                  height: 52,
                  color: col.inputFill,
                  child: const Icon(Icons.image_rounded,
                      color: Colors.grey, size: 20)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(p.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
              ),
              const SizedBox(width: 6),
              if (!p.isActive)
                _pill(col, 'HIDDEN', Colors.orange)
              else if (p.isSoldOut)
                _pill(col, 'SOLD OUT', Colors.redAccent),
            ]),
            const SizedBox(height: 2),
            Text(
                '${p.storeName.isEmpty ? 'No store' : p.storeName} • ${p.priceText} • ${TimeUtil.formatRelative(p.createdAt)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
            Text(p.buyUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.dmSans(fontSize: 10, color: col.subtext)),
          ]),
        ),
        IconButton(
          icon: _busyId == p.id
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: _busyId == p.id ? null : () => _editProduct(p),
        ),
        IconButton(
          icon: const Icon(Icons.delete_outline_rounded, size: 20),
          color: Colors.red.shade400,
          onPressed: () => _deleteProduct(p),
        ),
      ]),
    );
  }

  Widget _pill(AppColors col, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 9,
              fontWeight: FontWeight.bold,
              color: color)),
    );
  }
}
