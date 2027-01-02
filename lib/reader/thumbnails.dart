// Fast page thumbnails for the reader drawer (Pages tab).
//
// Claude thumbnail guide, adapted to pdfrx 2.4.8:
//  - 180 px thumbnails rendered by PDFium directly to ui.Image
//    (old path: Printing.raster 48 DPI + PNG encode/decode, sharing
//    the main reader's 2-wide queue and 10-entry cache: blank cells,
//    late photos, stutter on a 108-page scan);
//  - 32 MB in-memory LRU cache + 100 MB on-disk PNG cache, so
//    reopening the drawer / the file shows thumbnails instantly;
//  - urgent queue (visible cells) + idle queue (neighbour prefetch),
//    both nearest-first around the page the grid is focused on;
//    pending work for cells flung past is cancelled before it starts;
//  - grid cacheExtent = 2 rows, per-tile rebuild only (each cell
//    updates itself, no parent setState), RepaintBoundary per tile;
//  - placeholder shows the page number; current page is highlighted
//    by the caller.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../large_file.dart';

class _ThumbJob {
  _ThumbJob(this.key, this.orig, this.cropL, this.cropT, this.cropR,
      this.cropB, this.idle);
  final String key;
  final int orig;
  final double cropL, cropT, cropR, cropB;
  bool idle; // false = urgent (visible), true = idle prefetch
  final Completer<ui.Image?> completer = Completer<ui.Image?>();
  int waiters = 1;
  bool started = false;
  bool cancelled = false;
}

/// Handle for one thumbnail request; [cancel] drops it if it has not
/// started rendering yet (cell scrolled off screen during a fling).
class ThumbRequest {
  ThumbRequest(this._service, this._job);
  final PdfThumbnailService _service;
  final _ThumbJob _job;
  Future<ui.Image?> get future => _job.completer.future;
  void cancel() => _service._cancel(_job);
}

class PdfThumbnailService {
  PdfThumbnailService(
    Uint8List bytes, {
    required this.sourceName,
    this.password,
    this.lowMemory = false,
  })  : _bytes = bytes,
        _filePath = null,
        _sharedDoc = null,
        _fileSize = bytes.length;

  /// Shares the reader's already-open document; never closes it.
  PdfThumbnailService.document(
    PdfDocument document, {
    required this.sourceName,
    required int fileSize,
    this.password,
    this.lowMemory = true,
  })  : _bytes = null,
        _filePath = null,
        _sharedDoc = document,
        _fileSize = fileSize;

  /// File-backed thumbnails for large PDFs. The document is opened
  /// lazily, only when the Pages drawer first requests a tile.
  PdfThumbnailService.file(
    String filePath, {
    required this.sourceName,
    required int fileSize,
    this.password,
    this.lowMemory = true,
  })  : _bytes = null,
        _filePath = filePath,
        _sharedDoc = null,
        _fileSize = fileSize;

  final Uint8List? _bytes;
  final String? _filePath;
  final PdfDocument? _sharedDoc;
  final int _fileSize;
  final String sourceName;
  final String? password;
  final bool lowMemory;

  static const int thumbWidth = 180; // px (Claude guide)
  int get _maxMemBytes =>
      lowMemory ? largePdfThumbnailCacheBytes : 32 * 1024 * 1024;
  int get _maxDiskBytes =>
      lowMemory ? largePdfThumbnailDiskCacheBytes : 100 * 1024 * 1024;
  int get _maxUrgentConcurrent => lowMemory ? 1 : 3;
  int get _thumbWidth => lowMemory ? 140 : thumbWidth;

  Future<PdfDocument?>? _docFuture;
  PdfDocument? _doc;
  bool _disposed = false;

  // Page the grid is looking at; queues run nearest-first from here.
  int _focusOrig = 0;

  // Insertion-ordered map = LRU (touch = remove + reinsert).
  final Map<String, ui.Image> _cache = {};
  int _cacheBytes = 0;
  final Map<String, _ThumbJob> _inflight = {};
  final List<_ThumbJob> _queue = [];
  int _running = 0;
  int? _pageCount;
  Timer? _idleTimer;
  int _diskWrites = 0;

  String _key(int orig, double l, double t, double r, double b) =>
      '$orig|${l.toStringAsFixed(3)},${t.toStringAsFixed(3)},'
      '${r.toStringAsFixed(3)},${b.toStringAsFixed(3)}';

  /// Stable per-document disk folder: name + size + sampled hash, so
  /// the disk cache survives app restarts for the same file.
  late final String _docKey = _computeDocKey();

  String _computeDocKey() {
    var hash = 0x811c9dc5;
    final bytes = _bytes;
    if (bytes != null) {
      void mix(int start, int len) {
        final end = (start + len).clamp(0, bytes.length);
        for (var i = start; i < end; i += 97) {
          hash = ((hash ^ bytes[i]) * 0x01000193) & 0xffffffff;
        }
      }

      mix(0, 65536);
      mix(bytes.length ~/ 2, 65536);
      if (bytes.length > 65536) mix(bytes.length - 65536, 65536);
    } else {
      // Never read a large file just to name its thumbnail cache.
      final identity = '$_filePath|$_fileSize|$sourceName';
      for (final unit in identity.codeUnits) {
        hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
      }
    }
    final safe = sourceName.replaceAll(RegExp(r'[^\w\-]'), '_');
    return '${safe}_${_fileSize}_${hash.toRadixString(16)}';
  }

  Future<Directory?> _diskDir() async {
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/spdocs_thumbs/$_docKey');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    } catch (_) {
      return null;
    }
  }

  File _diskFile(Directory dir, String key) =>
      File('${dir.path}/${key.replaceAll(RegExp(r'[^\w\-]'), '_')}.png');

  Future<PdfDocument?> _open() {
    return _docFuture ??= () async {
      try {
        if (_sharedDoc != null) {
          _pageCount = _sharedDoc.pages.length;
          return _doc = _sharedDoc;
        }
        await pdfrxFlutterInitialize();
        final pw = password;
        Future<String?> passwordProvider() async => pw;
        final doc = _filePath != null
            ? await PdfDocument.openFile(
                _filePath!,
                passwordProvider: pw == null ? null : passwordProvider,
                useProgressiveLoading: true,
              )
            : await PdfDocument.openData(
                _bytes!,
                sourceName: '$sourceName-$_docKey',
                passwordProvider: pw == null ? null : passwordProvider,
                useProgressiveLoading: true,
              );
        if (_disposed) {
          await doc.dispose();
          return null;
        }
        _pageCount = doc.pages.length;
        return _doc = doc;
      } catch (_) {
        return null; // caller falls back to the old raster path
      }
    }();
  }

  /// Grid moved: re-order pending work nearest-first from [orig] and
  /// (re)arm idle prefetch around it.
  void setFocus(int orig) {
    if (_disposed) return;
    _focusOrig = orig;
    _sortQueue();
    _armIdle();
  }

  /// Drawer closed: drop speculative work, keep caches.
  void clearIdle() {
    _idleTimer?.cancel();
    for (final job in _queue.where((j) => j.idle).toList()) {
      _queue.remove(job);
      job.cancelled = true;
      _inflight.remove(job.key);
      if (!job.completer.isCompleted) job.completer.complete(null);
    }
  }

  void _sortQueue() {
    _queue.sort((a, b) {
      if (a.idle != b.idle) return a.idle ? 1 : -1; // urgent first
      return (a.orig - _focusOrig)
          .abs()
          .compareTo((b.orig - _focusOrig).abs()); // nearest first
    });
  }

  void _armIdle() {
    if (lowMemory) return; // no speculative renders in large mode
    _idleTimer?.cancel();
    _idleTimer = Timer(const Duration(milliseconds: 450), () {
      if (_disposed) return;
      // Idle queue: warm pages around the focus, nearest first.
      for (var d = 1; d <= 15; d++) {
        for (final orig in [_focusOrig + d, _focusOrig - d]) {
          if (orig >= 0) request(orig: orig, idle: true);
        }
      }
    });
  }

  /// Request a thumbnail for original page [orig]. Visible cells are
  /// urgent; neighbour warming passes [idle] true.
  ThumbRequest request({
    required int orig,
    double cropL = 0,
    double cropT = 0,
    double cropR = 0,
    double cropB = 0,
    bool idle = false,
  }) {
    final key = _key(orig, cropL, cropT, cropR, cropB);
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // LRU touch
      final job = _ThumbJob(key, orig, cropL, cropT, cropR, cropB, idle)
        ..started = true;
      job.completer.complete(hit.clone());
      return ThumbRequest(this, job);
    }
    final existing = _inflight[key];
    if (existing != null && !existing.cancelled) {
      existing.waiters++;
      if (existing.idle && !idle) {
        existing.idle = false; // promoted: a visible cell wants it
        _sortQueue();
        _pump();
      }
      return ThumbRequest(this, existing);
    }
    if (idle &&
        ((_pageCount != null && orig >= _pageCount!) ||
            _queue.where((j) => j.idle).length >= 30)) {
      final job = _ThumbJob(key, orig, cropL, cropT, cropR, cropB, idle);
      job.completer.complete(null);
      return ThumbRequest(this, job);
    }
    final job = _ThumbJob(key, orig, cropL, cropT, cropR, cropB, idle);
    _inflight[key] = job;
    _queue.add(job);
    _sortQueue();
    _pump();
    return ThumbRequest(this, job);
  }

  void _cancel(_ThumbJob job) {
    if (job.started || job.completer.isCompleted) return;
    if (--job.waiters > 0) return; // another cell still wants it
    job.cancelled = true;
    _queue.remove(job);
    _inflight.remove(job.key);
    job.completer.complete(null);
  }

  void _pump() {
    while (!_disposed && _running < _maxUrgentConcurrent) {
      // Urgent first (nearest); idle only when nothing urgent is
      // running, one at a time, so prefetch never steals the scroll.
      var at = _queue.indexWhere((j) => !j.idle && !j.cancelled);
      if (at < 0) {
        if (_running > 0) return;
        at = _queue.indexWhere((j) => !j.cancelled);
        if (at < 0) return;
      }
      final job = _queue.removeAt(at);
      job.started = true;
      _running++;
      _run(job).whenComplete(() {
        _running--;
        _inflight.remove(job.key);
        _pump();
      });
    }
  }

  void _cachePut(String key, ui.Image image) {
    final old = _cache.remove(key);
    if (old != null) {
      _cacheBytes -= old.width * old.height * 4;
      old.dispose();
    }
    _cache[key] = image;
    _cacheBytes += image.width * image.height * 4;
    while (_cacheBytes > _maxMemBytes && _cache.length > 1) {
      final evicted = _cache.remove(_cache.keys.first)!;
      _cacheBytes -= evicted.width * evicted.height * 4;
      evicted.dispose();
    }
  }

  Future<ui.Image?> _fromDisk(String key) async {
    try {
      final dir = await _diskDir();
      if (dir == null) return null;
      final file = _diskFile(dir, key);
      if (!await file.exists()) return null;
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      codec.dispose();
      return frame.image;
    } catch (_) {
      return null;
    }
  }

  Future<void> _toDisk(String key, ui.Image image) async {
    try {
      final dir = await _diskDir();
      if (dir == null) return;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      await _diskFile(dir, key)
          .writeAsBytes(data.buffer.asUint8List(), flush: false);
      if (++_diskWrites % 20 == 0) await _trimDisk(dir.parent);
    } catch (_) {}
  }

  /// Keep the whole thumbnail disk cache under 100 MB, oldest first.
  Future<void> _trimDisk(Directory root) async {
    try {
      final files = <File>[];
      var total = 0;
      await for (final e in root.list(recursive: true)) {
        if (e is File) {
          files.add(e);
          total += await e.length();
        }
      }
      if (total <= _maxDiskBytes) return;
      final stats = <File, DateTime>{};
      for (final f in files) {
        stats[f] = (await f.stat()).modified;
      }
      files.sort((a, b) => stats[a]!.compareTo(stats[b]!));
      for (final f in files) {
        if (total <= _maxDiskBytes) break;
        total -= await f.length();
        await f.delete();
      }
    } catch (_) {}
  }

  Future<void> _run(_ThumbJob job) async {
    ui.Image? result;
    var fromDisk = false;
    try {
      result = await _fromDisk(job.key);
      fromDisk = result != null;
      if (result == null && !_disposed) {
        final doc = await _open();
        if (doc != null &&
            !_disposed &&
            job.orig >= 0 &&
            job.orig < doc.pages.length) {
          final page = doc.pages[job.orig];
          // 180 px wide, long side capped so tall scans stay small.
          var fullW = _thumbWidth.toDouble();
          var fullH = fullW * page.height / page.width;
          if (fullH > 260) {
            fullH = 260;
            fullW = fullH * page.width / page.height;
          }
          final x = (fullW * job.cropL).round();
          final y = (fullH * job.cropT).round();
          final w = (fullW * (1 - job.cropL - job.cropR)).round();
          final h = (fullH * (1 - job.cropT - job.cropB)).round();
          final rendered = await page
              .render(
                x: x,
                y: y,
                width: w < 1 ? 1 : w,
                height: h < 1 ? 1 : h,
                fullWidth: fullW,
                fullHeight: fullH,
                cancellationToken: page.createCancellationToken(),
              )
              .timeout(const Duration(seconds: 20));
          if (rendered != null) {
            try {
              result = await rendered.createImage();
            } finally {
              rendered.dispose();
            }
          }
        }
      }
    } catch (_) {
      result = null;
    }
    if (result != null && !_disposed) {
      _cachePut(job.key, result);
      if (!fromDisk) {
        final clone = result.clone();
        unawaited(_toDisk(job.key, clone).whenComplete(clone.dispose));
      }
      if (!job.completer.isCompleted) {
        job.completer.complete(result.clone());
      }
    } else {
      result?.dispose();
      if (!job.completer.isCompleted) job.completer.complete(null);
    }
  }

  void dispose() {
    _disposed = true;
    _idleTimer?.cancel();
    for (final job in _queue) {
      if (!job.completer.isCompleted) job.completer.complete(null);
    }
    _queue.clear();
    _inflight.clear();
    for (final image in _cache.values) {
      image.dispose();
    }
    _cache.clear();
    _cacheBytes = 0;
    if (_sharedDoc == null) _doc?.dispose();
    _doc = null;
  }
}

/// One thumbnail tile. Rebuilds only itself when its image lands;
/// placeholder shows the page number (no spinner: dozens of spinning
/// indicators are their own jank).
class PdfThumbnail extends StatefulWidget {
  const PdfThumbnail({
    super.key,
    required this.service,
    required this.orig,
    required this.pageNumber,
    this.cropL = 0,
    this.cropT = 0,
    this.cropR = 0,
    this.cropB = 0,
    this.fallback,
  });

  final PdfThumbnailService service;
  final int orig;
  final int pageNumber; // 1-based, for the placeholder
  final double cropL, cropT, cropR, cropB;

  /// Old Printing-raster path, used only if pdfrx cannot render.
  final Future<Uint8List?> Function(int orig)? fallback;

  @override
  State<PdfThumbnail> createState() => _PdfThumbnailState();
}

class _PdfThumbnailState extends State<PdfThumbnail> {
  ui.Image? _image;
  Uint8List? _fallbackBytes;
  ThumbRequest? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PdfThumbnail old) {
    super.didUpdateWidget(old);
    if (old.orig != widget.orig ||
        !identical(old.service, widget.service) ||
        old.cropL != widget.cropL ||
        old.cropT != widget.cropT ||
        old.cropR != widget.cropR ||
        old.cropB != widget.cropB) {
      _request?.cancel();
      _image?.dispose();
      _image = null;
      _fallbackBytes = null;
      _load();
    }
  }

  Future<void> _load() async {
    final req = widget.service.request(
      orig: widget.orig,
      cropL: widget.cropL,
      cropT: widget.cropT,
      cropR: widget.cropR,
      cropB: widget.cropB,
    );
    _request = req;
    final image = await req.future;
    if (!mounted) {
      image?.dispose();
      return;
    }
    if (image != null) {
      setState(() => _image = image);
      return;
    }
    final fallback = widget.fallback;
    if (fallback != null) {
      final bytes = await fallback(widget.orig);
      if (mounted && bytes != null) {
        setState(() => _fallbackBytes = bytes);
      }
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: ColoredBox(
          color: Colors.white,
          child: image != null
              ? RawImage(image: image, fit: BoxFit.contain)
              : _fallbackBytes != null
                  ? Image.memory(_fallbackBytes!,
                      fit: BoxFit.contain, cacheWidth: 180)
                  : ColoredBox(
                      color: const Color(0xFFF1EBFA),
                      child: Center(
                        child: Text('${widget.pageNumber}',
                            style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFC9BCE8))),
                      ),
                    ),
        ),
      ),
    );
  }
}

/// Pages grid: opens scrolled to the current page (thumbnails render
/// around where the user is reading, not from page 1), cacheExtent =
/// 2 rows, and reports the first visible index so the service queue
/// stays nearest-first.
class ThumbGrid extends StatefulWidget {
  const ThumbGrid({
    super.key,
    required this.itemCount,
    required this.current,
    required this.itemBuilder,
    this.onFocusChanged,
    this.onClose,
  });

  final int itemCount;
  final int current;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int>? onFocusChanged;
  final VoidCallback? onClose;

  @override
  State<ThumbGrid> createState() => _ThumbGridState();
}

class _ThumbGridState extends State<ThumbGrid> {
  // Drawer ~304 dp, 3 columns, 12 padding, 10 spacing, ratio 0.68.
  static const double _rowH = (304 - 24 - 20) / 3 / 0.68 + 10;
  ScrollController? _ctrl;
  int _lastFocus = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ctrl != null) return;
    final row = widget.current ~/ 3;
    final offset = row <= 0 ? 0.0 : (row - 1) * _rowH;
    _ctrl = ScrollController(initialScrollOffset: offset)
      ..addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reportFocus(widget.current);
    });
  }

  void _reportFocus(int index) {
    if (index == _lastFocus) return;
    _lastFocus = index;
    widget.onFocusChanged?.call(index);
  }

  void _onScroll() {
    final ctrl = _ctrl;
    if (ctrl == null || !ctrl.hasClients) return;
    final firstRow = (ctrl.offset / _rowH).floor().clamp(0, 1 << 30);
    _reportFocus(firstRow * 3 + 3); // centre of the visible rows
  }

  @override
  void dispose() {
    widget.onClose?.call();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      controller: _ctrl,
      cacheExtent: _rowH * 2, // 2 rows of look-ahead (Claude guide)
      addAutomaticKeepAlives: false,
      addRepaintBoundaries: true,
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 0.68,
      ),
      itemCount: widget.itemCount,
      itemBuilder: widget.itemBuilder,
    );
  }
}
