// ignore_for_file: use_build_context_synchronously

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/commerce_models.dart';
import '../../utils/app_theme.dart';
import '../../utils/constants.dart';
import 'coin_store_users_admin.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Shabdika 3.0 — ADMIN: Coin Store Management
//
// One centralized section for the entire coin economy, wired to the deployed
// admin RPCs:
//   • Gifts tab     — admin_upsert_gift / admin_delete_gift (coin_price,
//                     animation, sidebar placement, sort)
//   • Packs tab     — admin_upsert_coin_pack / admin_delete_coin_pack
//                     (coins, USD price, sort)
//   • Settings tab  — admin_finance_settings_set (USD value of one coin,
//                     creator commission %, shop listing fee, min withdrawal)
//   • Purchases tab — coin_purchases queue with approve / reject
// ═══════════════════════════════════════════════════════════════════════════

class CoinStoreAdminPage extends StatefulWidget {
  const CoinStoreAdminPage({super.key});

  @override
  State<CoinStoreAdminPage> createState() => _CoinStoreAdminPageState();
}

class _CoinStoreAdminPageState extends State<CoinStoreAdminPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 5, vsync: this);

  List<GiftItem>? _gifts;
  List<CoinPackage>? _packs;
  List<Map<String, dynamic>>? _purchases;
  Map<String, String> _settings = {};
  double _coinToUsd = 0.0108;
  bool _loading = true;
  String? _busyId;

  final _sb = Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _load();
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
  }

  Future<void> _load() async {
    try {
      // Explicit <dynamic> — the list mixes select() and rpc() builders whose
      // future-value types don't unify, so inference collapses to List<Object>
      // and Future.wait fails to compile (same fix as live_admin_page.dart).
      final rows = await Future.wait<dynamic>([
        _sb.from('gifts').select().order('sort', ascending: true),
        _sb.from('coin_packs').select().order('sort', ascending: true),
        // rev 2 — verified purchases via admin_list_store_purchases (adds
        // user info, Google order_id, verification/credit timestamps and
        // approved_by). Unverified 'pending' rows are NEVER listed here.
        _sb.rpc('admin_list_store_purchases', params: {
          'p_limit': 200,
          'p_statuses': ['verified', 'paid_not_credited'],
        }),
        _sb.from('v3_settings').select('key,value'),
      ]);
      final settingsMap = <String, String>{};
      for (final r in (rows[3] as List).cast<Map<String, dynamic>>()) {
        settingsMap[r['key'].toString()] = r['value']?.toString() ?? '';
      }
      if (!mounted) return;
      final usdRate =
          double.tryParse(settingsMap['finance_coin_to_usd'] ?? '') ?? 0.0108;
      setState(() {
        _gifts = (rows[0] as List)
            .map((r) => GiftItem.fromSupabase(Map<String, dynamic>.from(r)))
            .toList();
        _packs = (rows[1] as List)
            .map((r) =>
                CoinPackage.fromSupabase(Map<String, dynamic>.from(r), coinToUsd: usdRate))
            .toList();
        _purchases = (rows[2] as List)
            .map((r) => Map<String, dynamic>.from(r))
            .toList();
        _settings = settingsMap;
        _coinToUsd = usdRate;
        _loading = false;
      });
    } catch (e) {
      debugPrint('CoinStoreAdmin load: $e');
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

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Coin Store Management',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 20, fontWeight: FontWeight.bold, color: col.text)),
          const SizedBox(height: 2),
          Text('Gifts • coin packs • pricing & commission • purchases',
              style: GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
        ]),
      ),
      TabBar(
        controller: _tabs,
        isScrollable: true,
        labelColor: col.text,
        unselectedLabelColor: col.muted,
        indicatorColor: AppConstants.goldColor,
        labelStyle:
            GoogleFonts.dmSans(fontSize: 12.5, fontWeight: FontWeight.bold),
        tabs: const [
          Tab(text: 'Gifts'),
          Tab(text: 'Coin Packs'),
          Tab(text: 'Settings'),
          Tab(text: 'Purchases'),
          const Tab(text: 'Users'),
        ],
      ),
      Expanded(
        child: _loading
            ? const Center(
                child:
                    CircularProgressIndicator(color: AppConstants.goldColor))
            : TabBarView(
                controller: _tabs,
                children: [
                  _buildGiftsTab(col),
                  _buildPacksTab(col),
                  _buildSettingsTab(col),
                  _buildPurchasesTab(col),
                  // col is a runtime value — a const constructor call here
                  // is "not a constant expression" and breaks the release build.
                  CoinStoreUsersTab(col: col),
                ],
              ),
      ),
    ]);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // GIFTS
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildGiftsTab(AppColors col) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _AddButton(label: 'Add Gift', onTap: () => _editGift(null)),
        const SizedBox(height: 12),
        if (_gifts!.isEmpty)
          _emptyBox(col, 'No gifts yet — add the first one above')
        else
          ..._gifts!.map((g) => _buildGiftRow(col, g)),
      ],
    );
  }

  Widget _buildGiftRow(AppColors col, GiftItem g) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Text(g.emoji, style: const TextStyle(fontSize: 26)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(g.name,
                style: GoogleFonts.dmSans(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 2),
            Row(children: [
              const Icon(Icons.monetization_on_rounded,
                  size: 13, color: AppConstants.goldColor),
              const SizedBox(width: 4),
              Text('${g.coinCost} coins',
                  style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
              if (g.animation != null && g.animation!.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text('• ${g.animation}',
                    style: GoogleFonts.dmSans(fontSize: 10.5, color: col.muted)),
              ],
            ]),
          ]),
        ),
        _statusPill(col, g.isActive ? 'Active' : 'Hidden',
            g.isActive ? Colors.green : Colors.orange),
        IconButton(
          icon: _busyId == g.id
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: _busyId == g.id ? null : () => _editGift(g),
        ),
        IconButton(
          icon: const Icon(Icons.delete_rounded, size: 20),
          color: Colors.red.shade400,
          onPressed: () => _deleteGift(g),
        ),
      ]),
    );
  }

  Future<void> _editGift(GiftItem? existing) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final emojiCtrl = TextEditingController(text: existing?.emoji ?? '🎁');
    final priceCtrl =
        TextEditingController(text: existing != null ? '${existing.coinCost}' : '10');
    final animCtrl =
        TextEditingController(text: existing?.animation ?? '');
    final orderCtrl =
        TextEditingController(text: existing != null ? '${existing.sortOrder}' : '0');
    bool active = existing?.isActive ?? true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(existing == null ? 'Add Gift' : 'Edit Gift',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Gift name'),
              ),
              const SizedBox(height: 10),
              Row(children: [
                SizedBox(
                  width: 80,
                  child: TextField(
                    controller: emojiCtrl,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22),
                    decoration: const InputDecoration(labelText: 'Emoji'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'Coin price'),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              TextField(
                controller: animCtrl,
                decoration: const InputDecoration(
                    labelText: 'Animation (optional) — e.g. hearts, stars'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: orderCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Sort order'),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Active', style: GoogleFonts.dmSans(fontSize: 14)),
                value: active,
                activeColor: AppConstants.goldColor,
                onChanged: (v) => setD(() => active = v),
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

    final name = nameCtrl.text.trim();
    final price = int.tryParse(priceCtrl.text.trim());
    if (name.isEmpty || price == null || price < 1) {
      _toast('Name and a coin price of at least 1 are required', error: true);
      return;
    }
    setState(() => _busyId = existing?.id ?? 'new');
    try {
      await _sb.rpc('admin_upsert_gift', params: {
        'p_id': existing?.id,
        'p_name': name,
        'p_emoji': emojiCtrl.text.trim().isEmpty ? '🎁' : emojiCtrl.text.trim(),
        'p_coin_price': price,
        'p_animation':
            animCtrl.text.trim().isEmpty ? null : animCtrl.text.trim(),
        'p_is_active': active,
        'p_sort': int.tryParse(orderCtrl.text.trim()) ?? 0,
      });
      _toast(existing == null ? 'Gift added' : 'Gift updated');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _deleteGift(GiftItem g) async {
    final ok = await _confirmDelete(
        'Delete ${g.emoji} ${g.name}?',
        'Gifts already sent keep their history — only the catalog entry is removed.');
    if (!ok) return;
    try {
      await _sb.rpc('admin_delete_gift', params: {'p_id': g.id});
      _toast('Gift deleted');
      _load();
    } catch (e) {
      _toast('Delete failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // COIN PACKS
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildPacksTab(AppColors col) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _AddButton(label: 'Add Pack', onTap: () => _editPack(null)),
        const SizedBox(height: 12),
        if (_packs!.isEmpty)
          _emptyBox(col, 'No coin packs yet — users cannot buy coins until one exists')
        else
          ..._packs!.map((p) => _buildPackRow(col, p)),
      ],
    );
  }

  Widget _buildPackRow(AppColors col, CoinPackage p) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
                colors: [AppConstants.goldColor, AppConstants.gold2Color]),
          ),
          child: const Icon(Icons.monetization_on_rounded,
              color: Colors.white, size: 22),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p.id} — ${p.coins} coins',
                style: GoogleFonts.dmSans(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: col.text)),
            const SizedBox(height: 2),
            Text(
                p.priceUsd > 0
                    ? '\$${p.priceUsd.toStringAsFixed(2)} (admin-set)'
                    : 'auto \$${
                        (p.coins * _coinToUsd).toStringAsFixed(2)
                      } (coins × rate)',
                style: GoogleFonts.dmSans(fontSize: 12, color: col.muted)),
          ]),
        ),
        _statusPill(col, p.isActive ? 'Active' : 'Hidden',
            p.isActive ? Colors.green : Colors.orange),
        IconButton(
          icon: _busyId == p.id
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: _busyId == p.id ? null : () => _editPack(p),
        ),
        IconButton(
          icon: const Icon(Icons.delete_rounded, size: 20),
          color: Colors.red.shade400,
          onPressed: () => _deletePack(p),
        ),
      ]),
    );
  }

  Future<void> _editPack(CoinPackage? existing) async {
    final idCtrl = TextEditingController(text: existing?.id ?? '');
    final coinsCtrl =
        TextEditingController(text: existing != null ? '${existing.coins}' : '100');
    final usdCtrl = TextEditingController(
        text: existing != null && existing.priceUsd > 0
            ? existing.priceUsd.toStringAsFixed(2)
            : (100 * _coinToUsd).toStringAsFixed(2));
    final orderCtrl =
        TextEditingController(text: existing != null ? '${existing.sortOrder}' : '0');
    bool active = existing?.isActive ?? true;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(existing == null ? 'Add Coin Pack' : 'Edit Coin Pack',
              style: GoogleFonts.playfairDisplay(
                  fontSize: 19, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: idCtrl,
                    enabled: existing == null,
                    decoration: const InputDecoration(
                        labelText: 'Pack ID',
                        helperText: 'Text key, e.g. coins_250'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: coinsCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) {
                      final coins = int.tryParse(coinsCtrl.text);
                      if (coins != null) {
                        usdCtrl.text = (coins * _coinToUsd).toStringAsFixed(2);
                      }
                    },
                    decoration: const InputDecoration(
                        labelText: 'Coins in pack'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: usdCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Price (USD)',
                        helperText:
                            'Auto-suggested from the coin rate — set 0 to use the rate'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: orderCtrl,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'Sort order'),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Visible to users',
                        style: GoogleFonts.dmSans(fontSize: 14)),
                    value: active,
                    activeColor: AppConstants.goldColor,
                    onChanged: (v) => setD(() => active = v),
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

    final packId = idCtrl.text.trim();
    final coins = int.tryParse(coinsCtrl.text.trim());
    final usd = double.tryParse(usdCtrl.text.trim());
    if (packId.isEmpty || coins == null || coins < 1 || usd == null || usd < 0) {
      _toast('Pack ID, coins and a USD price are required', error: true);
      return;
    }
    setState(() => _busyId = packId);
    try {
      await _sb.rpc('admin_upsert_coin_pack', params: {
        'p_id': packId,
        'p_coins': coins,
        'p_price_usd': usd,
        'p_is_active': active,
        'p_sort': int.tryParse(orderCtrl.text.trim()) ?? 0,
      });
      _toast(existing == null ? 'Pack created' : 'Pack updated');
      await _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _deletePack(CoinPackage p) async {
    final ok = await _confirmDelete('Delete the ${p.id} pack?',
        'Users will no longer see this pack in the Buy Coins screen.');
    if (!ok) return;
    try {
      await _sb.rpc('admin_delete_coin_pack', params: {'p_id': p.id});
      _toast('Pack deleted');
      _load();
    } catch (e) {
      _toast('Delete failed: $e', error: true);
    }
  }

  // ── Shabdika 3.0 revision 1 — payments mode (demo / live) ────────────────

  Widget _paymentsModeCard(AppColors col) {
    final mode =
        (_settings['payments_mode']?.isNotEmpty == true)
            ? _settings['payments_mode']!
            : 'demo';
    final isDemo = mode == 'demo';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: AppConstants.goldColor.withValues(alpha: 0.45), width: 1.3),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
                isDemo ? Icons.science_rounded : Icons.storefront_rounded,
                color: AppConstants.goldColor,
                size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Coin Store mode',
                      style: GoogleFonts.dmSans(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  const SizedBox(height: 4),
                  Text(
                    isDemo
                        ? 'DEMO — purchases use demo transactions for testing. No real payments are processed.'
                        : 'LIVE — prepared for Google Play / App Store in-app purchases with server-side verification. Configure the store credentials when publishing.',
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5, color: col.muted, height: 1.4),
                  ),
                ]),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _modeButton(col, 'demo', 'Demo', isDemo)),
          const SizedBox(width: 10),
          Expanded(child: _modeButton(col, 'live', 'Live', !isDemo)),
        ]),
        // rev 21 — DEMO DATA CONTROL: while in demo mode the admin can wipe
        // every demo artifact (demo coin purchases, demo gifts, demo ledger,
        // demo earnings/gifter progress) without leaving demo mode. Going
        // LIVE wipes the same data automatically.
        if (isDemo) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFB3261E),
                side: BorderSide(
                    color: const Color(0xFFB3261E).withValues(alpha: 0.55)),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: _resetDemoData,
              icon: const Icon(Icons.delete_sweep_rounded, size: 18),
              label: Text('Reset Demo Data',
                  style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold, fontSize: 13.5)),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Clears ALL demo purchases, demo gifts, demo coins and demo earnings. Live data is never touched.',
            style: GoogleFonts.dmSans(fontSize: 11, color: col.muted, height: 1.35),
          ),
        ],
      ]),
    );
  }

  Widget _modeButton(AppColors col, String mode, String label, bool active) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        backgroundColor: active
            ? AppConstants.goldColor.withValues(alpha: 0.16)
            : Colors.transparent,
        foregroundColor: active ? AppConstants.goldColor : col.muted,
        side: BorderSide(
            color: active
                ? AppConstants.goldColor
                : col.border,
            width: active ? 1.6 : 1),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.symmetric(vertical: 12),
      ),
      onPressed: active
          ? null
          : () => _setPaymentsMode(mode),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontWeight: FontWeight.bold, fontSize: 13.5)),
    );
  }

  Future<void> _setPaymentsMode(String mode) async {
    final goingLive = mode == 'live';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Switch to ${goingLive ? 'Live' : 'Demo'} mode?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(
          goingLive
              ? 'The store switches to the live purchase pipeline: purchases are recorded server-side for Google Play / App Store verification.\n\n⚠ ALL DEMO DATA WILL BE PERMANENTLY ERASED — demo coin purchases, demo gifts, demo coins, demo earnings and demo gifter progress. Real (live) data is never touched.'
              : 'Coin purchases will use demo transactions for testing. Users can test the full purchase flow without real payments. Demo data stays separate from live data.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: goingLive ? Colors.red : AppConstants.goldColor,
                foregroundColor:
                    goingLive ? Colors.white : Colors.black),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(goingLive ? 'Go Live & Erase Demo Data' : 'Switch'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final res = await _sb.rpc('admin_set_payments_mode',
          params: {'p_mode': mode});
      _toast('Coin Store switched to ${goingLive ? 'Live' : 'Demo'} mode');
      _load();
      // rev 21 — show exactly what the go-live wipe removed, so the admin
      // has a receipt of the demo data that was cleared.
      if (goingLive && mounted && res is Map) {
        final wiped = res['demo_data_wiped'];
        if (wiped is Map && wiped.isNotEmpty) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20)),
              title: Text('Demo data erased',
                  style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('The app is now LIVE. Removed demo artifacts:',
                      style: GoogleFonts.dmSans(fontSize: 12.5)),
                  const SizedBox(height: 10),
                  ...wiped.entries
                      .map((e) => Text('• ${e.key}: ${e.value}',
                          style: GoogleFonts.dmSans(fontSize: 12))),
                ],
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('OK')),
              ],
            ),
          );
        }
      }
    } catch (e) {
      _toast('Switch failed: $e', error: true);
    }
  }

  /// rev 21 — demo-mode only: wipes every demo artifact NOW without
  /// switching modes. Demo coin purchases, demo gifts, demo ledger rows,
  /// demo balances, demo earnings and demo gifter progress — all cleared;
  /// live data is structurally unreachable (only is_demo rows are deleted).
  Future<void> _resetDemoData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Reset ALL demo data?',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(
          'Every demo coin purchase, demo gift, demo coin balance, demo earning and demo gifter point will be permanently erased.\n\nLive (real) data is never touched — only rows tagged is_demo are deleted.',
          style: GoogleFonts.dmSans(fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFB3261E),
                foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Erase Demo Data'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final res = await _sb.rpc('admin_reset_demo_data');
      _toast('Demo data reset');
      _load();
      if (mounted && res is Map) {
        final cleared = res['cleared'];
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20)),
            title: Text('Demo data cleared',
                style: GoogleFonts.dmSans(fontWeight: FontWeight.bold)),
            content: cleared is Map && cleared.isNotEmpty
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: cleared.entries
                        .map((e) => Text('• ${e.key}: ${e.value}',
                            style: GoogleFonts.dmSans(fontSize: 12)))
                        .toList(),
                  )
                : Text('All demo artifacts removed.',
                    style: GoogleFonts.dmSans(fontSize: 12.5)),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK')),
            ],
          ),
        );
      }
    } catch (e) {
      _toast('Reset failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SETTINGS — admin_finance_settings_set
  // ─────────────────────────────────────────────────────────────────────────

  Widget _buildSettingsTab(AppColors col) {
    String s(String key, String fallback) =>
        (_settings[key]?.isNotEmpty == true) ? _settings[key]! : fallback;
    final creatorShare = double.tryParse(s('finance_revenue_share_percent', '60')) ?? 60;
    final platformShare = double.tryParse(s('finance_platform_commission_percent', '40')) ?? 40;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Shabdika 3.0 revision 1 — Demo / Live mode selector for the whole
        // coin store. Demo: instant demo credit for testing the flow.
        // Live: store billing architecture (Google Play / App Store) with
        // server-side purchase records and verification.
        _paymentsModeCard(col),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.currency_exchange_rounded,
          title: 'USD value of one coin',
          subtitle:
              'Every price is displayed in USD using this rate.\nCurrent: ${s('finance_coin_to_usd', '0.0108')} USD per coin',
          onTap: () => _editFinanceSetting('finance_coin_to_usd',
              'USD value of one coin', 'e.g. 0.0108'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.percent_rounded,
          title: 'Creator commission (gift USD share)',
          subtitle:
              'Share of each gift\'s USD value credited to the creator — the platform keeps the rest.\nCurrent: creator ${creatorShare.toStringAsFixed(0)}%',
          onTap: () => _editFinanceSetting('finance_revenue_share_percent',
              'Creator commission %', 'e.g. 60'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.workspace_premium_rounded,
          title: 'Platform commission percent',
          subtitle:
              'Reference mirror of the platform/admin share.\nCurrent: ${platformShare.toStringAsFixed(0)}%',
          onTap: () => _editFinanceSetting(
              'finance_platform_commission_percent', 'Platform commission %',
              'e.g. 40'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.storefront_rounded,
          title: 'Shop product listing fee',
          subtitle:
              'Coins charged to list one product in the Shabdika Shop.\nCurrent: ${s('shop_listing_coins', '100')} coins',
          onTap: () => _editFinanceSetting(
              'shop_listing_coins', 'Shop listing fee (coins)', 'e.g. 100'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.request_quote_rounded,
          title: 'Minimum withdrawal (USD)',
          subtitle:
              'Smallest withdrawal a creator can request.\nCurrent: \$${s('finance_min_withdrawal_usd', '10')}',
          onTap: () => _editFinanceSetting('finance_min_withdrawal_usd',
              'Minimum withdrawal (USD)', 'e.g. 10'),
        ),
        const SizedBox(height: 12),
        _settingCard(
          col,
          icon: Icons.currency_rupee_rounded,
          title: 'Gift coin credit split',
          subtitle:
              'Coin credits when a gift is sent — recipient / platform / admin.\nCurrent: ${s('gift_split_recipient', '70')}% / ${s('gift_split_platform', '30')}% / ${s('gift_split_admin', '0')}%',
          onTap: _editGiftSplit,
        ),
      ],
    );
  }

  Future<void> _editFinanceSetting(String key, String title, String hint) async {
    final ctrl = TextEditingController(text: _settings[key] ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: hint),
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
    final value = ctrl.text.trim();
    if (value.isEmpty || double.tryParse(value) == null) {
      _toast('Enter a valid number', error: true);
      return;
    }
    try {
      await _sb.rpc('admin_finance_settings_set',
          params: {'p_settings': {key: value}});
      _toast('Saved');
      _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    }
  }

  Future<void> _editGiftSplit() async {
    final recCtrl =
        TextEditingController(text: _settings['gift_split_recipient'] ?? '70');
    final platCtrl =
        TextEditingController(text: _settings['gift_split_platform'] ?? '30');
    final adminCtrl =
        TextEditingController(text: _settings['gift_split_admin'] ?? '0');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Gift coin credit split',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: recCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Recipient %')),
          const SizedBox(height: 8),
          TextField(
              controller: platCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Platform %')),
          const SizedBox(height: 8),
          TextField(
              controller: adminCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Admin %')),
        ]),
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
    final rec = int.tryParse(recCtrl.text.trim()) ?? -1;
    final plat = int.tryParse(platCtrl.text.trim()) ?? -1;
    final admin = int.tryParse(adminCtrl.text.trim()) ?? -1;
    if (rec < 0 || plat < 0 || admin < 0 || rec + plat + admin != 100) {
      _toast('The three percentages must add up to 100', error: true);
      return;
    }
    try {
      await _sb.rpc('admin_finance_settings_set', params: {
        'p_settings': {
          'gift_split_recipient': '$rec',
          'gift_split_platform': '$plat',
          'gift_split_admin': '$admin',
        }
      });
      _toast('Split saved');
      _load();
    } catch (e) {
      _toast('Save failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // PURCHASES (verified payments + audit review)
  //
  // rev 2 — the queue shows ONLY purchases whose payment the server verified
  // against Google Play. Verified + credited  = 'verified' (auto or manual),
  // verified but crediting failed = 'paid_not_credited' (retry / approve /
  // fail). Legacy 'approved' rows with no verified payment are available in
  // an audit mode for review — they can never be credited from here.
  // ─────────────────────────────────────────────────────────────────────────

  bool _purchaseAuditMode = false;
  String _purchaseQuery = '';
  String _purchaseStatusFilter = 'all';
  int _purchaseDays = 0; // 0 = all time, otherwise last N days

  Future<void> _loadPurchases({bool? audit}) async {
    final useAudit = audit ?? _purchaseAuditMode;
    try {
      final res = await _sb.rpc('admin_list_store_purchases', params: {
        'p_limit': 200,
        'p_statuses': useAudit
            ? ['approved', 'paid_not_credited']
            : ['verified', 'paid_not_credited'],
      });
      if (!mounted) return;
      setState(() {
        _purchases = (res as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
        if (audit != null) _purchaseAuditMode = audit;
      });
    } catch (e) {
      _toast('Load purchases failed: $e', error: true);
    }
  }

  String _purchaseStatusLabel(Map<String, dynamic> p) {
    final status = p['status']?.toString() ?? '';
    if (status == 'verified') {
      final by = p['approved_by']?.toString() ?? '';
      if (by == 'auto' || by.isEmpty) return 'Auto-approved (payment verified)';
      return 'Manually approved — ${p['approved_by_name'] ?? by}';
    }
    if (status == 'paid_not_credited') return 'Paid, not credited';
    if (status == 'approved') return 'Approved WITHOUT verified payment';
    return status.toUpperCase();
  }

  Color _purchaseStatusColor(String label) {
    if (label.startsWith('Auto')) return Colors.green;
    if (label.startsWith('Manually')) return Colors.indigo;
    if (label.startsWith('Paid, not')) return Colors.deepOrange;
    return Colors.blueGrey;
  }

  bool _purchaseMatchesFilters(Map<String, dynamic> p) {
    if (_purchaseStatusFilter != 'all') {
      final status = p['status']?.toString() ?? '';
      if (_purchaseStatusFilter == 'manual' &&
          !(status == 'verified' &&
              (p['approved_by']?.toString() ?? '') != 'auto' &&
              (p['approved_by']?.toString() ?? '').isNotEmpty)) return false;
      if (_purchaseStatusFilter == 'auto' &&
          !(status == 'verified' &&
              ((p['approved_by']?.toString() ?? '') == 'auto' ||
                  (p['approved_by']?.toString() ?? '').isEmpty))) return false;
      if (_purchaseStatusFilter == 'paid_not_credited' &&
          status != 'paid_not_credited') return false;
    }
    if (_purchaseDays > 0) {
      final created =
          DateTime.tryParse(p['created_at']?.toString() ?? '');
      if (created == null ||
          DateTime.now().difference(created).inDays > _purchaseDays) {
        return false;
      }
    }
    final q = _purchaseQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final hay = [
      p['display_name'], p['username'], p['email'], p['uid'],
      p['order_id'], p['product_id'], p['id'],
    ].map((v) => v?.toString().toLowerCase() ?? '').join(' ');
    return hay.contains(q);
  }

  Widget _buildPurchasesTab(AppColors col) {
    final all = _purchases ?? const <Map<String, dynamic>>[];
    final rows = all.where(_purchaseMatchesFilters).toList();
    final unverifiedCount =
        all.where((p) => p['status'] == 'paid_not_credited').length;

    return RefreshIndicator(
      onRefresh: () => _loadPurchases(),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            Expanded(
              child: Text(
                  _purchaseAuditMode
                      ? 'Audit — approvals without verified payment'
                      : 'Verified purchases',
                  style: GoogleFonts.playfairDisplay(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: col.text)),
            ),
            IconButton(
              tooltip: _purchaseAuditMode
                  ? 'Back to verified purchases'
                  : 'Review unverified approvals',
              icon: Icon(_purchaseAuditMode
                  ? Icons.verified_rounded
                  : Icons.rule_rounded),
              color: _purchaseAuditMode ? Colors.green : col.subtext,
              onPressed: () => _loadPurchases(audit: !_purchaseAuditMode),
            ),
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh_rounded),
              color: col.subtext,
              onPressed: () => _loadPurchases(),
            ),
          ]),
          if (_purchaseAuditMode)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                  'Legacy rows that were approved without a Google-verified '
                  'payment. They cannot be credited here — mark failed to '
                  'clean up, or confirm the payment in Play Console first.',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5, color: Colors.deepOrange)),
            ),
          if (unverifiedCount > 0 && !_purchaseAuditMode)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                  '$unverifiedCount verified payment(s) awaiting credit — '
                  'open the row and retry or approve.',
                  style: GoogleFonts.dmSans(
                      fontSize: 11.5, color: Colors.deepOrange)),
            ),
          TextField(
            onChanged: (v) => setState(() => _purchaseQuery = v),
            decoration: InputDecoration(
              hintText: 'Search user, email, order ID...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              isDense: true,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final entry in const {
                'all': 'All',
                'auto': 'Auto',
                'manual': 'Manual',
                'paid_not_credited': 'Not credited',
              }.entries)
                ChoiceChip(
                  label: Text(entry.value),
                  selected: _purchaseStatusFilter == entry.key,
                  onSelected: (_) =>
                      setState(() => _purchaseStatusFilter = entry.key),
                ),
              for (final d in const [0, 7, 30])
                ChoiceChip(
                  label: Text(d == 0 ? 'All time' : 'Last ${d}d'),
                  selected: _purchaseDays == d,
                  onSelected: (_) => setState(() => _purchaseDays = d),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            _emptyBox(col, 'No purchases to show')
          else
            ...rows.map((p) => _buildPurchaseRow(col, p)),
        ],
      ),
    );
  }

  Widget _buildPurchaseRow(AppColors col, Map<String, dynamic> p) {
    final coins = p['coins'] as int? ?? 0;
    final product = p['product_id']?.toString() ?? '';
    final status = p['status']?.toString() ?? '';
    final id = p['id'].toString();
    final label = _purchaseStatusLabel(p);
    final userLine = (p['display_name']?.toString().isNotEmpty == true)
        ? p['display_name'].toString()
        : (p['email']?.toString().isNotEmpty == true)
            ? p['email'].toString()
            : (p['uid']?.toString() ?? '');
    final actionNeeded = status == 'paid_not_credited';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: actionNeeded
                ? Colors.deepOrange.withOpacity(0.5)
                : col.border,
            width: actionNeeded ? 1.3 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _showPurchaseDetail(col, p),
        child: Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [
                AppConstants.goldColor,
                AppConstants.gold2Color
              ]),
            ),
            child: const Icon(Icons.monetization_on_rounded,
                color: Colors.white, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$coins coins • $product',
                      style: GoogleFonts.dmSans(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                          color: col.text)),
                  Text(userLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          GoogleFonts.dmSans(fontSize: 11, color: col.muted)),
                  Text(_fmtDate(p['credited_at'] ?? p['verified_at'] ?? p['created_at']),
                      style: GoogleFonts.dmSans(
                          fontSize: 9.5, color: col.muted)),
                ]),
          ),
          if (actionNeeded) ...[
            IconButton(
              icon: const Icon(Icons.replay_rounded,
                  color: Colors.blueAccent),
              tooltip: 'Retry automatic credit',
              onPressed: () => _processPurchase(id, 'retry'),
            ),
            IconButton(
              icon: const Icon(Icons.check_rounded, color: Colors.green),
              tooltip: 'Approve manually',
              onPressed: () => _processPurchase(id, 'approve'),
            ),
            IconButton(
              icon:
                  const Icon(Icons.close_rounded, color: Colors.redAccent),
              tooltip: 'Mark failed',
              onPressed: () => _processPurchase(id, 'fail'),
            ),
          ] else
            _statusPill(col, label, _purchaseStatusColor(label)),
        ]),
      ),
    );
  }

  String _fmtDate(dynamic iso) {
    final d = DateTime.tryParse(iso?.toString() ?? '');
    if (d == null) return '—';
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _showPurchaseDetail(
      AppColors col, Map<String, dynamic> p) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text('Purchase detail',
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(shrinkWrap: true, children: [
            _kv('User', p['display_name']?.toString() ?? '—'),
            _kv('Username', p['username']?.toString() ?? '—'),
            _kv('Email', p['email']?.toString() ?? '—'),
            _kv('User ID', p['uid']?.toString() ?? '—'),
            _kv('Package / product', p['product_id']?.toString() ?? '—'),
            _kv('Coins', p['coins']?.toString() ?? '—'),
            _kv('Platform', p['platform']?.toString() ?? '—'),
            _kv('Google order ID', p['order_id']?.toString() ?? '—'),
            _kv('Token', p['token_preview']?.toString() ?? '—'),
            _kv('Purchased at', _fmtDate(p['created_at'])),
            _kv('Payment verified at', _fmtDate(p['verified_at'])),
            _kv('Coins credited at', _fmtDate(p['credited_at'])),
            _kv('Status', _purchaseStatusLabel(p)),
            if ((p['credit_error']?.toString() ?? '').isNotEmpty)
              _kv('Credit error', p['credit_error'].toString()),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 130,
            child: Text(k,
                style: GoogleFonts.dmSans(
                    fontSize: 11.5, color: Colors.grey))),
        Expanded(
            child: SelectableText(v,
                style: GoogleFonts.dmSans(fontSize: 11.5))),
      ]),
    );
  }

  Future<void> _processPurchase(String id, String action) async {
    try {
      switch (action) {
        case 'retry':
          // Automatic crediting retry — server re-checks the verified payment.
          await _sb.rpc('admin_credit_store_purchase',
              params: {'p_purchase_id': id});
          _toast('Verified payment credited — coins added');
          break;
        case 'approve':
          // Manual approval — only possible for SERVER-VERIFIED payments.
          await _sb.rpc('admin_approve_coin_purchase',
              params: {'p_purchase_id': id});
          _toast('Verified payment approved manually — coins added');
          break;
        case 'fail':
          await _sb.rpc('admin_fail_store_purchase', params: {
            'p_purchase_id': id,
            'p_reason': 'Marked failed by admin',
          });
          _toast('Purchase marked failed');
          break;
      }
      _loadPurchases();
      _load();
    } catch (e) {
      _toast('Action failed: $e', error: true);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SHARED
  // ─────────────────────────────────────────────────────────────────────────

  Widget _settingCard(AppColors col,
      {required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap}) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: col.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.border),
      ),
      child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: AppConstants.goldColor.withOpacity(0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: AppConstants.goldColor, size: 21),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: GoogleFonts.dmSans(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
                const SizedBox(height: 4),
                Text(subtitle,
                    style: GoogleFonts.dmSans(
                        fontSize: 11.5, color: col.muted, height: 1.4)),
              ]),
        ),
        IconButton(
          icon: const Icon(Icons.edit_rounded, size: 20),
          color: col.subtext,
          onPressed: onTap,
        ),
      ]),
    );
  }

  Widget _statusPill(AppColors col, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(label,
          style: GoogleFonts.dmSans(
              fontSize: 10.5, fontWeight: FontWeight.bold, color: color)),
    );
  }

  Widget _emptyBox(AppColors col, String msg) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: col.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: col.border)),
      child: Center(
          child: Text(msg,
              textAlign: TextAlign.center,
              style: GoogleFonts.dmSans(fontSize: 12.5, color: col.muted))),
    );
  }

  Future<bool> _confirmDelete(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(title,
            style: GoogleFonts.playfairDisplay(
                fontSize: 18, fontWeight: FontWeight.bold)),
        content: Text(body, style: GoogleFonts.dmSans(fontSize: 13)),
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
    return ok == true;
  }
}

class _AddButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _AddButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 46,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppConstants.goldColor,
          foregroundColor: Colors.black,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: onTap,
        icon: const Icon(Icons.add_rounded, size: 20),
        label: Text(label,
            style:
                GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14)),
      ),
    );
  }
}
