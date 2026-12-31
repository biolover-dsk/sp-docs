// Claude Part 1: smooth PDF viewer for SP Docs.
//
// Why pdfrx/PDFium instead of the old printing-raster ListView:
// PDFium renders pages natively (tiled, cached, cancellable), so
// scrolling stays smooth and memory stays bounded even on 90-1000
// page PDFs. The old reader (pen, add page, rotate, crop, search...)
// is still one tap away in reader.dart; this widget is only the
// default *reading* surface.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

/// Reading colour modes for the smooth viewer.
enum SmoothColorMode { light, sepia, dark }

ColorFilter smoothColorFilter(SmoothColorMode mode) {
  switch (mode) {
    case SmoothColorMode.light:
      return const ColorFilter.matrix(
          [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0]);
    case SmoothColorMode.sepia:
      return const ColorFilter.matrix([
        0.393, 0.769, 0.189, 0, 0,
        0.349, 0.686, 0.168, 0, 0,
        0.272, 0.534, 0.131, 0, 0,
        0, 0, 0, 1, 0,
      ]);
    case SmoothColorMode.dark:
      // Night invert: white paper becomes dark, text becomes light.
      return const ColorFilter.matrix([
        -0.92, 0, 0, 0, 235,
        0, -0.92, 0, 0, 235,
        0, 0, -0.88, 0, 245,
        0, 0, 0, 1, 0,
      ]);
  }
}

Color smoothBackground(SmoothColorMode mode) => switch (mode) {
      SmoothColorMode.light => Colors.transparent,
      SmoothColorMode.sepia => const Color(0xFFF3E5C8),
      SmoothColorMode.dark => const Color(0xFF17131F),
    };

class SmoothPdfViewer extends StatefulWidget {
  final Uint8List bytes;
  final String name;
  final int initialPage; // 0-based
  final int pageCount;
  final SmoothColorMode colorMode;

  /// Called with the 0-based page whenever the visible page changes.
  final ValueChanged<int>? onPageChanged;

  /// One-screen read+edit: overlay (ink / photos / notes, in page
  /// fractions) drawn on the same PdfViewer page. Entering edit mode
  /// never re-renders the page raster.
  final Widget Function(int page, Size pageSize)? pageOverlayBuilder;

  /// False while a pen tool / photo is being manipulated, so the
  /// viewer itself cannot move under the finger.
  final bool interactionEnabled;

  const SmoothPdfViewer({
    super.key,
    required this.bytes,
    required this.name,
    required this.pageCount,
    this.initialPage = 0,
    this.colorMode = SmoothColorMode.light,
    this.onPageChanged,
    this.pageOverlayBuilder,
    this.interactionEnabled = true,
  });

  @override
  State<SmoothPdfViewer> createState() => SmoothPdfViewerState();
}

class SmoothPdfViewerState extends State<SmoothPdfViewer> {
  final PdfViewerController _controller = PdfViewerController();

  // Page badge updates through a notifier only: scrolling must never
  // setState the whole reader (that was a big source of jank).
  late final ValueNotifier<int> _badgePage =
      ValueNotifier<int>(widget.initialPage + 1);

  String? _filePath;
  Object? _error;
  // One finger = straight vertical scroll only. Horizontal pan is
  // unlocked only while two fingers are down (pinch / two-finger drag),
  // so the page never drifts left-right under a single scrolling finger.
  final Set<int> _pointers = {};
  bool _twoFinger = false;
  // FingerGuard: horizontal translation locked at the value it had
  // when the first finger went down; only a two-finger gesture may
  // change it. One finger therefore scrolls straight up/down.
  double? _lockedTx;
  Matrix4? _pendingMatrix; // restore after a structural reload

  Matrix4? captureMatrix() =>
      _controller.isReady ? _controller.value.clone() : null;

  void restoreMatrix(Matrix4? matrix) {
    if (matrix == null) return;
    if (_controller.isReady) {
      _controller.goTo(matrix, duration: Duration.zero);
    } else {
      _pendingMatrix = matrix;
    }
  }

  void _pointerChanged(PointerEvent e, bool down) {
    if (down) {
      if (_pointers.isEmpty && _controller.isReady) {
        _lockedTx = _controller.value.getTranslation().x;
      }
      _pointers.add(e.pointer);
    } else {
      _pointers.remove(e.pointer);
      if (_pointers.length == 1 && _controller.isReady) {
        // Two fingers -> one: lock horizontal where it is now.
        _lockedTx = _controller.value.getTranslation().x;
      }
      if (_pointers.isEmpty) _lockedTx = null;
    }
    final two = _pointers.length >= 2;
    if (two != _twoFinger && mounted) setState(() => _twoFinger = two);
  }
  int _pendingPage = -1; // go-to requested before the viewer was ready

  @override
  void initState() {
    super.initState();
    _prepareFile();
  }

  @override
  void didUpdateWidget(SmoothPdfViewer old) {
    super.didUpdateWidget(old);
    if (!identical(old.bytes, widget.bytes) ||
        old.bytes.length != widget.bytes.length) {
      _filePath = null;
      _error = null;
      _badgePage.value = widget.initialPage + 1;
      _prepareFile();
    }
  }

  @override
  void dispose() {
    _badgePage.dispose();
    super.dispose();
  }

  /// PdfViewer.file needs a real file; write the working bytes once to
  /// the temp dir (reused when name+size already match).
  Future<void> _prepareFile() async {
    try {
      final dir = await getTemporaryDirectory();
      final safe = widget.name.replaceAll(RegExp(r'[^\w\-]'), '_');
      final file = File(
          '${dir.path}/spdocs_smooth_${safe}_${widget.bytes.length}.pdf');
      if (!await file.exists() ||
          await file.length() != widget.bytes.length) {
        await file.writeAsBytes(widget.bytes, flush: true);
      }
      if (mounted) setState(() => _filePath = file.path);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Go to a 0-based page (used by prev/next, search, bookmarks, TOC).
  void goToPage(int page) {
    final target = page.clamp(0, widget.pageCount - 1);
    _badgePage.value = target + 1;
    if (_controller.isReady) {
      _controller.goToPage(pageNumber: target + 1);
    } else {
      _pendingPage = target;
    }
  }

  Future<void> _goToPageDialog() async {
    final ctrl = TextEditingController(text: '${_badgePage.value}');
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('Go to page'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'Page number (1 – ${widget.pageCount})',
            prefixIcon: const Icon(Icons.numbers),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
            onPressed: () => Navigator.pop(ctx, int.tryParse(ctrl.text)),
            child: const Text('Go'),
          ),
        ],
      ),
    );
    if (value != null) {
      goToPage(value - 1);
      widget.onPageChanged?.call(
          (value - 1).clamp(0, widget.pageCount - 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Could not open the smooth viewer.\n$_error',
              textAlign: TextAlign.center),
        ),
      );
    }
    final path = _filePath;
    if (path == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Stack(
      children: [
        Positioned.fill(
          // pdfrx 2.4.8 has no pageImageColorFilter; filter the surface.
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) => _pointerChanged(e, true),
            onPointerUp: (e) => _pointerChanged(e, false),
            onPointerCancel: (e) => _pointerChanged(e, false),
            child: ColorFiltered(
            colorFilter: smoothColorFilter(widget.colorMode),
            child: PdfViewer.file(
            path,
            controller: _controller,
            params: PdfViewerParams(
              margin: 8,
              // Vertical-only pan for one finger; free pan (left/right
              // too) only during a two-finger gesture.
              panAxis: _twoFinger ? PanAxis.free : PanAxis.vertical,
              panEnabled: widget.interactionEnabled,
              scaleEnabled: widget.interactionEnabled,
              // FingerGuard at matrix level (belt and braces with
              // panAxis): one finger cannot move the page sideways.
              normalizeMatrix: (matrix, viewSize, layout, controller) {
                var m = matrix;
                if (!_twoFinger && _lockedTx != null) {
                  m = m.clone()..setEntry(0, 3, _lockedTx!);
                } else if (_twoFinger) {
                  _lockedTx = m.getTranslation().x;
                }
                return controller?.makeMatrixInSafeRange(m) ?? m;
              },
              pageOverlaysBuilder: widget.pageOverlayBuilder == null
                  ? null
                  : (context, pageRect, page) => [
                        Positioned.fill(
                          child: widget.pageOverlayBuilder!(
                              page.pageNumber - 1, pageRect.size),
                        ),
                      ],
              backgroundColor: smoothBackground(widget.colorMode),
              // Cache caps: bounded memory on big PDFs (no OOM kill).
              maxImageBytesCachedOnMemory: 80 * 1024 * 1024, // 80 MB
              // Render scale cap: one-pass renders stay <= 2000 px,
              // deeper zoom renders in tiles instead of one huge bitmap.
              onePassRenderingSizeThreshold: 2000,
              limitRenderingCache: true,
              calculateInitialPageNumber: (document, controller) =>
                  widget.initialPage + 1,
              onViewerReady: (document, controller) {
                if (_pendingMatrix != null) {
                  final m = _pendingMatrix;
                  _pendingMatrix = null;
                  controller.goTo(m, duration: Duration.zero);
                } else if (_pendingPage >= 0) {
                  final p = _pendingPage;
                  _pendingPage = -1;
                  controller.goToPage(pageNumber: p + 1);
                }
              },
              onPageChanged: (pageNumber) {
                if (pageNumber == null) return;
                if (_badgePage.value != pageNumber) {
                  _badgePage.value = pageNumber;
                }
                widget.onPageChanged?.call(pageNumber - 1);
              },
            ),
            ),
            ),
          ),
        ),
        // Floating page badge; tap = go to page.
        Positioned(
          right: 14,
          bottom: 14,
          child: ValueListenableBuilder<int>(
            valueListenable: _badgePage,
            builder: (context, page, _) => GestureDetector(
              onTap: _goToPageDialog,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text('$page / ${widget.pageCount}',
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5)),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
