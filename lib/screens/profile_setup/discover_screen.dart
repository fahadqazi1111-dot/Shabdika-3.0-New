import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../services/supabase_service.dart';
import 'welcome_complete_screen.dart';
import '../../utils/image_util.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final Set<String> _followingUids = {};
  List<Map<String, dynamic>> _writers = [];
  bool _isLoading = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _fetchWriters();
  }

  Future<void> _fetchWriters() async {
    setState(() => _isLoading = true);
    try {
      final writers = await _supabaseService.getSuggestedWriters();
      if (mounted) {
        setState(() {
          _writers = writers;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleFinish() async {
    setState(() => _isSaving = true);
    
    try {
      // Synchronize optimistic follow logic with Supabase before leaving
      final followFutures = _followingUids.map((uid) => _supabaseService.followUser(uid));
      await Future.wait(followFutures);

      await _supabaseService.completeOnboarding();
      
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeCompleteScreen()),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Completion Error: $e")),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      body: Column(
        children: [
          // Header
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
            decoration: const BoxDecoration(
              color: AppConstants.inkColor,
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(32),
                bottomRight: Radius.circular(32),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Step 3 of 3 · Community",
                  style: GoogleFonts.dmSans(
                    fontSize: 11,
                    color: AppConstants.gold2Color,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  "Meet other creators",
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 16),
                // Final Progress Bar
                Container(
                  height: 3,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: 0.9,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          
          Expanded(
            child: _isLoading 
              ? const Center(child: CircularProgressIndicator(color: AppConstants.goldColor))
              : _writers.isEmpty 
                  ? _buildEmptyState()
                  : _buildWritersList(),
          ),
          
          // Bottom Actions
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              children: [
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _isSaving ? null : _handleFinish,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.inkColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 0,
                    ),
                    child: _isSaving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text(
                            "Finish & Explore →",
                            style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                  ),
                ),
                if (_writers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  GestureDetector(
                    onTap: _isSaving ? null : _handleFinish,
                    child: Text(
                      "Skip for now",
                      style: GoogleFonts.dmSans(fontSize: 13, color: AppConstants.mutedColor, fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.all(48.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppConstants.goldColor.withOpacity(0.05),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.auto_awesome, size: 48, color: AppConstants.goldColor.withOpacity(0.4)),
          ),
          const SizedBox(height: 24),
          Text(
            "The first of many.",
            textAlign: TextAlign.center,
            style: GoogleFonts.playfairDisplay(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: AppConstants.inkColor,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            "There aren't any other writers to suggest just yet. Finish your setup and be the first to start the conversation!",
            textAlign: TextAlign.center,
            style: GoogleFonts.dmSans(
              fontSize: 14,
              color: AppConstants.mutedColor,
              height: 1.6,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWritersList() {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 100),
      itemCount: _writers.length,
      itemBuilder: (context, index) {
        final writer = _writers[index];
        final uid = (writer['uid'] ?? "").toString();
        if (uid.isEmpty) return const SizedBox.shrink();
        final isFollowing = _followingUids.contains(uid);
        
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.of(context).card,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.04),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
            border: Border.all(color: AppConstants.borderColor.withOpacity(0.5)),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 28,
                backgroundImage: ImageUtil.getImageProvider(writer['photo_url'] ?? writer['profile_image_url']),
                child: (writer['photo_url'] == null && writer['profile_image_url'] == null) ? const Icon(Icons.person) : null,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      writer['display_name'] ?? writer['name'] ?? "Anonymous",
                      style: GoogleFonts.dmSans(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: AppColors.of(context).text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      writer['username']?.toString().startsWith('@') == true
                          ? writer['username']
                          : "@${writer['username'] ?? 'user'}",
                      style: GoogleFonts.dmSans(
                        fontSize: 12,
                        color: AppConstants.goldColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.people_outline_rounded, size: 12, color: AppColors.of(context).muted),
                        const SizedBox(width: 4),
                        Text(
                          "${writer['followers_count'] ?? 0} followers",
                          style: GoogleFonts.dmSans(
                            fontSize: 11,
                            color: AppColors.of(context).muted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: () {
                  setState(() {
                    if (isFollowing) {
                      _followingUids.remove(uid);
                    } else {
                      _followingUids.add(uid);
                    }
                  });
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: isFollowing ? Colors.transparent : AppConstants.inkColor,
                    border: Border.all(
                      color: isFollowing ? AppConstants.tealColor : AppConstants.inkColor,
                      width: 1.5,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    isFollowing ? "Following" : "Connect",
                    style: GoogleFonts.dmSans(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: isFollowing ? AppConstants.tealColor : Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}