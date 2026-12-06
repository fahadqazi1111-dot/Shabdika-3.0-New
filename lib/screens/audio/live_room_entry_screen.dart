import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../../models/live_room_model.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';

import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../utils/image_util.dart';
import 'live_room_screen.dart';

class LiveRoomEntryScreen extends StatefulWidget {
  const LiveRoomEntryScreen({super.key});

  @override
  State<LiveRoomEntryScreen> createState() => _LiveRoomEntryScreenState();
}

class _LiveRoomEntryScreenState extends State<LiveRoomEntryScreen> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _feeController =
      TextEditingController(text: '100');
  final SupabaseService _supabaseService = SupabaseService.instance;
  final ImagePicker _picker = ImagePicker();


  bool _isLoading = false;
  String? _selectedImageUrl;
  bool _isUploading = false;

  // Free vs Paid entry — a paid room charges listeners [entry_fee_coins]
  // coins to enter; hosts, co-hosts and invited followers never pay.
  bool _isPaidRoom = false;

  // Scheduling — a scheduled room is saved with is_live = false and a
  // [scheduled_at] timestamp; it shows as "Upcoming" in All Rooms until the
  // host goes live (from My Rooms or the room card at the scheduled time).
  bool _isScheduledRoom = false;
  DateTime? _scheduledAt;

  int get _entryFee {
    final v = int.tryParse(_feeController.text.trim());
    if (v == null || v < 1) return 0;
    return v > 10000 ? 10000 : v;
  }

  String get _scheduleLabel {
    final at = _scheduledAt;
    if (at == null) return '';
    return '${DateFormat('EEE, d MMM yyyy').format(at)} · '
        '${DateFormat('h:mm a').format(at)}';
  }

  // Featured: 10 reliable Unsplash images shown by default
  static const List<String> _featuredThemes = [
    'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=400&q=75',
    'https://images.unsplash.com/photo-1478737270239-2fccd97202e9?w=400&q=75',
    'https://images.unsplash.com/photo-1493225255756-d9584f8606e9?w=400&q=75',
    'https://images.unsplash.com/photo-1459749411177-042180ce673c?w=400&q=75',
    'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=400&q=75',
    'https://images.unsplash.com/photo-1507838153414-b4b713384a76?w=400&q=75',
    'https://images.unsplash.com/photo-1508700115892-45ecd05ae2ad?w=400&q=75',
    'https://images.unsplash.com/photo-1516280440614-37939bbacd81?w=400&q=75',
    'https://images.unsplash.com/photo-1524650359799-842906ca1c06?w=400&q=75',
    'https://images.unsplash.com/photo-1500462918059-b1a0cb512f1d?w=400&q=75',
  ];

  // Full library of 50 images shown in the "More" sheet
  static const List<String> _allThemes = [
    'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=400&q=75',
    'https://images.unsplash.com/photo-1478737270239-2fccd97202e9?w=400&q=75',
    'https://images.unsplash.com/photo-1493225255756-d9584f8606e9?w=400&q=75',
    'https://images.unsplash.com/photo-1459749411177-042180ce673c?w=400&q=75',
    'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=400&q=75',
    'https://images.unsplash.com/photo-1507838153414-b4b713384a76?w=400&q=75',
    'https://images.unsplash.com/photo-1508700115892-45ecd05ae2ad?w=400&q=75',
    'https://images.unsplash.com/photo-1516280440614-37939bbacd81?w=400&q=75',
    'https://images.unsplash.com/photo-1524650359799-842906ca1c06?w=400&q=75',
    'https://images.unsplash.com/photo-1500462918059-b1a0cb512f1d?w=400&q=75',
    'https://images.unsplash.com/photo-1514320298324-ee4c8859942d?w=400&q=75',
    'https://images.unsplash.com/photo-1496293455970-f8581aae0e3c?w=400&q=75',
    'https://images.unsplash.com/photo-1526218626217-dc65a29bb444?w=400&q=75',
    'https://images.unsplash.com/photo-1420161907993-e2989c95d22f?w=400&q=75',
    'https://images.unsplash.com/photo-1465847899084-d164df4dedc6?w=400&q=75',
    'https://images.unsplash.com/photo-1519011985187-444d62641929?w=400&q=75',
    'https://images.unsplash.com/photo-1528360983277-13d401cdc186?w=400&q=75',
    'https://images.unsplash.com/photo-1460723237483-7a6dc9d0b212?w=400&q=75',
    'https://images.unsplash.com/photo-1484876065684-b1cf18b3b5bb?w=400&q=75',
    'https://images.unsplash.com/photo-1453738773917-9c3eff1db985?w=400&q=75',
    'https://images.unsplash.com/photo-1566737236500-c8ac43014a67?w=400&q=75',
    'https://images.unsplash.com/photo-1571330735066-03aaa9429d89?w=400&q=75',
    'https://images.unsplash.com/photo-1510915361894-db8b60106cb1?w=400&q=75',
    'https://images.unsplash.com/photo-1489599849927-2ee91cede3ba?w=400&q=75',
    'https://images.unsplash.com/photo-1445985543470-41fba5c3144a?w=400&q=75',
    'https://images.unsplash.com/photo-1550985543-f47f38ebb697?w=400&q=75',
    'https://images.unsplash.com/photo-1558618666-fcd25c85cd64?w=400&q=75',
    'https://images.unsplash.com/photo-1511379938547-c1f69419868d?w=400&q=75',
    'https://images.unsplash.com/photo-1536440136628-849c177e76a1?w=400&q=75',
    'https://images.unsplash.com/photo-1518609878373-06d740f60d8b?w=400&q=75',
    'https://images.unsplash.com/photo-1501612780327-45045538702b?w=400&q=75',
    'https://images.unsplash.com/photo-1524368535928-5b5e00ddc76b?w=400&q=75',
    'https://images.unsplash.com/photo-1505740420928-5e560c06d30e?w=400&q=75',
    'https://images.unsplash.com/photo-1487180144351-b8472da7d491?w=400&q=75',
    'https://images.unsplash.com/photo-1508609349937-5ec4ae374ebf?w=400&q=75',
    'https://images.unsplash.com/photo-1534258936925-c58bed479fcb?w=400&q=75',
    'https://images.unsplash.com/photo-1455368109333-ebc686ad6c58?w=400&q=75',
    'https://images.unsplash.com/photo-1516450360452-9312f5e86fc7?w=400&q=75',
    'https://images.unsplash.com/photo-1462965326201-d02e4f455804?w=400&q=75',
    'https://images.unsplash.com/photo-1571397133301-f6ba25c1a7af?w=400&q=75',
    'https://images.unsplash.com/photo-1588421357574-87938a86fa28?w=400&q=75',
    'https://images.unsplash.com/photo-1603739903239-8b6e64c3b185?w=400&q=75',
    'https://images.unsplash.com/photo-1494232410401-ad00d5433cfa?w=400&q=75',
    'https://images.unsplash.com/photo-1506157786151-b8491531f063?w=400&q=75',
    'https://images.unsplash.com/photo-1519508234439-4f23643125c1?w=400&q=75',
    'https://images.unsplash.com/photo-1459233313842-cd392ee2c388?w=400&q=75',
    'https://images.unsplash.com/photo-1546026423-cc4642628d2b?w=400&q=75',
    'https://images.unsplash.com/photo-1574169208507-84376144848b?w=400&q=75',
    'https://images.unsplash.com/photo-1487956382158-bb926046304a?w=400&q=75',
    'https://images.unsplash.com/photo-1519683109079-d5f539e1542f?w=400&q=75',
  ];

  /// Saves the room as scheduled: is_live = false + scheduled_at persisted
  /// server-side, so the schedule survives refreshes and app sessions and
  /// the room shows as Upcoming in All Rooms until the host goes live.
  Future<void> _handleScheduleRoom() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please name your room")),
      );
      return;
    }
    final at = _scheduledAt;
    if (at == null || !at.isAfter(DateTime.now().add(const Duration(minutes: 4)))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text("Pick a date and time at least 5 minutes from now")),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final user = await _supabaseService.getUserProfile(uid);
      if (user == null) return;

      final room = LiveRoomModel(
        id: const Uuid().v4(),
        title: title,
        hostUid: user.uid,
        hostName: user.name,
        hostImage: user.profileImageUrl,
        roomImageUrl: _selectedImageUrl,
        participants: [user.uid],
        roles: {user.uid: 'host'},
        createdAt: DateTime.now(),
        isLive: false,
        entryFeeCoins: _isPaidRoom ? _entryFee : 0,
        scheduledAt: at,
      );
      await _supabaseService.createScheduledRoom(room);

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Room scheduled for ${_scheduleLabel}"),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceAll("Exception:", ""))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _pickScheduleDate() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _scheduledAt ?? now.add(const Duration(days: 1)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 90)),
    );
    if (date == null || !mounted) return;
    setState(() {
      final t = _scheduledAt;
      _scheduledAt = DateTime(date.year, date.month, date.day,
          t?.hour ?? 20, t?.minute ?? 0);
    });
    if (mounted) _pickScheduleTime();
  }

  Future<void> _pickScheduleTime() async {
    final t = _scheduledAt;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: t?.hour ?? 20, minute: t?.minute ?? 0),
    );
    if (time == null) return;
    final d = _scheduledAt;
    if (d == null) return;
    setState(() {
      _scheduledAt =
          DateTime(d.year, d.month, d.day, time.hour, time.minute);
    });
  }

  @override
  void initState() {
    super.initState();
    _selectedImageUrl = _featuredThemes[0];
  }

  Future<void> _pickImage() async {
    final XFile? file = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 70);
    if (file != null) {
      setState(() => _isUploading = true);
      try {
        final uid = AuthService.instance.currentUid;
        if (uid == null) return;
        
        final url = await _supabaseService.uploadMedia(
          file: File(file.path),
          path: 'room_covers/$uid',
          bucket: 'media',
        );
        setState(() => _selectedImageUrl = url);
      } finally {
        setState(() => _isUploading = false);
      }
    }
  }

  Future<void> _handleGoLive() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please name your room")),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final uid = AuthService.instance.currentUid;
      if (uid == null) return;
      final user = await _supabaseService.getUserProfile(uid);
      if (user == null) return;

      final roomId = const Uuid().v4();
      final room = LiveRoomModel(
        id: roomId,
        title: title,
        hostUid: user.uid,
        hostName: user.name,
        hostImage: user.profileImageUrl,
        roomImageUrl: _selectedImageUrl,
        participants: [user.uid],
        roles: {user.uid: 'host'},
        createdAt: DateTime.now(),
        entryFeeCoins: _isPaidRoom ? _entryFee : 0,
      );

      await _supabaseService.startLiveRoom(room);

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => LiveRoomScreen(
              roomId: roomId,
              isHost: true,
              userName: user.name,
              userId: user.uid,
              roomTitle: title,
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceAll("Exception:", ""))),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.close_rounded, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          "Set up Live Room",
          style: GoogleFonts.playfairDisplay(
            fontWeight: FontWeight.bold,
            color: col.text,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildImageSelection(),
            const SizedBox(height: 32),
            Text(
              "Room Title",
              style: GoogleFonts.dmSans(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: col.muted,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _titleController,
              maxLength: 50,
              autofocus: true,
              style: GoogleFonts.dmSans(fontSize: 18, fontWeight: FontWeight.bold),
              decoration: InputDecoration(
                hintText: "What's on your soul today?",
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: AppConstants.goldColor, width: 2),
                ),
              ),
            ),
            const SizedBox(height: 32),
            _buildEntryChoice(),
            const SizedBox(height: 32),
            _buildScheduleChoice(),
            const SizedBox(height: 32),
            _buildThemeGrid(),
            const SizedBox(height: 40),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton(
                onPressed: (_isLoading || _isUploading)
                    ? null
                    : (_isScheduledRoom ? _handleScheduleRoom : _handleGoLive),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppConstants.inkColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  elevation: 4,
                ),
                child: _isLoading
                    ? const CircularProgressIndicator(color: Colors.white)
                    : Text(
                        _isScheduledRoom ? "SCHEDULE ROOM" : "START LIVE SESSION",
                        style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, letterSpacing: 1.2),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageSelection() {
    return Center(
      child: Column(
        children: [
          Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              color: AppConstants.goldColor.withOpacity(0.1),
              image: _selectedImageUrl != null 
                  ? DecorationImage(image: ImageUtil.getImageProvider(_selectedImageUrl!), fit: BoxFit.cover)
                  : null,
            ),
            child: _isUploading 
                ? const Center(child: CircularProgressIndicator())
                : null,
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: _pickImage,
            icon: const Icon(Icons.add_photo_alternate_rounded, color: AppConstants.goldColor),
            label: Text("Upload Custom Cover", style: GoogleFonts.dmSans(color: AppConstants.goldColor, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Free / Paid room choice. Paid rooms charge listeners a coin fee to
  /// enter; the platform commission is configured by admins and applied
  /// automatically on every entry.
  Widget _buildEntryChoice() {
    final col = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Entry",
          style: GoogleFonts.dmSans(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: col.muted,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _EntryChoiceCard(
                icon: Icons.lock_open_rounded,
                title: "Free Room",
                subtitle: "Anyone can join",
                selected: !_isPaidRoom,
                onTap: () => setState(() => _isPaidRoom = false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _EntryChoiceCard(
                icon: Icons.monetization_on_rounded,
                title: "Paid Room",
                subtitle: "Charge coins to enter",
                selected: _isPaidRoom,
                gold: true,
                onTap: () => setState(() => _isPaidRoom = true),
              ),
            ),
          ],
        ),
        if (_isPaidRoom) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _feeController,
            keyboardType: TextInputType.number,
            maxLength: 5,
            style: GoogleFonts.dmSans(
                fontSize: 16, fontWeight: FontWeight.bold),
            decoration: InputDecoration(
              counterText: '',
              prefixIcon: Icon(Icons.monetization_on_rounded,
                  color: AppConstants.goldColor, size: 20),
              suffixText: 'coins',
              suffixStyle: GoogleFonts.dmSans(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppConstants.goldColor),
              hintText: "Entry fee (e.g. 100)",
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(
                      color: AppConstants.goldColor, width: 2)),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            "Listeners pay ${_entryFee <= 0 ? 'the fee' : '$_entryFee coins'} to enter. "
            "You earn the host share automatically; the platform keeps its "
            "admin-configured commission.",
            style: GoogleFonts.dmSans(
                fontSize: 11.5, color: col.muted),
          ),
        ],
      ],
    );
  }

  /// Live-now vs scheduled choice. Scheduled rooms are saved with an exact
  /// date and time and go through the normal go-live flow when the host
  /// starts them at that time.
  Widget _buildScheduleChoice() {
    final col = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "When",
          style: GoogleFonts.dmSans(
            fontSize: 14,
            fontWeight: FontWeight.bold,
            color: col.muted,
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _EntryChoiceCard(
                icon: Icons.podcasts_rounded,
                title: "Go Live Now",
                subtitle: "Start immediately",
                selected: !_isScheduledRoom,
                onTap: () => setState(() => _isScheduledRoom = false),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _EntryChoiceCard(
                icon: Icons.event_available_rounded,
                title: "Schedule",
                subtitle: "Pick a date & time",
                selected: _isScheduledRoom,
                gold: true,
                onTap: () {
                  setState(() => _isScheduledRoom = true);
                  if (_scheduledAt == null) _pickScheduleDate();
                },
              ),
            ),
          ],
        ),
        if (_isScheduledRoom) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _ScheduleField(
                  icon: Icons.calendar_today_rounded,
                  label: _scheduledAt == null
                      ? "Pick date"
                      : DateFormat('EEE, d MMM y').format(_scheduledAt!),
                  onTap: _pickScheduleDateOnly,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ScheduleField(
                  icon: Icons.schedule_rounded,
                  label: _scheduledAt == null
                      ? "Pick time"
                      : DateFormat('h:mm a').format(_scheduledAt!),
                  onTap: _scheduledAt == null
                      ? _pickScheduleDate
                      : _pickScheduleTime,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _scheduledAt == null
                ? "Listeners will see the room as Upcoming in All Rooms until you go live."
                : "“${_titleController.text.trim().isEmpty ? 'Your room' : _titleController.text.trim()}” opens "
                    "${_scheduleLabel}. It stays visible in All Rooms in the "
                    "meantime — go live from the room card at that time.",
            style: GoogleFonts.dmSans(fontSize: 11.5, color: col.muted),
          ),
        ],
      ],
    );
  }

  /// Date field alone — keeps the previously picked time.
  Future<void> _pickScheduleDateOnly() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _scheduledAt ?? now.add(const Duration(days: 1)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 90)),
    );
    if (date == null) return;
    final t = _scheduledAt;
    setState(() {
      _scheduledAt = DateTime(date.year, date.month, date.day,
          t?.hour ?? 20, t?.minute ?? 0);
    });
  }

  Widget _buildThemeGrid() {
    final col = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "Choose a theme",
          style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold, color: col.muted),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 80,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _featuredThemes.length + 1, // +1 for "More" button
            itemBuilder: (context, index) {
              if (index == _featuredThemes.length) {
                return GestureDetector(
                  onTap: () => _showMoreThemes(context),
                  child: Container(
                    width: 80,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: col.ink.withValues(alpha: 0.08),
                      border: Border.all(color: col.ink.withValues(alpha: 0.15)),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.grid_view_rounded, color: col.ink, size: 22),
                        const SizedBox(height: 4),
                        Text("More", style: GoogleFonts.dmSans(fontSize: 10, fontWeight: FontWeight.bold, color: col.ink)),
                      ],
                    ),
                  ),
                );
              }
              final url = _featuredThemes[index];
              final isSelected = _selectedImageUrl == url;
              return GestureDetector(
                onTap: () => setState(() => _selectedImageUrl = url),
                child: Container(
                  width: 80,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: isSelected ? Border.all(color: AppConstants.goldColor, width: 3) : null,
                    image: DecorationImage(image: ImageUtil.getImageProvider(url), fit: BoxFit.cover),
                  ),
                  child: isSelected
                      ? Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            color: Colors.black26,
                          ),
                          child: const Center(child: Icon(Icons.check_circle_rounded, color: Colors.white, size: 22)),
                        )
                      : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _showMoreThemes(BuildContext context) {
    final col = AppColors.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: col.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.75,
          maxChildSize: 0.92,
          builder: (_, scrollController) => Column(
            children: [
              const SizedBox(height: 12),
              Container(width: 40, height: 4, decoration: BoxDecoration(color: col.border, borderRadius: BorderRadius.circular(2))),
              const SizedBox(height: 16),
              Text("All Themes", style: GoogleFonts.playfairDisplay(fontSize: 18, fontWeight: FontWeight.bold, color: col.text)),
              const SizedBox(height: 16),
              Expanded(
                child: GridView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 1,
                  ),
                  itemCount: _allThemes.length,
                  itemBuilder: (_, index) {
                    final url = _allThemes[index];
                    final isSelected = _selectedImageUrl == url;
                    return GestureDetector(
                      onTap: () {
                        setState(() => _selectedImageUrl = url);
                        setSheet(() {});
                        Navigator.pop(ctx);
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: isSelected ? Border.all(color: AppConstants.goldColor, width: 3) : null,
                          image: DecorationImage(image: ImageUtil.getImageProvider(url), fit: BoxFit.cover),
                        ),
                        child: isSelected
                            ? Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  color: Colors.black26,
                                ),
                                child: const Center(child: Icon(Icons.check_circle_rounded, color: Colors.white, size: 28)),
                              )
                            : null,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Date / time picker field for the scheduling row.
class _ScheduleField extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _ScheduleField({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Material(
      color: AppConstants.goldColor.withOpacity(0.08),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppConstants.goldColor.withOpacity(0.6)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: AppConstants.goldColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.dmSans(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: col.text)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One half of the Free/Paid entry choice row.
class _EntryChoiceCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final bool gold;
  final VoidCallback onTap;

  const _EntryChoiceCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.gold = false,
  });

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final accent = gold ? AppConstants.goldColor : col.ink;
    return Material(
      color: selected ? accent.withOpacity(0.12) : col.ink.withOpacity(0.05),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? accent : col.ink.withOpacity(0.15),
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(icon,
                  size: 20,
                  color: selected ? accent : col.ink.withOpacity(0.6)),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                            color: selected ? accent : col.text)),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.dmSans(
                            fontSize: 10.5, color: col.muted)),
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
