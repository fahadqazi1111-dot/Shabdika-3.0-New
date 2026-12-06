import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';

class SoundUtil {
  // Utilizing persistent players to eliminate instantiation latency
  static final AudioPlayer _likePlayer = AudioPlayer()..setPlayerMode(PlayerMode.lowLatency);
  static final AudioPlayer _commentPlayer = AudioPlayer()..setPlayerMode(PlayerMode.lowLatency);
  
  static Future<void> init() async {
    try {
      await _likePlayer.setSource(AssetSource('sounds/like.mp3'));
      await _commentPlayer.setSource(AssetSource('sounds/comment.mp3'));
    } catch (e) {
      debugPrint("Error preloading sounds: $e");
    }
  }

  static Future<void> playLikeSound() async {
    HapticFeedback.lightImpact();
    try {
      // Seek to beginning and play for instant response
      await _likePlayer.stop();
      await _likePlayer.play(AssetSource('sounds/like.mp3'), volume: 1.0);
    } catch (_) {
      SystemSound.play(SystemSoundType.click);
    }
  }

  static Future<void> playCommentSound() async {
    HapticFeedback.mediumImpact();
    try {
      await _commentPlayer.stop();
      await _commentPlayer.play(AssetSource('sounds/comment.mp3'), volume: 1.0);
    } catch (_) {
      SystemSound.play(SystemSoundType.click);
    }
  }

  static Future<void> playRepostSound() async {
    HapticFeedback.mediumImpact(); 
    SystemSound.play(SystemSoundType.click);
  }

  static Future<void> playUnrepostSound() async {
    HapticFeedback.selectionClick(); 
    try {
      await _commentPlayer.stop();
      await _commentPlayer.play(AssetSource('sounds/comment.mp3'), volume: 0.6);
    } catch (_) {
      SystemSound.play(SystemSoundType.click);
    }
  }
}
