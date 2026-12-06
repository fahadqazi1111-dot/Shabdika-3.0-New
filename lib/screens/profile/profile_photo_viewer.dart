import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../utils/constants.dart';
import '../../utils/image_util.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// Full-screen profile-photo viewer (Instagram-style).
///
/// Black immersive screen, pinch-to-zoom + pan via InteractiveViewer,
/// hero zoom-in transition from the profile avatar
/// (tag: 'profile-dp-<uid>' on both ends), name/username header and —
/// for the owner — a camera action that hands control back to the
/// profile's change-photo flow.
/// ─────────────────────────────────────────────────────────────────────────
class ProfilePhotoViewer extends StatelessWidget {
  final String heroTag;
  final String name;
  final String? username;
  final String? imageUrl;
  final bool isOwner;
  final VoidCallback? onChangePhoto;

  const ProfilePhotoViewer({
    super.key,
    required this.heroTag,
    required this.name,
    this.username,
    this.imageUrl,
    this.isOwner = false,
    this.onChangePhoto,
  });

  /// Pushes the viewer over the current route.
  static void open(
    BuildContext context, {
    required String uid,
    required String name,
    String? username,
    String? imageUrl,
    bool isOwner = false,
    VoidCallback? onChangePhoto,
  }) {
    Navigator.push(
      context,
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (_, __, ___) => ProfilePhotoViewer(
          heroTag: 'profile-dp-$uid',
          name: name,
          username: username,
          imageUrl: imageUrl,
          isOwner: isOwner,
          onChangePhoto: onChangePhoto,
        ),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasPhoto = imageUrl != null && imageUrl!.isNotEmpty;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              name,
              style: GoogleFonts.dmSans(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Colors.white,
              ),
            ),
            if (username != null && username!.isNotEmpty)
              Text(
                username!,
                style: GoogleFonts.dmSans(
                  fontSize: 12,
                  color: Colors.white70,
                ),
              ),
          ],
        ),
        actions: [
          if (isOwner && onChangePhoto != null)
            IconButton(
              icon: const Icon(Icons.photo_camera_outlined, color: Colors.white),
              tooltip: 'Change photo',
              onPressed: () {
                Navigator.of(context).pop();
                onChangePhoto!();
              },
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: InteractiveViewer(
            maxScale: 5.0,
            minScale: 0.5,
            child: hasPhoto
                ? Hero(
                    tag: heroTag,
                    child: SoulfulImage(
                      imageUrl: imageUrl,
                      fit: BoxFit.contain,
                      width: double.infinity,
                      height: double.infinity,
                      placeholder: const Center(
                        child: CircularProgressIndicator(
                          color: AppConstants.goldColor,
                          strokeWidth: 2,
                        ),
                      ),
                      errorWidget: _placeholder(),
                    ),
                  )
                : _placeholder(),
          ),
        ),
      ),
    );
  }

  Widget _placeholder() {
    return Center(
      child: Icon(
        Icons.person,
        size: 96,
        color: Colors.white.withOpacity(0.25),
      ),
    );
  }
}
