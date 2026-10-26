import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../models/post_model.dart';

/// Global singleton that owns the single AudioPlayer instance.
/// Only one audio track plays at a time across the entire app.
class AudioManager {
  AudioManager._();
  static final AudioManager instance = AudioManager._();

  final AudioPlayer player = AudioPlayer();
  String? currentPostId;

  bool isActive(String postId) => currentPostId == postId;

  Future<void> play(PostModel post) async {
    if (post.audioUrl == null || post.audioUrl!.isEmpty) return;

    if (currentPostId == post.id) {
      await player.play();
      return;
    }

    currentPostId = post.id;
    try {
      await player.stop();
      final isRemote = post.audioUrl!.startsWith('http') || post.audioUrl!.startsWith('data:');
      final source = isRemote
          ? LockCachingAudioSource(
              Uri.parse(post.audioUrl!),
              tag: MediaItem(
                id: post.id,
                album: post.authorName,
                title: post.title ?? 'Soulful Poetry',
                artUri: (post.coverImageUrl != null && post.coverImageUrl!.startsWith('http'))
                    ? Uri.parse(post.coverImageUrl!)
                    : null,
              ),
            )
          : AudioSource.file(
              post.audioUrl!,
              tag: MediaItem(
                id: post.id,
                album: post.authorName,
                title: post.title ?? 'Soulful Poetry',
              ),
            );
      await player.setAudioSource(source);
      await player.play();
    } catch (e) {
      debugPrint('AudioManager.play error: $e');
      currentPostId = null;
    }
  }

  Future<void> pause() async => player.pause();

  Future<void> stop() async {
    await player.stop();
    currentPostId = null;
  }
}
