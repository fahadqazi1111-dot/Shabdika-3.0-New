import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../utils/time_util.dart';

/// A widget that displays a relative time (e.g. 5m ago) and automatically
/// refreshes itself every 30 seconds to ensure the time is always accurate.
class RelativeTimeText extends StatefulWidget {
  final DateTime dateTime;
  final TextStyle? style;

  const RelativeTimeText({
    super.key,
    required this.dateTime,
    this.style,
  });

  @override
  State<RelativeTimeText> createState() => _RelativeTimeTextState();
}

class _RelativeTimeTextState extends State<RelativeTimeText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Refresh every 10 seconds so brand-new posts tick from "just now" → "Ns" promptly
    _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Text(
      TimeUtil.formatRelative(widget.dateTime),
      style: widget.style ?? GoogleFonts.dmSans(
        fontSize: 12,
        color: Colors.grey,
      ),
    );
  }
}
