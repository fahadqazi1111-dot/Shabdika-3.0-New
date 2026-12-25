// ignore_for_file: use_build_context_synchronously

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/commerce_models.dart';
import '../../services/auth_service.dart';
import '../../services/coin_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import 'shop_product_detail_sheet.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — The Shabdika Shop (premium marketplace)
//
// A premium marketplace grid inside Shabdika, backed by the deployed
// shop_products table + shop_list_product_wallet RPC:
//   • Browse every listed product (image, title, price, store)
//   • Tapping a product opens the detail sheet (ShopProductDetailSheet) with
//     the COMPLETE image at its original proportions — never cropped
//   • "Buy Now" opens the seller's purchase link
//   • Search + sort on top of the All / My Listings filters
//   • Sellers list their own products for a coin listing fee (default 100
//     coins, admin-managed via v3_settings.shop_listing_coins)
// ═══════════════════════════════════════════════════════════════════════════

class ShopScreen extends StatefulWidget {
  const ShopScreen({super.key});

  @override
  State<ShopScreen> createState() => _ShopScreenState();
}

class _ShopScreenState extends State<ShopScreen> {
  List<ShopProduct>? _products;
  bool _loading = true;
  int _myBalance = 0;
  int _fee = 100;
  String? _filter; // null = all, 'mine' = my listings
  String _query = ''; // search text (title / store / description)
  String _sort = 'new'; // 'new' | 'price_asc' | 'price_desc'

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final products = _filter == 'mine'
        ? await CoinService.instance.loadMyShopProducts()
        : await CoinService.instance.loadShopProducts();
    final fee = await CoinService.instance.loadShopListingFee();
    final wallet = await CoinService.instance.loadWallet();
    if (!mounted) return;
    setState(() {
      _products = products;
      _fee = fee;
      // rev 21 — mode-aware: demo mode spends the demo wallet.
      if (wallet != null) {
        _myBalance = CoinService.instance.spendableBalanceOf(wallet);
      }
      _loading = false;
    });
  }

  void _toast(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.redAccent : AppConstants.inkColor,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));
  }

  Future<void> _openProduct(ShopProduct p) async {
    final url = Uri.tryParse(p.buyUrl);
    if (url == null || !(url.scheme == 'http' || url.scheme == 'https')) {
      _toast('This product has an invalid purchase link', error: true);
      return;
    }
    try {
      final ok = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!ok) _toast('Could not open the store link', error: true);
    } catch (_) {
      _toast('Could not open the store link', error: true);
    }
  }

  /// The products the grid should render after search + sort are applied.
  List<ShopProduct> get _visibleProducts {
    var list = _products ?? const <ShopProduct>[];
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list
          .where((p) =>
              p.title.toLowerCase().contains(q) ||
              p.storeName.toLowerCase().contains(q) ||
              (p.description ?? '').toLowerCase().contains(q))
          .toList();
    }
    if (_sort == 'price_asc') {
      list = [...list]..sort((a, b) => a.priceValue.compareTo(b.priceValue));
    } else if (_sort == 'price_desc') {
      list = [...list]..sort((a, b) => b.priceValue.compareTo(a.priceValue));
    }
    return list; // 'new' keeps the DB's created_at DESC order
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final w = MediaQuery.of(context).size.width;
    final crossAxis = w > 900 ? 4 : (w > 600 ? 3 : 2);

    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.bg,
        elevation: 0,
        title: Row(children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                  colors: [Color(0xFFFFC107), Color(0xFFFFD54F)]),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.storefront_rounded,
                color: Colors.black87, size: 19),
          ),
          const SizedBox(width: 10),
          Text('Shabdika Shop',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 21, fontWeight: FontWeight.bold, color: col.text)),
        ]),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(99),
              border:
                  Border.all(color: AppConstants.goldColor.withOpacity(0.4)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.monetization_on_rounded,
                  size: 15, color: AppConstants.goldColor),
              const SizedBox(width: 5),
              Text('$_myBalance',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: col.text)),
            ]),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppConstants.goldColor,
        foregroundColor: Colors.black,
        elevation: 4,
        onPressed: _openSellSheet,
        icon: const Icon(Icons.add_business_rounded, size: 20),
        label: Text('Sell a Product',
            style:
                GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 13.5)),
      ),
      body: Column(children: [
        // Search
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            onChanged: (v) => setState(() => _query = v),
            style: GoogleFonts.dmSans(color: col.text, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Search products or stores…',
              hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 13.5),
              prefixIcon:
                  const Icon(Icons.search_rounded, size: 20, color: Colors.grey),
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            ),
          ),
        ),
        // Filter + sort chips (horizontally scrollable — never overflows)
        SizedBox(
          height: 42,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
            child: Row(children: [
              _filterChip(col, 'All Products', null),
              const SizedBox(width: 8),
              _filterChip(col, 'My Listings', 'mine'),
              const SizedBox(width: 12),
              Container(
                  width: 1, height: 20, color: col.border),
              const SizedBox(width: 12),
              _sortChip(col, 'Newest', 'new'),
              const SizedBox(width: 8),
              _sortChip(col, 'Price ↑', 'price_asc'),
              const SizedBox(width: 8),
              _sortChip(col, 'Price ↓', 'price_desc'),
            ]),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(
                  child:
                      CircularProgressIndicator(color: AppConstants.goldColor))
              : _visibleProducts.isEmpty
                  ? _buildEmpty(col)
                  : RefreshIndicator(
                      color: AppConstants.goldColor,
                      onRefresh: _load,
                      child: GridView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: crossAxis,
                          childAspectRatio: 0.66,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                        ),
                        itemCount: _visibleProducts.length,
                        itemBuilder: (ctx, i) =>
                            _buildProductCard(col, _visibleProducts[i]),
                      ),
                    ),
        ),
      ]),
    );
  }

  Widget _filterChip(AppColors col, String label, String? value) {
    final sel = _filter == value;
    return GestureDetector(
      onTap: () {
        setState(() => _filter = value);
        _load();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: sel ? AppConstants.goldColor.withOpacity(0.15) : col.surface,
          borderRadius: BorderRadius.circular(99),
          border:
              Border.all(color: sel ? AppConstants.goldColor : col.border),
        ),
        child: Text(label,
            style: GoogleFonts.dmSans(
                fontSize: 12.5,
                fontWeight: sel ? FontWeight.bold : FontWeight.w500,
                color: sel ? col.text : col.muted)),
      ),
    );
  }

  Widget _sortChip(AppColors col, String label, String value) {
    final sel = _sort == value;
    return GestureDetector(
      onTap: () => setState(() => _sort = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: sel ? col.ink.withOpacity(0.10) : col.surface,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: sel ? col.ink : col.border),
        ),
        child: Text(label,
            style: GoogleFonts.dmSans(
                fontSize: 11.5,
                fontWeight: sel ? FontWeight.bold : FontWeight.w500,
                color: sel ? col.ink : col.muted)),
      ),
    );
  }

  Widget _buildEmpty(AppColors col) {
    return ListView(
      children: [
        const SizedBox(height: 60),
        Center(
          child: Column(children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppConstants.goldColor.withOpacity(0.10),
                border:
                    Border.all(color: AppConstants.goldColor.withOpacity(0.4)),
              ),
              child: const Icon(Icons.storefront_rounded,
                  size: 38, color: AppConstants.goldColor),
            ),
            const SizedBox(height: 16),
            Text(
                _filter == 'mine'
                    ? (_query.isEmpty
                        ? 'You have no listings yet'
                        : 'No matching listings')
                    : (_query.isEmpty
                        ? 'The shop shelves are empty'
                        : 'Nothing found'),
                style: GoogleFonts.playfairDisplay(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 6),
            Text(
              _filter == 'mine'
                  ? (_query.isEmpty
                      ? 'Tap "Sell a Product" to list your first item'
                      : 'Try a different search term')
                  : (_query.isEmpty
                      ? 'Be the first to list a product for the community'
                      : 'Try a different search term or clear the filters'),
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted),
            ),
          ]),
        ),
      ],
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PRODUCT CARD — premium rounded-2xl tile. The image ALWAYS renders with
  // BoxFit.contain inside a fixed-height, subtly-tinted container, so the
  // complete picture is visible at its original proportions (the old
  // BoxFit.cover cropped tall product photos top/bottom).
  // ─────────────────────────────────────────────────────────────────────────
  Widget _buildProductCard(AppColors col, ShopProduct p) {
    return GestureDetector(
      onTap: () {
        ShopProductDetailSheet.show(context, p);
      },
      child: Container(
        decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: col.border),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(0.06),
                blurRadius: 14,
                offset: const Offset(0, 4)),
          ],
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          // Image — fixed height, contain, subtle background.
          SizedBox(
            height: 150,
            width: double.infinity,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  color: col.inputFill,
                  padding: const EdgeInsets.all(10),
                  child: p.imageUrl != null
                      ? Image.network(
                          p.imageUrl!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Icon(
                              Icons.image_rounded,
                              color: Colors.grey,
                              size: 34),
                          loadingBuilder: (ctx, child, progress) =>
                              progress == null
                                  ? child
                                  : const Center(
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: AppConstants.goldColor)),
                        )
                      : const Icon(Icons.image_rounded,
                          color: Colors.grey, size: 34),
                ),
                if (p.isSoldOut)
                  Container(
                    color: Colors.black.withOpacity(0.45),
                    alignment: Alignment.center,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text('SOLD OUT',
                          style: GoogleFonts.dmSans(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                              letterSpacing: 1)),
                    ),
                  ),
              ],
            ),
          ),
          // Body — title, store, then price + Buy pinned to the bottom.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: col.text,
                          height: 1.25)),
                  const SizedBox(height: 5),
                  Row(children: [
                    const Icon(Icons.storefront_rounded,
                        size: 11, color: Colors.grey),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                          p.storeName.isEmpty
                              ? 'Shabdika Store'
                              : p.storeName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.dmSans(
                              fontSize: 10.5, color: col.muted)),
                    ),
                  ]),
                  const Spacer(),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Price — the hero of the card.
                      Expanded(
                        child: Text(p.priceText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.dmSans(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: AppConstants.goldColor)),
                      ),
                      // Buy affordance.
                      GestureDetector(
                        onTap: p.isSoldOut ? null : () => _openProduct(p),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: p.isSoldOut
                                ? Colors.grey.shade400
                                : AppConstants.goldColor,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(p.isSoldOut
                                  ? Icons.do_not_disturb_rounded
                                  : Icons.open_in_new_rounded,
                                  size: 12,
                                  color: p.isSoldOut
                                      ? Colors.white
                                      : Colors.black),
                              const SizedBox(width: 4),
                              Text(p.isSoldOut ? 'Sold' : 'Buy',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: p.isSoldOut
                                          ? Colors.white
                                          : Colors.black)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ]),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SELL A PRODUCT — coin listing-fee flow
  // ─────────────────────────────────────────────────────────────────────────

  void _openSellSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SellProductSheet(
        myBalance: _myBalance,
        fee: _fee,
        onListed: _load,
      ),
    );
  }
}

class _SellProductSheet extends StatefulWidget {
  final int myBalance;
  final int fee;
  final VoidCallback onListed;

  const _SellProductSheet(
      {required this.myBalance, required this.fee, required this.onListed});

  @override
  State<_SellProductSheet> createState() => _SellProductSheetState();
}

class _SellProductSheetState extends State<_SellProductSheet> {
  final _titleCtrl = TextEditingController();
  final _shopCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  String _currency = 'USD';
  XFile? _image;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Pre-fill the store name from the seller's display name.
    final user = AuthService.instance.currentProfile;
    if (user != null && _shopCtrl.text.isEmpty) {
      _shopCtrl.text = "${user.name}'s Store";
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _shopCtrl.dispose();
    _descCtrl.dispose();
    _priceCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(source: ImageSource.gallery, imageQuality: 82);
      if (picked != null) {
        setState(() => _image = picked);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open the gallery'),
            behavior: SnackBarBehavior.floating));
      }
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final title = _titleCtrl.text.trim();
    final shop = _shopCtrl.text.trim();
    final price = double.tryParse(_priceCtrl.text.trim());
    final url = _urlCtrl.text.trim();

    if (title.isEmpty) return _fail('Product title is required');
    if (shop.isEmpty) return _fail('Shop name is required');
    if (price == null || price <= 0) return _fail('Enter a valid price');
    if (url.isEmpty ||
        !(url.startsWith('http://') || url.startsWith('https://'))) {
      return _fail('Purchase link must start with http:// or https://');
    }
    if (_image == null) return _fail('Pick a product image');
    if (widget.myBalance < widget.fee) {
      return _fail(
          'You need ${widget.fee} coins to list — visit your wallet to buy more');
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    final error = await CoinService.instance.createShopProduct(
      title: title,
      storeName: shop,
      description: _descCtrl.text.trim().isEmpty ? null : _descCtrl.text.trim(),
      image: File(_image!.path),
      price: price,
      currency: _currency,
      buyUrl: url,
    );
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _submitting = false;
        _error = error;
      });
      return;
    }
    Navigator.of(context).pop();
    widget.onListed();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          'Product listed in the Shabdika Shop (${widget.fee} coins charged)!'),
      backgroundColor: Colors.green,
      behavior: SnackBarBehavior.floating,
    ));
  }

  void _fail(String msg) {
    setState(() => _error = msg);
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.88),
        decoration: BoxDecoration(
          color: col.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 28),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                          color: col.border,
                          borderRadius: BorderRadius.circular(2))),
                ),
                const SizedBox(height: 14),
                Text('List a Product',
                    style: GoogleFonts.playfairDisplay(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                Text(
                    'Listing fee: ${widget.fee} coins • Your balance: ${widget.myBalance} coins',
                    style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
                const SizedBox(height: 16),
                // Image picker
                GestureDetector(
                  onTap: _pickImage,
                  child: Container(
                    height: 110,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: col.inputFill,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: col.border),
                    ),
                    child: _image == null
                        ? Center(
                            child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                              const Icon(Icons.add_photo_alternate_rounded,
                                  color: Colors.grey, size: 22),
                              const SizedBox(width: 8),
                              Text('Add a product image',
                                  style: GoogleFonts.dmSans(
                                      fontSize: 12.5, color: col.muted)),
                            ]))
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(13),
                            child: Stack(fit: StackFit.expand, children: [
                              Image.file(File(_image!.path), fit: BoxFit.contain),
                              Positioned(
                                top: 6,
                                right: 6,
                                child: GestureDetector(
                                  onTap: () => setState(() => _image = null),
                                  child: Container(
                                    decoration: const BoxDecoration(
                                        color: Colors.black54,
                                        shape: BoxShape.circle),
                                    child: const Icon(Icons.close_rounded,
                                        size: 16, color: Colors.white),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                  ),
                ),
                const SizedBox(height: 12),
                _field(_titleCtrl, 'Product name'),
                const SizedBox(height: 10),
                _field(_shopCtrl, 'Shop name'),
                const SizedBox(height: 10),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    child: TextField(
                      controller: _priceCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                          decimal: true),
                      style: GoogleFonts.dmSans(color: col.text),
                      decoration: InputDecoration(
                          labelText: 'Price',
                          labelStyle:
                              GoogleFonts.dmSans(color: col.muted)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // Currency selector
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: col.inputFill,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: col.border),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _currency,
                        items: const [
                          DropdownMenuItem(value: 'USD', child: Text('USD \$')),
                          DropdownMenuItem(value: 'INR', child: Text('INR ₹')),
                        ],
                        onChanged: (v) =>
                            setState(() => _currency = v ?? 'USD'),
                      ),
                    ),
                  ),
                ]),
                const SizedBox(height: 10),
                _field(_descCtrl, 'Description (optional)', maxLines: 2),
                const SizedBox(height: 10),
                _field(_urlCtrl, 'Purchase URL (https://...)'),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!,
                        style: GoogleFonts.dmSans(
                            fontSize: 12, color: Colors.redAccent)),
                  ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16)),
                    ),
                    onPressed: _submitting ? null : _submit,
                    icon: _submitting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.black))
                        : const Icon(Icons.storefront_rounded, size: 19),
                    label: Text('List for ${widget.fee} coins',
                        style: GoogleFonts.dmSans(
                            fontWeight: FontWeight.bold, fontSize: 14)),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Listings stay visible for 90 days. The fee is charged from your coin wallet when you publish.',
                  style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted),
                ),
              ]),
        ),
      ),
    );
  }

  Widget _field(TextEditingController ctrl, String hint, {int maxLines = 1}) {
    final col = AppColors.of(context);
    return TextField(
      controller: ctrl,
      maxLines: maxLines,
      style: GoogleFonts.dmSans(color: col.text),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.dmSans(color: col.muted, fontSize: 13.5),
      ),
    );
  }
}
