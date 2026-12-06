import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../models/user_model.dart';
import '../../services/supabase_service.dart';
import '../../utils/constants.dart';
import '../../utils/image_util.dart' show UserAvatar;
import '../home_screen.dart';
import '../../widgets/badge_icon.dart';
import '../../utils/app_theme.dart';

class UserSearchScreen extends StatefulWidget {
  const UserSearchScreen({super.key});

  @override
  State<UserSearchScreen> createState() => _UserSearchScreenState();
}

class _UserSearchScreenState extends State<UserSearchScreen> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  String _query = '';
  Timer? _debounce;

  // Shabdika 2.0 — ONE shared directory stream; filtering happens locally
  // per keystroke. No network on search → zero search lag.
  Stream<List<UserModel>>? _directory;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _directory ??= SupabaseService.instance.getUsersDirectoryStream();
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _focusNode.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _query = value.trim());
    });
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
          icon: Icon(Icons.arrow_back, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        title: TextField(
          controller: _searchController,
          focusNode: _focusNode,
          onChanged: _onChanged,
          style: GoogleFonts.dmSans(fontSize: 16, color: col.text),
          decoration: InputDecoration(
            hintText: "Search poets & writers...",
            hintStyle: GoogleFonts.dmSans(fontSize: 16, color: col.muted),
            border: InputBorder.none,
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    icon: Icon(Icons.clear, color: col.muted, size: 20),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  )
                : null,
          ),
        ),
      ),
      body: _query.isEmpty
          ? _buildEmptyState()
          : StreamBuilder<List<UserModel>>(
              stream:
                  _directory ?? SupabaseService.instance.getUsersDirectoryStream(),
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting &&
                    !snap.hasData) {
                  return const Center(
                      child: CircularProgressIndicator(
                          color: AppConstants.goldColor));
                }
                // Instant local filter (name or @username contains).
                final q = _query.toLowerCase().replaceFirst(RegExp('^@'), '');
                final users = (snap.data ?? [])
                    .where((u) =>
                        !SupabaseService.instance.isEitherBlocked(u.uid) &&
                        (u.name.toLowerCase().contains(q) ||
                            u.username
                                .toLowerCase()
                                .replaceFirst(RegExp('^@'), '')
                                .contains(q)))
                    .toList();
                if (users.isEmpty) return _buildNoResults();
                return ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: users.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, indent: 72),
                  itemBuilder: (context, index) => _buildUserTile(users[index]),
                );
              },
            ),
    );
  }

  Widget _buildUserTile(UserModel user) {
    final col = AppColors.of(context);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      leading: UserAvatar(name: user.name, imageUrl: user.profileImageUrl, radius: 24),
      title: Row(
        children: [
          Flexible(
            child: Text(
              user.name,
              style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 15, color: col.text),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // Task 71 fix — moderators wear the GREEN tick everywhere
          // (matches their profile); blue stays for verified writers.
          if (user.isModerator)
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: BadgeIcon(badgeId: 'moderator', size: 14),
            )
          else if (user.isVerified)
            const Padding(
              padding: EdgeInsets.only(left: 4),
              child: Icon(Icons.verified, color: Colors.blue, size: 14),
            ),
          if (user.role == 'admin')
            BadgeIcon(badgeId: 'admin', size: 14),
        ],
      ),
      subtitle: user.username.isNotEmpty
          ? Text(
              user.username.startsWith('@') ? user.username : '@${user.username}',
              style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.goldColor),
            )
          : null,
      trailing: SupabaseService.instance.isBlockedByMe(user.uid)
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Text("Blocked", style: GoogleFonts.dmSans(fontSize: 11, color: Colors.red.shade700, fontWeight: FontWeight.w600)),
            )
          : Icon(Icons.chevron_right, color: col.muted),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ProfileScreen(uid: user.uid)),
      ),
    );
  }

  Widget _buildEmptyState() {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search, size: 64, color: col.ink.withValues(alpha: 0.12)),
          const SizedBox(height: 16),
          Text(
            "Search for poets & writers",
            style: GoogleFonts.dmSans(fontSize: 16, color: col.muted),
          ),
          const SizedBox(height: 8),
          Text(
            "Find people by name or @username",
            style: GoogleFonts.dmSans(fontSize: 13, color: col.muted.withValues(alpha: 0.7)),
          ),
        ],
      ),
    );
  }

  Widget _buildNoResults() {
    final col = AppColors.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.person_search, size: 64, color: col.ink.withValues(alpha: 0.12)),
          const SizedBox(height: 16),
          Text(
            'No results for "$_query"',
            style: GoogleFonts.dmSans(fontSize: 16, color: col.muted),
          ),
          const SizedBox(height: 8),
          Text(
            "Try a different name or username",
            style: GoogleFonts.dmSans(fontSize: 13, color: col.muted.withValues(alpha: 0.7)),
          ),
        ],
      ),
    );
  }
}
