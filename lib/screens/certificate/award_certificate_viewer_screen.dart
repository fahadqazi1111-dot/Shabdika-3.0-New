import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gal/gal.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/award_certificate.dart';
import '../../utils/constants.dart';
import '../../widgets/award_certificate_view.dart';

/// ─────────────────────────────────────────────────────────────────────────
/// SHABDIKA 2.0 — Full-screen award certificate viewer.
///
/// Renders the certificate with its template, then offers:
///   • Save to Gallery (original render, 3x pixel ratio)
///   • Share (PNG via the system share sheet)
/// ─────────────────────────────────────────────────────────────────────────

class AwardCertificateViewerScreen extends StatefulWidget {
  final AwardCertificate certificate;

  const AwardCertificateViewerScreen({super.key, required this.certificate});

  @override
  State<AwardCertificateViewerScreen> createState() =>
      _AwardCertificateViewerScreenState();
}

class _AwardCertificateViewerScreenState extends State<AwardCertificateViewerScreen> {
  final GlobalKey _captureKey = GlobalKey();
  bool _busy = false;

  Future<Uint8List?> _renderBytes() async {
    try {
      final boundary = _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } catch (e) {
      debugPrint('AwardCertificateViewer._renderBytes: $e');
      return null;
    }
  }

  Future<void> _saveToGallery() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await _renderBytes();
      if (bytes == null) throw Exception('Render failed');
      if (!await Gal.hasAccess(toAlbum: true)) {
        final granted = await Gal.requestAccess(toAlbum: true);
        if (!granted) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Gallery permission is needed to save the certificate.'),
            behavior: SnackBarBehavior.floating,
          ));
          return;
        }
      }
      await Gal.putImageBytes(
        bytes,
        album: 'Shabdika Certificates',
        name: 'Shabdika_${widget.certificate.certificateCode}.png',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Certificate saved to your gallery.'),
        backgroundColor: Colors.green,
        behavior: SnackBarBehavior.floating,
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Couldn\'t save the certificate. Check gallery permission.'),
        behavior: SnackBarBehavior.floating,
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await _renderBytes();
      if (bytes == null) throw Exception('Render failed');
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/Shabdika_${widget.certificate.certificateCode}.png');
      await file.writeAsBytes(bytes);
      await Share.shareXFiles(
        [XFile(file.path)],
        subject: 'Shabdika Certificate — ${widget.certificate.categoryLabel}',
        text:
            'I received the "${widget.certificate.categoryLabel}" award on Shabdika (${widget.certificate.monthLabel})!',
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Couldn\'t share the certificate.'),
        behavior: SnackBarBehavior.floating,
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cert = widget.certificate;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          'Award Certificate',
          style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, color: Colors.white),
        ),
        actions: [
          IconButton(
            tooltip: 'Save to gallery',
            onPressed: _busy ? null : _saveToGallery,
            icon: const Icon(Icons.save_alt_rounded),
          ),
          IconButton(
            tooltip: 'Share',
            onPressed: _busy ? null : _share,
            icon: const Icon(Icons.ios_share_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: InteractiveViewer(
                maxScale: 4,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: AwardCertificateView(certificate: cert, captureKey: _captureKey),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${cert.categoryLabel}  •  ${cert.monthLabel}\nID ${cert.certificateCode}',
                      style: GoogleFonts.dmSans(color: Colors.white60, fontSize: 12, height: 1.5),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _saveToGallery,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppConstants.goldColor,
                      foregroundColor: Colors.black,
                    ),
                    icon: _busy
                        ? const SizedBox(
                            width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                        : const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Save'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _busy ? null : _share,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                    ),
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('Share'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
