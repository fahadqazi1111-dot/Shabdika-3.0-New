// lib/utils/image_util.dart - Simple working version

// ignore_for_file: empty_catches, deprecated_member_use

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import '../utils/constants.dart';

/// App-wide image disk cache. The cached_network_image default keeps only
/// ~200 objects for 30 days — a busy feed thrashes it and every avatar and
/// cover gets re-downloaded over and over. Each one of those repeat
/// responses counts as Supabase cached egress, so a large, long-lived disk
/// cache is the cheapest egress fix in the app.
class SoulfulCacheManager extends CacheManager {
  static const _cacheKey = 'soulfulImgCache';
  static SoulfulCacheManager? _instance;

  SoulfulCacheManager._()
      : super(Config(
          _cacheKey,
          stalePeriod: const Duration(days: 90),
          maxNrOfCacheObjects: 5000,
        ));

  static SoulfulCacheManager get instance =>
      _instance ??= SoulfulCacheManager._();
}

class ImageUtil {
  static final Uint8List _transparentPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='
  );

  /// Bandwidth: rewrite public Supabase storage URLs into image-
  /// transformation URLs so small UI slots stop downloading full-size
  /// originals. An avatar shown at 40 px no longer pulls its ~100 KB
  /// source — the transformed file is a few KB and CDN-cached by Supabase.
  ///
  /// Rules (width): profile_images → 160 · covers → 480 · shop_products →
  /// 480 · photos → 1080. Everything else (reels, audio, live recordings)
  /// passes through untouched. Only raster formats Supabase can transform
  /// are rewritten; anything unusual keeps its original URL.
  static String optimizedUrl(String url) {
    try {
      final u = Uri.parse(url);
      if (!u.host.endsWith('supabase.co')) return url;
      const marker = '/object/public/';
      final idx = u.path.indexOf(marker);
      if (idx < 0) return url;
      final lower = u.path.toLowerCase();
      if (!(lower.endsWith('.jpg') ||
          lower.endsWith('.jpeg') ||
          lower.endsWith('.png') ||
          lower.endsWith('.webp'))) {
        return url;
      }
      final rest = u.path.substring(idx + marker.length); // bucket + '/' + path
      final slash = rest.indexOf('/');
      if (slash <= 0) return url;
      final bucket = rest.substring(0, slash);
      final path = rest.substring(slash + 1);
      int? width;
      if (bucket == 'profile_images') {
        width = 160;
      } else if (bucket == 'shop_products') {
        width = 480;
      } else if (path.startsWith('covers/')) {
        width = 480;
      } else if (path.startsWith('photos/')) {
        width = 1080;
      }
      if (width == null) return url;
      return '${u.scheme}://${u.host}'
          '/render/image/public/$bucket/$path?width=$width&quality=78';
    } catch (_) {
      return url;
    }
  }

  static ImageProvider getImageProvider(String? imageUrl) {
    if (imageUrl == null || imageUrl.isEmpty) {
      return MemoryImage(_transparentPng);
    }

    // Network URLs
    if (imageUrl.startsWith('http://') || imageUrl.startsWith('https://')) {
      return CachedNetworkImageProvider(
        optimizedUrl(imageUrl),
        cacheManager: SoulfulCacheManager.instance,
      );
    }
    
    // Base64 Data URI
    if (imageUrl.startsWith('data:image')) {
      try {
        final base64String = imageUrl.split(',').last;
        return MemoryImage(base64Decode(base64String));
      } catch (e) {
        debugPrint("Error decoding base64 image: $e");
        return MemoryImage(_transparentPng);
      }
    }
    
    // Raw Base64 strings (fallback)
    if (imageUrl.length > 50 && !imageUrl.contains('/') && !imageUrl.contains(':')) {
       try {
        return MemoryImage(base64Decode(imageUrl));
      } catch (e) {
         debugPrint("Error decoding raw base64: $e");
      }
    }
    
    // File Paths
    try {
      final file = File(imageUrl);
      if (file.existsSync()) {
        return FileImage(file);
      }
    } catch (e) {}
    
    return MemoryImage(_transparentPng);
  }


  static Color getAvatarColor(String name) {
    if (name.isEmpty) return AppConstants.goldColor;
    final int hash = name.hashCode;
    final List<Color> colors = [
      const Color(0xFF6C63FF),
      const Color(0xFFFFA62B),
      const Color(0xFF4895EF),
      const Color(0xFFF72585),
      const Color(0xFF4CC9F0),
      const Color(0xFF7209B7),
    ];
    return colors[hash.abs() % colors.length];
  }
}

/// A unified widget that safely renders both Network URLs and Base64 Data strings.
class SoulfulImage extends StatelessWidget {
  final String? imageUrl;
  final BoxFit fit;
  final Widget? placeholder;
  final Widget? errorWidget;
  final double? width;
  final double? height;

  const SoulfulImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.cover,
    this.placeholder,
    this.errorWidget,
    this.width,
    this.height,
  });

  @override
  Widget build(BuildContext context) {
    if (imageUrl == null || imageUrl!.isEmpty) {
       return placeholder ?? Container(color: Colors.grey.shade100, child: const Icon(Icons.image, color: Colors.grey));
    }

    // If it's a network URL, use CachedNetworkImage
    if (imageUrl!.startsWith('http://') || imageUrl!.startsWith('https://')) {
      return CachedNetworkImage(
        key: ValueKey(imageUrl),
        imageUrl: ImageUtil.optimizedUrl(imageUrl!),
        cacheManager: SoulfulCacheManager.instance,
        fit: fit,
        width: width,
        height: height,
        fadeInDuration: Duration.zero,
        placeholderFadeInDuration: Duration.zero,
        placeholder: (context, url) => placeholder ?? const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        errorWidget: (context, url, error) => errorWidget ?? const Icon(Icons.broken_image),
      );
    }


    // For Base64 or local paths, use Image with our robust provider
    final provider = ImageUtil.getImageProvider(imageUrl);
    return Image(
      image: provider,
      fit: fit,
      width: width,
      height: height,
      errorBuilder: (context, error, stackTrace) => errorWidget ?? const Icon(Icons.broken_image),
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded || frame != null) return child;
        return placeholder ?? const Center(child: CircularProgressIndicator(strokeWidth: 2));
      },
    );
  }
}

// Simple Avatar Widget
class UserAvatar extends StatelessWidget {
  final String? imageUrl;
  final String name;
  final double radius;
  final VoidCallback? onTap;

  const UserAvatar({
    super.key,
    required this.name,
    this.imageUrl,
    this.radius = 18,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final avatarColor = ImageUtil.getAvatarColor(name);
    final bool isPlaceholder = imageUrl == null || imageUrl!.isEmpty;
    
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: radius * 2,
        height: radius * 2,
        decoration: BoxDecoration(
          color: avatarColor.withOpacity(0.12),
          shape: BoxShape.circle,
        ),
        clipBehavior: Clip.antiAlias,
        child: isPlaceholder
            ? _buildPlaceholder(avatarColor)
            : SoulfulImage(
                imageUrl: imageUrl,
                fit: BoxFit.cover,
                placeholder: _buildPlaceholder(avatarColor),
                errorWidget: _buildPlaceholder(avatarColor),
              ),
      ),
    );
  }

  Widget _buildPlaceholder(Color color) {
    return Center(
      child: Icon(
        Icons.person,
        color: color,
        size: radius * 1.2,
      ),
    );
  }
}