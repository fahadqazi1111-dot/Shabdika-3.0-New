// ignore_for_file: deprecated_member_use, use_build_context_synchronously, unused_import, unused_field, unused_element, prefer_final_fields, avoid_print

import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart' as fp;
import 'package:image_picker/image_picker.dart';
import '../../utils/constants.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../../services/ffmpeg_service.dart';
import '../../models/post_model.dart';
import './audio_publish_screen.dart';

class AudioRecorderScreen extends StatefulWidget {
  const AudioRecorderScreen({super.key});

  @override
  State<AudioRecorderScreen> createState() => _AudioRecorderScreenState();
}

class _AudioRecorderScreenState extends State<AudioRecorderScreen> {
  late AudioRecorder _audioRecorder;
  final SupabaseService _supabaseService = SupabaseService.instance;
  final FFmpegService _ffmpegService = FFmpegService();
  final AuthService _authService = AuthService.instance;
  final ImagePicker _imagePicker = ImagePicker();


  bool _isRecording = false;
  bool _isPaused = false;
  Duration _duration = Duration.zero;
  Timer? _timer;
  
  // State for advanced features
  String? _finalAudioPath;
  String? _bgMusicPath;
  String? _coverImagePath;
  bool _applyNoiseReduction = false;
  bool _isProcessing = false;
  String _selectedCategory = 'Audio';
  bool _isPublic = true;
  final TextEditingController _titleController = TextEditingController();

  final List<String> _categories = AppConstants.categories;

  @override
  void initState() {
    super.initState();
    _audioRecorder = AudioRecorder();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _audioRecorder.dispose();
    _titleController.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (mounted) {
        setState(() {
          _duration += const Duration(seconds: 1);
        });
      }
    });
  }

  void _stopTimer() {
    _timer?.cancel();
  }

  Future<void> _pickAudioFile() async {
    // FileType.audio crashes on iOS at the native level before the picker even
    // opens (a UIDocumentPickerViewController initialisation bug in file_picker
    // for the generic "public.audio" UTI on iOS 15+).
    // FileType.custom with explicit extensions takes the safe UIDocumentPicker
    // path and works on every iOS version without any special permissions.
    try {
      final result = await fp.FilePicker.platform.pickFiles(
        type: fp.FileType.custom,
        allowedExtensions: ['mp3', 'm4a', 'wav', 'aac', 'ogg', 'flac', 'opus', 'mp4', 'amr', '3gp'],
        allowMultiple: false,
      );
      if (result == null) return;
      final path = result.files.single.path;
      if (path == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Could not read the selected file. Try saving it to Files and picking it from there."),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }
      if (!mounted) return;
      final success = await Navigator.push<bool>(
        context,
        MaterialPageRoute(builder: (context) => AudioPublishScreen(audioPath: path)),
      );
      if (success == true) {
        if (mounted) Navigator.pop(context);
      } else {
        setState(() {
          _finalAudioPath = null;
          _duration = Duration.zero;
          _isRecording = false;
          _isPaused = false;
        });
      }
    } catch (e) {
      debugPrint('Audio file pick error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Could not open audio picker: ${e.toString().substring(0, e.toString().length.clamp(0, 120))}"),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _pickCoverImage() async {
    try {
      final XFile? image = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 800, // Optimize for memory
        maxHeight: 800,
        imageQuality: 80,
      );
      if (image != null) {
        setState(() => _coverImagePath = image.path);
      }
    } catch (e) {
      print("Recorder: Error picking cover: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Gallery Error: $e")));
      }
    }
  }

  Future<void> _pickBackgroundMusic() async {
    try {
      final result = await fp.FilePicker.platform.pickFiles(
        type: fp.FileType.audio,
        allowMultiple: false,
      );
      if (result != null && result.files.single.path != null) {
        setState(() => _bgMusicPath = result.files.single.path);
      }
    } catch (e) {
      print("Recorder: Error picking music: $e");
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("File Error: $e")));
      }
    }
  }

  Future<void> _startRecording() async {
    try {
      if (await _audioRecorder.hasPermission()) {
        final directory = await getApplicationDocumentsDirectory();
        final path = '${directory.path}/recording_${DateTime.now().millisecondsSinceEpoch}.m4a';
        
        await _audioRecorder.start(const RecordConfig(), path: path);
        
        setState(() {
          _isRecording = true;
          _isPaused = false;
          _duration = Duration.zero;
        });
        _startTimer();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Recording failed: $e")));
      }
    }
  }

  Future<void> _pauseRecording() async {
    await _audioRecorder.pause();
    _stopTimer();
    setState(() => _isPaused = true);
  }

  Future<void> _resumeRecording() async {
    await _audioRecorder.resume();
    _startTimer();
    setState(() => _isPaused = false);
  }

  Future<void> _stopRecording() async {
    _stopTimer();
    final path = await _audioRecorder.stop();
    setState(() {
      _isRecording = false;
      _isPaused = false;
      _finalAudioPath = path;
    });
    
    if (path != null) {
      final success = await Navigator.push<bool>(
        context,
        MaterialPageRoute(builder: (context) => AudioPublishScreen(audioPath: path)),
      );
      
      if (success == true) {
        if (mounted) Navigator.pop(context);
      } else {
        // Discard/Cancel logic: Reset state to allow immediate new recording
        setState(() {
          _finalAudioPath = null;
          _duration = Duration.zero;
          _isRecording = false;
          _isPaused = false;
        });
      }
    }
  }

  // Removed _showSaveDialog, _showPublishOptions, _buildOptionItem, _finalPublish methods as they are now in AudioPublishScreen

  Widget _buildChip({required IconData icon, required String label, required VoidCallback onTap}) {
    return ActionChip(
      avatar: Icon(icon, size: 16, color: AppConstants.goldColor),
      label: Text(label, style: GoogleFonts.dmSans(fontSize: 12, fontWeight: FontWeight.bold)),
      onPressed: onTap,
      backgroundColor: Colors.grey.shade100,
      side: BorderSide.none,
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, "0");
    String twoDigitMinutes = twoDigits(duration.inMinutes.remainder(60));
    String twoDigitSeconds = twoDigits(duration.inSeconds.remainder(60));
    return "$twoDigitMinutes:$twoDigitSeconds";
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppConstants.inkColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.upload_file, color: Colors.white),
            onPressed: () => _pickAudioFile(),
          ),
        ],
      ),
      body: Column(
        children: [
          const Spacer(),
          Center(
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withOpacity(0.02),
                border: Border.all(color: AppConstants.goldColor.withOpacity(0.1), width: 1),
              ),
              child: Center(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.0, end: _isRecording && !_isPaused ? 1.0 : 0.0),
                  duration: const Duration(milliseconds: 500),
                  builder: (context, value, child) {
                    return Container(
                      padding: EdgeInsets.all(20 * value),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppConstants.goldColor.withOpacity(0.05 * value),
                      ),
                      child: Icon(
                        Icons.mic_rounded,
                        size: 64 + (12 * value),
                        color: _isRecording ? AppConstants.goldColor : Colors.white24,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          const SizedBox(height: 48),
          Text(
            _formatDuration(_duration),
            style: GoogleFonts.oswald( // More precision font
              fontSize: 64,
              fontWeight: FontWeight.bold,
              color: Colors.white,
              letterSpacing: 4,
            ),
          ),
          Text(
            _isRecording ? (_isPaused ? "RECORDING PAUSED" : "RECORDING LIVE") : "TAP TO RECORD SOUL",
            style: GoogleFonts.dmSans(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: AppConstants.gold2Color.withOpacity(0.6),
              letterSpacing: 2,
            ),
          ),
          const Spacer(),
          // Controls
          Container(
            padding: const EdgeInsets.fromLTRB(48, 0, 48, 64),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildSmallControl(
                  icon: Icons.refresh,
                  onTap: _isRecording ? () {
                    _stopTimer();
                    setState(() {
                      _isRecording = false;
                      _isPaused = false;
                      _duration = Duration.zero;
                    });
                  } : null,
                ),
                _buildMainRecordButton(),
                _buildSmallControl(
                  icon: Icons.check,
                  onTap: _isRecording ? _stopRecording : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainRecordButton() {
    return GestureDetector(
      onTap: () {
        if (!_isRecording) {
          _startRecording();
        } else {
          if (_isPaused) {
            _resumeRecording();
          } else {
            _pauseRecording();
          }
        }
      },
      child: Container(
        width: 90,
        height: 90,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: AppConstants.goldColor.withOpacity(0.3), blurRadius: 20)],
        ),
        child: Icon(
          !_isRecording ? Icons.fiber_manual_record : (_isPaused ? Icons.play_arrow : Icons.pause),
          color: !_isRecording ? AppConstants.roseColor : AppConstants.inkColor,
          size: 32,
        ),
      ),
    );
  }

  Widget _buildSmallControl({required IconData icon, required VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.04),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: onTap == null ? Colors.white12 : Colors.white, size: 24),
      ),
    );
  }
}
