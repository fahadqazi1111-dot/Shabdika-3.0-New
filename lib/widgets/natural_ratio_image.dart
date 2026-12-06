import 'package:flutter/material.dart';

import '../utils/image_util.dart';

/// Task 46 — renders an image at its NATURAL aspect ratio so long photos and
/// reel covers are never cropped. The old fixed `AspectRatio` + `BoxFit.cover`
/// chopped tall media top/bottom in the feed and detail view.
///
/// The intrinsic size is resolved from the image provider; until the first
/// frame arrives a square placeholder keeps the card layout stable. Extreme
/// ratios are clamped to [minRatio]..[maxRatio] with `BoxFit.contain`
/// letterboxing, so even a 1:10 screenshot can't create an endless card and
/// wide panoramas stay reasonable — the image itself is never cropped.
class NaturalRatioImage extends StatefulWidget {
  final String imageUrl;
  final double minRatio;
  final double maxRatio;
  final Color letterboxColor;

  /// Optional children painted over the media inside a StackFit.expand Stack
  /// (play buttons, gradients, badges). They receive the final image bounds.
  final List<Widget> overlayChildren;

  const NaturalRatioImage({
    super.key,
    required this.imageUrl,
    this.minRatio = 0.5,
    this.maxRatio = 1.91,
    this.letterboxColor = const Color(0xFF141420),
    this.overlayChildren = const [],
  });

  @override
  State<NaturalRatioImage> createState() => _NaturalRatioImageState();
}

class _NaturalRatioImageState extends State<NaturalRatioImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  int? _imageWidth;
  int? _imageHeight;
  bool _failed = false; // Task 50 — surface load errors instead of a blank box

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_listener == null) _attach();
  }

  @override
  void didUpdateWidget(covariant NaturalRatioImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _imageWidth = null;
      _imageHeight = null;
      _failed = false;
      _attach();
    }
  }

  void _attach() {
    final oldStream = _stream;
    final oldListener = _listener;
    _failed = false;
    final newStream = ImageUtil.getImageProvider(
      widget.imageUrl,
    ).resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener(
      _onImage,
      // Task 50 — never stay on the silent placeholder forever: a failed
      // image now swaps to an explicit "media unavailable" state so the
      // feed never shows an unexplained dark blank box.
      onError: (Object e, StackTrace? s) {
        if (mounted && !_failed) setState(() => _failed = true);
      },
    );
    newStream.addListener(_listener!);
    _stream = newStream;
    // Fresh listeners replay the cached frame instantly; drop the old one only
    // when the underlying stream actually changed.
    if (oldStream != null &&
        oldListener != null &&
        !identical(oldStream, newStream)) {
      oldStream.removeListener(oldListener);
    }
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    final w = info.image.width;
    final h = info.image.height;
    info.dispose(); // we only read dimensions — release the handle
    if (!mounted) return;
    if (w != _imageWidth || h != _imageHeight) {
      setState(() {
        _imageWidth = w;
        _imageHeight = h;
      });
    }
  }

  @override
  void dispose() {
    final s = _stream;
    final l = _listener;
    if (s != null && l != null) s.removeListener(l);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = _imageWidth;
    final h = _imageHeight;

    // Task 52 — ROOT CAUSE of the "feed goes blank forever + infinite blank on
    // scroll" bug: the old code returned `Stack(fit: StackFit.expand)` DIRECTLY
    // when overlayChildren existed (every reel card in the feed). Inside a
    // ListView item the height is UNBOUNDED, so StackFit.expand forced children
    // to Size(width, INFINITY) — an aspect ratio cannot be computed against an
    // infinite height and the layout phase explodes. Build-time guards
    // (_guardFeedItem) can never catch it because layout errors happen AFTER
    // build — the whole sliver dies and everything below renders blank.
    // FIX: AspectRatio is now ALWAYS the outermost widget. It resolves a
    // BOUNDED box (width from the viewport, height = width / ratio) in every
    // state, and the Stack lives INSIDE that bounded box — an infinite
    // constraint can now never reach it, with or without overlays.
    double ratio = 1.0; // loading / failed states keep a stable square box
    Widget media;
    if (_failed) {
      media = ColoredBox(
        color: widget.letterboxColor,
        child: const Center(
          child: Icon(Icons.image_not_supported_outlined,
              size: 40, color: Colors.white38),
        ),
      );
    } else if (w == null || h == null || w == 0 || h == 0) {
      media = ColoredBox(
        color: widget.letterboxColor,
        child: const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Colors.white70,
            ),
          ),
        ),
      );
    } else {
      final natural = w / h;
      ratio = natural.clamp(widget.minRatio, widget.maxRatio).toDouble();
      final exactFit = (natural - ratio).abs() < 0.01;
      media = Image(
        image: ImageUtil.getImageProvider(widget.imageUrl),
        // Exact ratio → cover shows every pixel; clamped extremes letterbox.
        fit: exactFit ? BoxFit.cover : BoxFit.contain,
        alignment: Alignment.center,
      );
    }

    return AspectRatio(
      aspectRatio: ratio,
      child: Stack(
        fit: StackFit.expand,
        children: [media, ...widget.overlayChildren],
      ),
    );
  }
}
