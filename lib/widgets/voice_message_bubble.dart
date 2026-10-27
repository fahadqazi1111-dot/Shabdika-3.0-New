import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../utils/app_theme.dart';
import '../utils/constants.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — voice-note bubble, shared by 1:1 DM chats AND public
/// chat rooms. Takes raw fields (not a message model) so both screens can
/// reuse it. One SHARED AudioPlayer for the whole app: starting a note
/// pauses the previous one. Playback state lives in statics; bubbles
/// rebuild from a single ValueNotifier tick. Playback always uses the
/// remote URL so both the sender and the receiver hear the same thing.
/// ─────────────────────────────────────────────────────────────────────────

class VoiceMessageBubble extends StatefulWidget {
  final String id; // stable per-message id (drives shared-player state)
  final String? mediaUrl;
  final int durationSeconds;
  final bool mine;
  final DateTime createdAt;
  final bool read; // read receipt for my own voice notes (DMs only)
  final VoidCallback? onLongPress; // DM: unsend / delete-for-me options

  const VoiceMessageBubble({
    super.key,
    required this.id,
    required this.mediaUrl,
    required this.durationSeconds,
    required this.mine,
    required this.createdAt,
    this.read = false,
    this.onLongPress,
  });

  @override
  State<VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

class _VoiceMessageBubbleState extends State<VoiceMessageBubble> {
  static final ap.AudioPlayer _player = ap.AudioPlayer();
  static final ValueNotifier<int> _tick = ValueNotifier<int>(0);
  static String? _activeId; // message id currently loaded in the player
  static bool _playing = false;
  static Duration _pos = Duration.zero;
  static bool _failed = false;
  static bool _bound = false;

  static void _bindListeners() {
    if (_bound) return;
    _bound = true;
    // audioplayers 5.2.1 API: onPositionChanged (fires ~every 200ms while playing)
    _player.onPositionChanged.listen((d) {
      if (_playing) {
        _pos = d;
        _tick.value++;
      }
    });
    _player.onPlayerComplete.listen((_) {
      _playing = false;
      _pos = Duration.zero;
      _tick.value++;
    });
  }

  bool get _isThis => _activeId == widget.id;

  String _fmt(int totalSeconds) {
    final m = (totalSeconds ~/ 60).toString();
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  String _stamp(DateTime t) {
    final local = t.toLocal();
    final h = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final m = local.minute.toString().padLeft(2, '0');
    final ap_ = local.hour >= 12 ? 'pm' : 'am';
    return '$h:$m $ap_';
  }

  Future<void> _toggle() async {
    final url = widget.mediaUrl;
    if (url == null || url.isEmpty) return;
    _bindListeners();
    try {
      _failed = false;
      if (_isThis && _playing) {
        await _player.pause();
        _playing = false;
      } else if (_isThis && !_playing) {
        await _player.resume();
        _playing = true;
      } else {
        await _player.stop();
        await _player.play(ap.UrlSource(url));
        _activeId = widget.id;
        _playing = true;
        _pos = Duration.zero;
      }
    } catch (e) {
      debugPrint('VoiceMessageBubble.toggle: $e');
      _playing = false;
      _failed = true;
    }
    _tick.value++;
  }

  @override
  Widget build(BuildContext context) {
    final col = AppColors.of(context);
    final alignRight = widget.mine;
    final bubbleColor =
        widget.mine ? AppConstants.inkColor : col.card;

    final total = widget.durationSeconds;
    final double progress = _isThis && total > 0
        ? (_pos.inMilliseconds / (total * 1000)).clamp(0.0, 1.0)
        : 0.0;

    return Align(
      alignment: alignRight ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: widget.onLongPress,
        child: Container(
        margin: EdgeInsets.only(
          top: 3,
          bottom: 3,
          left: alignRight ? 56 : 0,
          right: alignRight ? 0 : 56,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: bubbleColor,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(alignRight ? 16 : 4),
            bottomRight: Radius.circular(alignRight ? 4 : 16),
          ),
        ),
        child: ValueListenableBuilder<int>(
          valueListenable: _tick,
          builder: (_, __, ___) {
            final playing = _isThis && _playing;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: _toggle,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: widget.mine
                          ? Colors.white24
                          : AppConstants.inkColor.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: widget.mine ? Colors.white : AppConstants.inkColor,
                      size: 22,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 118,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 4,
                          backgroundColor: widget.mine
                              ? Colors.white24
                              : col.border,
                          valueColor: AlwaysStoppedAnimation<Color>(
                              widget.mine ? Colors.white : AppConstants.inkColor),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        (_failed && _isThis)
                            ? 'Play nahi ho paya'
                            : _fmt(total > 0 ? total : 1),
                        style: GoogleFonts.dmSans(
                            fontSize: 11.5,
                            color: widget.mine ? Colors.white70 : col.subtext),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _stamp(widget.createdAt),
                  style: GoogleFonts.dmSans(
                      fontSize: 10,
                      color: widget.mine ? Colors.white54 : col.subtext),
                ),
                if (widget.mine) ...[
                  const SizedBox(width: 4),
                  Icon(
                    widget.read
                        ? Icons.done_all_rounded
                        : Icons.done_rounded,
                    size: 13,
                    color: Colors.white54,
                  ),
                ],
              ],
            );
          },
        ),
        ),
      ),
    );
  }
}
