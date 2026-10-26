// ignore_for_file: deprecated_member_use, use_build_context_synchronously, unused_import, unused_local_variable

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../utils/sound_util.dart';
import '../utils/constants.dart';
import '../utils/app_theme.dart';
import '../utils/time_util.dart';
import '../utils/format_util.dart';
import '../models/post_model.dart';
import '../widgets/soulful_audio_player_widget.dart';
import '../widgets/comments_bottom_sheet.dart';
import '../screens/profile/user_list_screen.dart';
import '../services/supabase_service.dart';
import '../services/auth_service.dart';
import '../screens/edit_post_screen.dart';
import 'package:share_plus/share_plus.dart';
import '../models/comment_model.dart';
import '../models/user_model.dart';
import '../utils/image_util.dart';
import '../widgets/badge_icon.dart';
import 'home_screen.dart';
import '../widgets/social_post_content.dart';
import '../widgets/clickable_caption.dart';
import '../widgets/relative_time_text.dart';
import '../widgets/post_options_sheet.dart';

class PostDetailScreen extends StatefulWidget {
  final PostModel post;
  const PostDetailScreen({super.key, required this.post});

  @override
  State<PostDetailScreen> createState() => _PostDetailScreenState();
}

class _PostDetailScreenState extends State<PostDetailScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final GlobalKey _contentKey = GlobalKey();
  bool _isDownloading = false;
  late PostModel _post;
  bool _isLiked = false;
  bool _isReposted = false;
  bool _isSaved = false;
  int _liveRepostCount = 0;
  late Stream<PostModel?> _repostCountStream;
  
  String _displayAuthorUid = '';
  String _displayAuthorName = '';
  String? _displayAuthorImage;

  late Stream<UserModel?> _authorStream;
  late Stream<List<CommentModel>> _commentsStream;
  late Stream<PostModel?> _postStream;

  @override
  void initState() {
    super.initState();
    _post = widget.post;
    final targetId = _post.originalPostId ?? _post.id;

    _displayAuthorUid   = _post.authorUid;
    _displayAuthorName  = _post.authorName;
    _displayAuthorImage = _post.authorImage;

    _authorStream   = _supabaseService.getUserStream(_displayAuthorUid);
    _commentsStream = _supabaseService.getCommentsStream(targetId);
    _postStream     = _supabaseService.getPostStream(targetId);
    
    _repostCountStream = _supabaseService.getPostStream(targetId);

    if (_post.originalPostId != null) {
      _supabaseService.getPostStream(_post.originalPostId!).first.then((originalPost) {
        if (originalPost != null && mounted) {
          setState(() {
            _displayAuthorUid   = originalPost.authorUid;
            _displayAuthorName  = originalPost.authorName;
            _displayAuthorImage = originalPost.authorImage;
            _authorStream = _supabaseService.getUserStream(_displayAuthorUid);
            
            _post = _post.copyWith(
              audioUrl: originalPost.audioUrl,
              coverImageUrl: originalPost.coverImageUrl,
              content: originalPost.content,
              title: originalPost.title,
            );
          });
        }
      });
    }

    // Fetch fresh data immediately so counts/content are never stale on open.
    _supabaseService.getPost(targetId).then((fresh) {
      if (fresh != null && mounted) {
        setState(() => _post = _post.copyWith(
          likesCount: fresh.likesCount,
          commentsCount: fresh.commentsCount,
          sharesCount: fresh.sharesCount,
          repostsCount: fresh.repostsCount,
          recentLikes: fresh.recentLikes,
          content: fresh.content ?? _post.content,
          title: fresh.title ?? _post.title,
        ));
      }
    });

    _checkStatus();
  }


  void _checkStatus() {
  final targetId = _post.originalPostId ?? _post.id;
  
  SupabaseService.instance.isPostSavedStream(targetId).listen((saved) {
    if (mounted) setState(() => _isSaved = saved);
  });
  
  SupabaseService.instance.isPostLikedStream(targetId).listen((liked) {
    if (mounted) setState(() => _isLiked = liked);
  });
  
  SupabaseService.instance.isPostRepostedStream(targetId).listen((reposted) {
    if (mounted) setState(() => _isReposted = reposted);
  });
  
  // Update repost count from stream
  _repostCountStream.listen((updatedPost) {
    if (mounted && updatedPost != null) {
      setState(() {
        _liveRepostCount = updatedPost.repostsCount;
      });
    }
  });
  
  // Update counts AND content whenever the post row changes.
  _postStream.listen((updatedPost) {
    if (mounted && updatedPost != null) {
      setState(() => _post = _post.copyWith(
        likesCount:    updatedPost.likesCount,
        commentsCount: updatedPost.commentsCount,
        sharesCount:   updatedPost.sharesCount,
        repostsCount:  updatedPost.repostsCount,
        recentLikes:   updatedPost.recentLikes,
        content:       updatedPost.content ?? _post.content,
        title:         updatedPost.title ?? _post.title,
        caption:       updatedPost.caption ?? _post.caption,
      ));
    }
  });
}

  void _handleToggleLike() {
    setState(() {
      if (_isLiked) {
        _isLiked = false;
        _post = _post.copyWith(likesCount: _post.likesCount - 1);
      } else {
        _isLiked = true;
        SoundUtil.playLikeSound();
        _post = _post.copyWith(likesCount: _post.likesCount + 1);
      }
    });
    SupabaseService.instance.toggleLike(_post.id, originalPostId: _post.originalPostId);
  }

  void _handleToggleRepost() async {
  SoundUtil.playRepostSound();
  
  // Optimistic update
  final newRepostedState = !_isReposted;
  final newRepostCount = newRepostedState ? _liveRepostCount + 1 : _liveRepostCount - 1;
  
  setState(() {
    _isReposted = newRepostedState;
    _liveRepostCount = newRepostCount;
  });
  
  await _supabaseService.toggleRepost(_post);
}

  void _showComments() {
    final targetId = _post.originalPostId ?? _post.id;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => CommentsBottomSheet(postId: targetId),
    );
  }

  void _showOptions() {
    PostOptionsSheet.show(
      context: context,
      post: _post,
      onHide: () => Navigator.pop(context),
      onDeleted: (_) => Navigator.pop(context),
      onBlocked: (_) => Navigator.pop(context),
      onEdited: (updated) {
        if (mounted) setState(() => _post = updated);
      },
      isPublic: _post.isPublic,
      onMakePrivate: () {
        _supabaseService.updatePostStatus(_post.id, isPublic: !_post.isPublic);
        if (mounted) setState(() => _post = _post.copyWith(isPublic: !_post.isPublic));
      },
      isDraft: _post.status == 'draft',
      onPublishDraft: () async {
        final nav = Navigator.of(context);
        await _supabaseService.publishDraft(_post.id);
        if (mounted) {
          SupabaseService.tabSwitchNotifier.value = 0;
          nav.popUntil((route) => route.settings.name == '/main' || route.isFirst);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    return Scaffold(
      backgroundColor: col.bg,
      appBar: AppBar(
        backgroundColor: col.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        title: Text("POST", style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, letterSpacing: 2, color: col.ink)),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: col.ink),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.more_vert, color: col.ink),
            onPressed: _showOptions,
          ),
        ],
      ),
      body: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(),
            _buildContent(),
            _buildActionButtons(),
            _buildLikesAndCaption(),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: StreamBuilder<UserModel?>(
        stream: _authorStream,
        initialData: _displayAuthorName != 'Writer' ? UserModel(
          uid: _displayAuthorUid,
          name: _displayAuthorName,
          username: _post.authorUsername ?? 'writer',
          email: _post.authorUsername != null ? "${_post.authorUsername}@shabdka.com" : "writer@shabdka.com",
          profileImageUrl: _displayAuthorImage,
          categories: [],
          createdAt: DateTime.now(),
        ) : null,
        builder: (context, snapshot) {
          final liveUser = snapshot.data;
          final name     = (liveUser?.name != null && liveUser!.name.isNotEmpty) 
              ? liveUser.name 
              : (_displayAuthorName != 'Writer' ? _displayAuthorName : "Writer");
          final imageUrl = liveUser?.profileImageUrl ?? _displayAuthorImage;
          final isVerified = liveUser?.isVerified ?? false;

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => ProfileScreen(uid: _displayAuthorUid)),
              );
            },
            child: Row(
              children: [
                UserAvatar(name: name, imageUrl: imageUrl, radius: 18),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.of(context).text),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (isVerified || _post.authorIsAdmin)
                            const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: Icon(Icons.verified, color: Colors.blue, size: 14),
                            ),
                          if (_post.authorIsAdmin)
                            const Padding(
                              padding: EdgeInsets.only(left: 4),
                              child: BadgeIcon(badgeId: 'admin', size: 14),
                            ),
                        ],
                      ),
                      if (_post.formattedAuthorUsername.isNotEmpty)
                        Text(
                          _post.formattedAuthorUsername,
                          style: GoogleFonts.dmSans(fontSize: 11, color: AppConstants.goldColor, fontWeight: FontWeight.w600),
                        ),
                      Text(
                        (['GHAZAL', 'STORY', 'AUDIO'].contains(_post.category.toUpperCase()))
                            ? _post.category.toUpperCase()
                            : "POETRY",
                        style: GoogleFonts.dmSans(fontSize: 10, color: AppColors.of(context).muted, fontWeight: FontWeight.bold, letterSpacing: 1),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
      ),
    );
  }

  Widget _buildContent() {
    return RepaintBoundary(
      key: _contentKey,
      child: SocialPostContent(post: _post, isDetailView: true),
    );
  }

  Future<void> _downloadPost() async {
    if (_isDownloading) return;
    setState(() => _isDownloading = true);
    try {
      if (_post.type == 'audio' && _post.audioUrl != null) {
        final response = await http.get(Uri.parse(_post.audioUrl!));
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/shabdika_${_post.id}.mp3');
        await file.writeAsBytes(response.bodyBytes);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(file.path, mimeType: 'audio/mpeg')],
          subject: _post.title ?? 'Audio from शब्दिका',
        ));
      } else {
        final bytes = await _captureWithLogo();
        if (bytes == null) return;
        final dir = await getTemporaryDirectory();
        final file = File('${dir.path}/shabdika_${_post.id}.png');
        await file.writeAsBytes(bytes);
        await SharePlus.instance.share(ShareParams(
          files: [XFile(file.path, mimeType: 'image/png')],
          subject: _post.title ?? 'A soulful piece from शब्दिका',
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  // Captures the actual rendered post widget and stamps the logo badge on top.
  Future<Uint8List?> _captureWithLogo() async {
    final boundary = _contentKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;

    final contentImg = await boundary.toImage(pixelRatio: 3.0);
    final w = contentImg.width.toDouble();
    final h = contentImg.height.toDouble();

    // Load app logo from asset bundle
    final logoData = await rootBundle.load('assets/images/logo.jpeg');
    final logoCodec = await ui.instantiateImageCodec(
      logoData.buffer.asUint8List(), targetWidth: 54, targetHeight: 54,
    );
    final logoImg = (await logoCodec.getNextFrame()).image;

    // Composite: post content + logo badge top-left
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

    canvas.drawImage(contentImg, Offset.zero, Paint());

    const double px = 3.0;
    const double left = 18 * px;
    const double top = 18 * px;
    const double logoSz = 18 * px;
    const double padH = 8 * px;
    const double padV = 6 * px;
    const double gap = 5 * px;

    // Measure "शब्दिका" label
    final pb = ui.ParagraphBuilder(ui.ParagraphStyle(maxLines: 1))
      ..pushStyle(ui.TextStyle(
        color: AppConstants.goldColor,
        fontSize: 12 * px,
        fontWeight: FontWeight.bold,
      ))
      ..addText('शब्दिका');
    final para = pb.build()..layout(const ui.ParagraphConstraints(width: 300));
    final textW = para.maxIntrinsicWidth;

    final badgeW = padH + logoSz + gap + textW + padH;
    final badgeH = padV * 2 + logoSz;

    // Badge background pill
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, badgeW, badgeH),
        Radius.circular(10 * px),
      ),
      Paint()..color = const Color(0xCC000000),
    );

    // Rounded logo
    final logoRect = Rect.fromLTWH(left + padH, top + padV, logoSz, logoSz);
    final logoRRect = RRect.fromRectAndRadius(logoRect, Radius.circular(4 * px));
    canvas.save();
    canvas.clipRRect(logoRRect);
    canvas.drawImageRect(
      logoImg,
      Rect.fromLTWH(0, 0, logoImg.width.toDouble(), logoImg.height.toDouble()),
      logoRect,
      Paint(),
    );
    canvas.restore();

    // App name label
    canvas.drawParagraph(para, Offset(left + padH + logoSz + gap, top + padV));

    final picture = recorder.endRecording();
    final combined = await picture.toImage(contentImg.width, contentImg.height);
    final data = await combined.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  }

// In PostDetailScreen - Update _buildActionButtons

Widget _buildActionButtons() {
  final originalId = _post.originalPostId ?? _post.id;
  
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    child: Row(
      children: [
        _buildActionIcon(
          icon: _isLiked ? Icons.favorite : Icons.favorite_border,
          color: _isLiked ? AppConstants.roseColor : AppColors.of(context).ink,
          count: _post.likesCount,
          onTap: _handleToggleLike,
        ),
        const SizedBox(width: 24),
        
        StreamBuilder<List<CommentModel>>(
          stream: _commentsStream,
          builder: (context, snapshot) {
            final count = snapshot.data?.length ?? _post.commentsCount;
            return _buildActionIcon(
              icon: Icons.chat_bubble_outline,
              count: count,
              onTap: _showComments,
            );
          }
        ),
        const SizedBox(width: 24),

        // USE _liveRepostCount HERE
        _buildActionIcon(
          icon: Icons.repeat,
          color: _isReposted ? Colors.green.shade600 : AppColors.of(context).ink,
          count: _liveRepostCount,
          onTap: _handleToggleRepost,
        ),
        const SizedBox(width: 24),

        _buildActionIcon(
          icon: Icons.send_rounded,
          count: _post.sharesCount,
          onTap: () async {
            await SharePlus.instance.share(ShareParams(
              text: 'https://shabkda-4a767.web.app/post/${_post.id}',
            ));
            _supabaseService.incrementShareCount(_post.id);
          },
          isShare: true,
        ),
        const Spacer(),
        
        IconButton(
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(_isSaved ? Icons.bookmark : Icons.bookmark_border, size: 28, color: _isSaved ? AppConstants.goldColor : AppColors.of(context).ink),
          onPressed: () {
            final targetId = _post.originalPostId ?? _post.id;
            setState(() => _isSaved = !_isSaved);
            _supabaseService.toggleSavePost(targetId);
          },
        ),
        const SizedBox(width: 8),
        _isDownloading
            ? SizedBox(
                width: 22, height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.of(context).ink),
              )
            : IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: Icon(Icons.download_rounded, size: 26, color: AppColors.of(context).ink),
                onPressed: _downloadPost,
              ),
      ],
    ),
  );
}

  Widget _buildLikesAndCaption() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StreamBuilder<PostModel?>(
            stream: _postStream,
            builder: (context, postSnap) {
              final post = postSnap.data ?? _post;
              if (post.likesCount <= 0) return const SizedBox.shrink();

              return StreamBuilder<List<UserModel>>(
                stream: _supabaseService.getFollowingStream(AuthService.instance.currentUid ?? ""),
                builder: (context, followingSnap) {
                  final following = followingSnap.data ?? [];
                  String? followedName;
                  
                  for (var likerUid in post.recentLikes) {
                    final f = following.where((u) => u.uid == likerUid).firstOrNull;
                    if (f != null) {
                      followedName = f.name;
                      break;
                    }
                  }

                  return GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => UserListScreen(
                            title: "Likes",
                            userStream: _supabaseService.getPostLikesStream(post.id),
                          ),
                        ),
                      );
                    },
                    child: Text(
                      FormatUtil.formatLikeString(
                        likesCount: post.likesCount,
                        isLikedByMe: _isLiked,
                        followedUserWhoLiked: followedName,
                      ),
                      style: GoogleFonts.dmSans(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  );
                }
              );
            }
          ),
          const SizedBox(height: 8),
          StreamBuilder<UserModel?>(
            stream: _authorStream,
            initialData: _displayAuthorName != 'Writer' ? UserModel(
              uid: _displayAuthorUid,
              name: _displayAuthorName,
              username: _post.authorUsername ?? 'writer',
              email: _post.authorUsername != null ? "${_post.authorUsername}@shabdka.com" : "writer@shabdka.com",
              profileImageUrl: _displayAuthorImage,
              categories: [],
              createdAt: DateTime.now(),
            ) : null,
            builder: (context, snapshot) {
              final liveUser = snapshot.data;
              final name = (liveUser?.name != null && liveUser!.name.isNotEmpty) 
                  ? liveUser.name 
                  : (_displayAuthorName != 'Writer' ? _displayAuthorName : "Writer");
              
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_post.caption != null && _post.caption!.isNotEmpty) ...[
                    ClickableCaption(
                      authorName: name,
                      authorUid: _post.authorUid,
                      text: _post.caption!,
                      style: GoogleFonts.dmSans(fontSize: 14, color: AppColors.of(context).text),
                    ),
                  ] else ...[
                    Text(name, style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: AppColors.of(context).text)),
                  ],
                ],
              );
            }
          ),
          const SizedBox(height: 8),
          RelativeTimeText(
            dateTime: _post.createdAt,
            style: GoogleFonts.dmSans(fontSize: 11, color: AppColors.of(context).muted, letterSpacing: 0.5),
          ),
        ],
      ),
    );
  }


  Widget _buildActionIcon({required IconData icon, required int count, required VoidCallback onTap, Color? color, bool isShare = false}) {
    final col = AppColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          isShare
              ? Transform.rotate(angle: -0.4, child: Icon(icon, size: 28, color: color ?? col.ink))
              : Icon(icon, size: 28, color: color ?? col.ink),
          if (count > 0) ...[
            const SizedBox(width: 4),
            Text(
              FormatUtil.formatCount(count),
              style: GoogleFonts.dmSans(fontSize: 14, fontWeight: FontWeight.bold, color: col.ink),
            ),
          ],
        ],
      ),
    );
  }

}

