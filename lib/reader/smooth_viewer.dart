// Claude Part 1: smooth PDF viewer for SP Docs Pro.
//
// Why pdfrx/PDFium instead of the old printing-raster ListView:
// PDFium renders pages natively (tiled, cached, cancellable), so
// scrolling stays smooth and memory stays bounded even on 90-1000
// page PDFs. The old reader (pen, add page, rotate, crop, search...)
// is still one tap away in reader.dart; this widget is only the
// default *reading* surface.
import 'dart:io';
import 'dart:math' as math;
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

  /// Extra quarter-turns per page (0-3), on top of each page's own
  /// rotation. Applied inside the open document via the pages setter
  /// + rotatedCW90: instant, no reload, no document rebuild.
  final List<int> pageTurns;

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
    this.pageTurns = const [],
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
  int _prepareGen = 0; // stale async prepares must not win
  final Map<int, int> _appliedTurns = {}; // page -> extra turns in doc

  /// Apply widget.pageTurns to the open document. Only pages whose
  /// desired turns changed are replaced (rotatedBy delta), then the
  /// pages setter notifies the viewer, which relayouts the column
  /// with the swapped width/height. No reload, no re-render of the
  /// whole document: this is what makes Rotate feel instant.
  void _applyTurns() {
    if (!_controller.isReady) return;
    var changed = false;
    _controller.useDocument((doc) {
      final pages = List<PdfPage>.of(doc.pages);
      for (var i = 0; i < widget.pageTurns.length && i < pages.length; i++) {
        final want = widget.pageTurns[i] % 4;
        final have = _appliedTurns[i] ?? 0;
        final delta = (want - have) % 4;
        if (delta != 0) {
          pages[i] = pages[i].rotatedBy(PdfPageRotation.values[delta]);
          _appliedTurns[i] = want;
          changed = true;
        }
      }
      if (changed) {
        doc.pages = pages;
        // Keep the rotated page in view after the column relayouts.
        final page = _badgePage.value;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controller.isReady) {
            _controller.goToPage(
                pageNumber: page, duration: Duration.zero);
          }
        });
      }
    });
  }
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
      _appliedTurns.clear();
      _filePath = null;
      _error = null;
      _badgePage.value = widget.initialPage + 1;
      _prepareFile();
    } else if (old.pageTurns.toString() != widget.pageTurns.toString()) {
      _applyTurns();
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
    final gen = ++_prepareGen;
    final bytes = widget.bytes;
    try {
      final dir = await getTemporaryDirectory();
      final safe = widget.name.replaceAll(RegExp(r'[^\w\-]'), '_');
      // Sampled checksum: name+length alone could reuse a stale file
      // after a structural edit with the same byte length.
      var hash = bytes.length;
      for (var i = 0; i < bytes.length; i += 4096) {
        hash = (hash * 31 + bytes[i]) & 0x7fffffff;
      }
      final file = File(
          '${dir.path}/spdocs_smooth_${safe}_${bytes.length}_$hash.pdf');
      if (!await file.exists() || await file.length() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
      }
      if (mounted && gen == _prepareGen) {
        setState(() => _filePath = file.path);
      }
    } catch (e) {
      if (mounted && gen == _prepareGen) setState(() => _error = e);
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
          child: ColorFiltered(
            colorFilter: smoothColorFilter(widget.colorMode),
            child: PdfViewer.file(
            path,
            key: ValueKey(path),
            controller: _controller,
            params: PdfViewerParams(
              margin: 8,
              panAxis: PanAxis.free,
              panEnabled: widget.interactionEnabled,
              // Zoom is pinch-only (two fingers); one finger pans/scrolls.
              scaleEnabled: widget.interactionEnabled,
              // Strict X clamp (video bug: one-finger scroll shifted
              // the page sideways beyond the page area):
              //  - at/near fit-width, X is LOCKED to the document
              //    centre: diagonal scroll cannot drift sideways;
              //  - zoomed in, X may pan only within the edges of the
              //    page(s) currently on screen, never past them, so
              //    no gap opens beside the page. (Clamping to the
              //    whole document width was not enough: a page
              //    narrower than the widest page could still shift.)
              normalizeMatrix: (matrix, viewSize, layout, controller) {
                if (controller == null || !controller.isReady) {
                  return matrix;
                }
                final zoom = matrix.zoom
                    .clamp(controller.minScale, controller.maxScale);
                final pos = matrix.calcPosition(viewSize);
                final hw = viewSize.width / 2 / zoom;
                final hh = viewSize.height / 2 / zoom;
                final docW = layout.documentSize.width;
                final docH = layout.documentSize.height;
                final fitZoom = viewSize.width / docW;
                double x;
                if (zoom <= fitZoom * 1.05) {
                  x = docW / 2; // fit width: X locked centre
                } else {
                  // Edges of the page(s) intersecting the viewport.
                  final layouts = layout.pageLayouts;
                  var lo = 0, hi = layouts.length - 1, first = hi;
                  while (lo <= hi) {
                    final mid = (lo + hi) ~/ 2;
                    if (layouts[mid].bottom > pos.dy - hh) {
                      first = mid;
                      hi = mid - 1;
                    } else {
                      lo = mid + 1;
                    }
                  }
                  var left = docW, right = 0.0;
                  for (var i = first;
                      i < layouts.length && layouts[i].top < pos.dy + hh;
                      i++) {
                    left = math.min(left, layouts[i].left);
                    right = math.max(right, layouts[i].right);
                  }
                  if (right <= left) {
                    left = 0;
                    right = docW;
                  }
                  x = right - left <= hw * 2
                      ? (left + right) / 2
                      : pos.dx.clamp(left + hw, right - hw);
                }
                final y = docH <= hh * 2
                    ? docH / 2
                    : pos.dy.clamp(hh, docH - hh);
                return Matrix4.identity()
                  ..storage[0] = zoom
                  ..storage[5] = zoom
                  ..storage[10] = zoom
                  ..storage[12] = -x * zoom + viewSize.width / 2
                  ..storage[13] = -y * zoom + viewSize.height / 2;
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
              // Explicit column layout: pages stacked vertically,
              // centred; a rotated page's swapped width/height is
              // picked up here on relayout after the pages setter.
              layoutPages: (pages, params) {
                final width =
                    pages.fold(0.0, (w, p) => math.max(w, p.width)) +
                        params.margin * 2;
                final layouts = <Rect>[];
                var y = params.margin;
                for (final page in pages) {
                  layouts.add(Rect.fromLTWH(
                      (width - page.width) / 2, y, page.width, page.height));
                  y += page.height + params.margin;
                }
                return PdfPageLayout(
                    pageLayouts: layouts, documentSize: Size(width, y));
              },
              onViewerReady: (document, controller) {
                _applyTurns();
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
