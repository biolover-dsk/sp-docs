import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'fast_jobs.dart';
import 'phone_save.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart' show addWatermark, safeName, watermarkText;

/// Light animation + sound for an action. Big celebration for success,
/// a soft tap sound only for small interactions.
void _celebrateSmart(BuildContext context, FeedbackKind kind,
    {String? message, bool big = true}) {
  if (!context.mounted) return;
  showActionFeedback(context, kind, message: message, big: big);
}

String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(2)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// Rough output-size estimate for [strength] 10..90 (percent).
/// 10-30 keeps the PDF vector (lossless stream recompression only);
/// above 30 pages are re-rendered as JPEGs, so text stops being selectable.
int estimateCompressedSize(int originalBytes, double strength) {
  final s = strength.clamp(10.0, 90.0);
  double factor;
  if (s <= 30) {
    factor = 1.0 - 0.04 - s * 0.004; // ~0.92 .. 0.84
  } else {
    final dpi = _compressDpi(s);
    final quality = _compressQuality(s);
    factor = math.pow(dpi / 220, 2).toDouble() * (quality / 92) * 1.15;
    factor = factor.clamp(0.04, 0.85);
  }
  return math.max(1024, (originalBytes * factor).round());
}

double _compressDpi(double s) => 220 - (s - 30) * (150 / 60); // 220..70
int _compressQuality(double s) => (92 - (s - 30) * 0.95).round(); // 92..35

enum SmartPageSize { auto, a4, letter, legal }

Size? _targetSize(SmartPageSize p) => switch (p) {
      SmartPageSize.auto => null,
      SmartPageSize.a4 => PdfPageSize.a4,
      SmartPageSize.letter => PdfPageSize.letter,
      SmartPageSize.legal => PdfPageSize.legal,
    };

/// Builds final PDF bytes applying page-size, watermark, password and
/// compression choices. Pages are processed one at a time when rasterising.
Future<Uint8List> buildSmartPdfBytes(
  Uint8List pdfBytes, {
  SmartPageSize pageSize = SmartPageSize.auto,
  bool watermark = false,
  String? password,
  double? compressStrength, // null = no compression, else 10..90
  void Function(double? progress, String status)? onProgress,
  bool Function()? isCancelled,
}) async {
  if (pdfBytes.isEmpty) throw 'Nothing to save (0 bytes)';
  // No change maanga: original bytes hi do. Locked/encrypted PDF par
  // PdfDocument kholne se "Something went wrong" aata tha.
  if (pageSize == SmartPageSize.auto &&
      !watermark &&
      (password == null || password.isEmpty) &&
      compressStrength == null) {
    return pdfBytes;
  }
  final target = _targetSize(pageSize);
  final rasterise = compressStrength != null && compressStrength > 30;
  if (!rasterise) {
    // Page resize / watermark / password / light compression in a
    // background isolate with progress — UI never freezes.
    onProgress?.call(null, 'Working in background…');
    if (isCancelled?.call() == true) throw 'Cancelled';
    final out = await smartTransformFast(
      pdfBytes,
      target: target,
      watermark: watermark,
      password: password,
      bestCompression: compressStrength != null,
    );
    onProgress?.call(1, 'Done');
    return out;
  }
  final out = await _rasterRebuild(
    pdfBytes,
    dpi: _compressDpi(compressStrength),
    quality: _compressQuality(compressStrength),
    target: target,
    onProgress: onProgress,
    isCancelled: isCancelled,
  );
  try {
    if (watermark) await addWatermark(out);
    if (password != null && password.isNotEmpty) {
      out.security.userPassword = password;
      out.security.ownerPassword = password;
      out.security.algorithm = PdfEncryptionAlgorithm.aesx256Bit;
    }
    return Uint8List.fromList(await out.save());
  } finally {
    out.dispose();
  }
}

/// Compress-only helper, reused by the Pro Compress editor.
Future<Uint8List> compressPdfBytes(
  Uint8List pdfBytes,
  double strength, {
  bool watermark = false,
  void Function(double? progress, String status)? onProgress,
  bool Function()? isCancelled,
}) =>
    buildSmartPdfBytes(pdfBytes,
        watermark: watermark,
        compressStrength: strength,
        onProgress: onProgress,
        isCancelled: isCancelled);

(Uint8List, int, int)? _pngToJpgJob((Uint8List, int) args) {
  final decoded = img.decodePng(args.$1);
  if (decoded == null) return null;
  return (
    Uint8List.fromList(img.encodeJpg(decoded, quality: args.$2)),
    decoded.width,
    decoded.height
  );
}

(int, double, double) _probePdfJob(Uint8List bytes) {
  try {
    final doc = PdfDocument(inputBytes: bytes);
    final pages = doc.pages.count;
    final size = pages > 0 ? doc.pages[0].size : Size.zero;
    doc.dispose();
    return (pages, size.width, size.height);
  } catch (_) {
    return (0, 0, 0);
  }
}

(int, double, double) _probePdfPathJob(String path) {
  try {
    final bytes = File(path).readAsBytesSync();
    return _probePdfJob(bytes);
  } catch (_) {
    return (0, 0, 0);
  }
}

Uint8List _longImageJob((List<Uint8List>, int, int) args) {
  final canvas = img.Image(width: args.$2, height: args.$3);
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
  var y = 0;
  for (final jpg in args.$1) {
    final page = img.decodeJpg(jpg);
    if (page == null) continue;
    img.compositeImage(canvas, page,
        dstX: (args.$2 - page.width) ~/ 2, dstY: y);
    y += page.height;
  }
  return Uint8List.fromList(img.encodeJpg(canvas, quality: 100));
}

Future<PdfDocument> _rasterRebuild(
  Uint8List pdfBytes, {
  required double dpi,
  required int quality,
  Size? target,
  void Function(double? progress, String status)? onProgress,
  bool Function()? isCancelled,
}) async {
  final probe = PdfDocument(inputBytes: pdfBytes);
  final sizes = [for (var i = 0; i < probe.pages.count; i++) probe.pages[i].size];
  probe.dispose();
  if (sizes.isEmpty) throw 'This PDF has no pages.';
  final out = PdfDocument();
  var i = 0;
  await for (final raster in Printing.raster(pdfBytes, dpi: dpi)) {
    if (isCancelled?.call() == true) {
      out.dispose();
      throw 'Cancelled';
    }
    final png = await raster.toPng();
    final encoded = await compute(_pngToJpgJob, (png, quality));
    if (encoded != null) {
      final jpg = encoded.$1;
      final decoded = (width: encoded.$2, height: encoded.$3);
      final pageSize = target ?? sizes[math.min(i, sizes.length - 1)];
      final section = out.sections!.add();
      section.pageSettings.size = pageSize;
      section.pageSettings.margins.all = 0;
      final page = section.pages.add();
      // Fit inside the page keeping aspect ratio (exact fill when the
      // page size is unchanged, centred letterbox when resized).
      final scale = math.min(
          pageSize.width / decoded.width, pageSize.height / decoded.height);
      final w = decoded.width * scale;
      final h = decoded.height * scale;
      page.graphics.drawImage(PdfBitmap(jpg),
          Rect.fromLTWH((pageSize.width - w) / 2, (pageSize.height - h) / 2, w, h));
    }
    i++;
    onProgress?.call(i / sizes.length, 'Compressing page $i of ${sizes.length}');
  }
  if (out.pages.count == 0) {
    out.dispose();
    throw 'Could not render this PDF.';
  }
  return out;
}

/// Universal save sheet used by every tool.
///
/// Returns true when the file was saved/shared somewhere, false when the
/// sheet was dismissed. [initialWatermark] is the starting position of the
/// watermark switch (also gated by the global watermark setting); pass
/// false when the document already carries a watermark.
/// [originalPath] enables the "Original file / Copy" choice.
Future<bool> showSmartSaveSheet(
  BuildContext context, {
  Uint8List? pdfBytes,
  Future<Uint8List> Function()? prepareBytes,
  String? sourcePath,
  int? knownPages,
  Size? knownFirstPageSize,
  int? sourceSize,
  String? unavailableMessage,
  void Function()? onOriginalSaved,
  required String defaultName,
  String? originalPath,
  bool initialWatermark = true,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _SmartSaveSheet(
      pdfBytes: pdfBytes,
      prepareBytes: prepareBytes,
      sourcePath: sourcePath,
      knownPages: knownPages,
      knownFirstPageSize: knownFirstPageSize,
      sourceSize: sourceSize,
      unavailableMessage: unavailableMessage,
      onOriginalSaved: onOriginalSaved,
      defaultName: defaultName,
      originalPath: originalPath,
      initialWatermark: initialWatermark,
    ),
  );
  return result ?? false;
}

enum _Format { pdf, image }

enum _SaveAction { whatsapp, telegram, phone, gallery, privateFolder, share, app }

const _galleryChannel = MethodChannel('pdf_tools_shubh/gallery');
const _shareChannel = MethodChannel('pdftools/share');

class _SmartSaveSheet extends StatefulWidget {
  final Uint8List? pdfBytes;
  final Future<Uint8List> Function()? prepareBytes;
  final String? sourcePath;
  final int? knownPages;
  final Size? knownFirstPageSize;
  final int? sourceSize;
  final String? unavailableMessage;
  final void Function()? onOriginalSaved;
  final String defaultName;
  final String? originalPath;
  final bool initialWatermark;
  const _SmartSaveSheet({
    required this.pdfBytes,
    required this.prepareBytes,
    required this.sourcePath,
    required this.knownPages,
    required this.knownFirstPageSize,
    required this.sourceSize,
    required this.unavailableMessage,
    required this.onOriginalSaved,
    required this.defaultName,
    required this.originalPath,
    required this.initialWatermark,
  });
  @override
  State<_SmartSaveSheet> createState() => _SmartSaveSheetState();
}

class _SmartSaveSheetState extends State<_SmartSaveSheet> {
  late final TextEditingController _name;
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  _Format _format = _Format.pdf;
  bool _passwordOn = false;
  bool _showPassword = false;
  bool _compressOn = false;
  double _strength = 50;
  late bool _watermark;
  SmartPageSize _pageSize = SmartPageSize.auto;
  bool _longImage = false;
  bool _saveOriginal = false;
  bool _busy = false;
  bool _cancelled = false;
  double? _progress;
  String _status = '';
  int _pages = 0;
  Size? _firstPageSize;
  Future<Uint8List?>? _prepareFuture;
  Uint8List? _preparedBytes;
  Object? _prepareError;
  bool _preparing = false;
  int? _actualSize;
  final Set<String> _touched = {};
  final Map<String, Future<List<File>>> _materializeCache = {};

  String get _baseName {
    var n = _name.text.trim();
    n = n.replaceAll(RegExp(r'\.(pdf|jpg|jpeg|png)$', caseSensitive: false), '');
    return safeName(n);
  }

  String get _originalBase => widget.originalPath == null
      ? ''
      : safeName(widget.originalPath!
          .split('/')
          .last
          .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''));

  /// File base actually written: "Copy" avoids clobbering the original name.
  String get _effectiveBase {
    if (widget.originalPath != null &&
        !_saveOriginal &&
        _baseName.toLowerCase() == _originalBase.toLowerCase()) {
      return '$_baseName copy';
    }
    return _baseName;
  }

  double get _imageDpi =>
      _compressOn ? _compressDpi(_strength.clamp(31, 90)).clamp(90, 200) : 200;

  int get _knownSize =>
      _preparedBytes?.length ??
      widget.pdfBytes?.length ??
      widget.sourceSize ??
      _actualSize ??
      0;

  int get _estimatedBytes {
    if (_format == _Format.image) {
      final size = _targetSize(_pageSize) ?? _firstPageSize ?? PdfPageSize.a4;
      final px = (size.width / 72 * _imageDpi) * (size.height / 72 * _imageDpi);
      // JPEG at 100% quality on a document page: roughly 0.22 bytes/pixel.
      return (px * 0.22 * math.max(1, _pages)).round();
    }
    if (_compressOn) {
      return estimateCompressedSize(_knownSize, _strength);
    }
    return _knownSize;
  }

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
        text: widget.defaultName
            .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''));
    _watermark = widget.initialWatermark && AppSettings.watermarkOn.value;
    _pages = widget.knownPages ?? 0;
    _firstPageSize = widget.knownFirstPageSize;
    _preparedBytes = widget.pdfBytes;
    // First frame first: prefs, metadata probe and edited-PDF
    // preparation all start after the sheet is visible.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadPrefs();
      _loadMetadata();
      if (widget.prepareBytes != null) {
        _ensurePrepared().ignore();
      }
    });
  }

  Future<Uint8List?> _ensurePrepared() {
    final existing = _prepareFuture;
    if (existing != null) return existing;
    final future = () async {
      if (_preparedBytes != null) return _preparedBytes;
      if (widget.prepareBytes == null) return null;
      if (mounted) {
        setState(() {
          _preparing = true;
          _status = 'Preparing PDF…';
        });
      }
      try {
        final bytes = await widget.prepareBytes!();
        _preparedBytes = bytes;
        _prepareError = null;
        if (mounted) {
          setState(() {
            _preparing = false;
            _actualSize = bytes.length;
            _status = '';
          });
          _loadMetadata();
        }
        return bytes;
      } catch (e) {
        _prepareError = e;
        if (mounted) {
          setState(() {
            _preparing = false;
            _status = '';
          });
        }
        rethrow;
      }
    }();
    _prepareFuture = future;
    return future;
  }

  Future<Uint8List> _sourceBytes() async {
    final prepared = await _ensurePrepared();
    if (prepared != null) return prepared;
    final path = widget.sourcePath;
    if (path == null) throw 'Nothing to save (0 bytes)';
    final file = File(path);
    final size = await file.length();
    if (size <= 0) throw 'Nothing to save (0 bytes)';
    if (size >= 64 * 1024 * 1024) {
      throw 'This large PDF can be saved directly, but this option needs extra processing that is paused to prevent the app from closing. Turn off compress, watermark, password, page-size and image options, then save again.';
    }
    final bytes = await file.readAsBytes();
    _preparedBytes = bytes;
    if (mounted) setState(() => _actualSize = bytes.length);
    return bytes;
  }

  Future<void> _loadMetadata() async {
    try {
      if (widget.sourcePath != null && _actualSize == null) {
        final size = await File(widget.sourcePath!).length();
        if (mounted) setState(() => _actualSize = size);
      }
      if (_pages > 0 && _firstPageSize != null) return;
      (int, double, double)? probe;
      final bytes = _preparedBytes ?? widget.pdfBytes;
      if (bytes != null && bytes.isNotEmpty) {
        probe = await compute(_probePdfJob, bytes);
      } else if (widget.sourcePath != null &&
          (_actualSize ?? widget.sourceSize ?? 0) < 64 * 1024 * 1024) {
        probe = await compute(_probePdfPathJob, widget.sourcePath!);
      }
      if (!mounted || probe == null) return;
      setState(() {
        if (probe!.$1 > 0) _pages = probe.$1;
        if (probe.$2 > 0 && probe.$3 > 0) {
          _firstPageSize = Size(probe.$2, probe.$3);
        }
      });
    } catch (_) {}
  }

  Future<void> _loadPrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        if (!_touched.contains('format')) {
          _format = p.getString('smartSave.format') == 'image'
              ? _Format.image
              : _Format.pdf;
        }
        if (!_touched.contains('compress')) {
          _compressOn = p.getBool('smartSave.compressOn') ?? false;
          _strength = (p.getDouble('smartSave.strength') ?? 50).clamp(10, 90);
        }
        if (!_touched.contains('longImage')) {
          _longImage = p.getBool('smartSave.longImage') ?? false;
        }
        if (!_touched.contains('pageSize')) {
          final ps = p.getString('smartSave.pageSize');
          _pageSize = SmartPageSize.values.firstWhere((e) => e.name == ps,
              orElse: () => SmartPageSize.auto);
        }
      });
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('smartSave.format', _format.name);
      await p.setBool('smartSave.compressOn', _compressOn);
      await p.setDouble('smartSave.strength', _strength);
      await p.setBool('smartSave.longImage', _longImage);
      await p.setString('smartSave.pageSize', _pageSize.name);
    } catch (_) {}
  }

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _setProgress(double? v, String status) {
    if (mounted) {
      setState(() {
        _progress = v;
        _status = status;
      });
    }
  }

  bool _validate() {
    if (_name.text.trim().isEmpty) {
      _toast('Please enter a file name.');
      return false;
    }
    if (_format == _Format.pdf && _passwordOn) {
      if (_password.text.length < 4) {
        _toast('Password must be at least 4 characters.');
        return false;
      }
      if (_password.text != _confirm.text) {
        _toast('Passwords do not match.');
        return false;
      }
    }
    return true;
  }

  void _toast(String msg) {
    _celebrateSmart(context, FeedbackKind.error, big: false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Builds the output file(s) in a temp folder, streaming page by page.
  /// Returns the files; caller copies/shares them.
  Future<List<File>> _materialize({bool forceImage = false}) {
    final key = [
      forceImage,
      _format.name,
      _pageSize.name,
      _watermark,
      _passwordOn ? _password.text : '',
      _compressOn,
      _strength,
      _longImage,
      _effectiveBase,
    ].join('|');
    return _materializeCache.putIfAbsent(
        key, () => _materializeOnce(forceImage: forceImage));
  }

  Future<List<File>> _materializeOnce({bool forceImage = false}) async {
    final tmp = await getTemporaryDirectory();
    final dir = Directory(
        '${tmp.path}/smart_save_${DateTime.now().millisecondsSinceEpoch}');
    await dir.create(recursive: true);
    final base = _effectiveBase;
    if (_format == _Format.pdf && !forceImage) {
      _setProgress(null, 'Preparing PDF…');
      final noTransform = _pageSize == SmartPageSize.auto &&
          !_watermark &&
          !_passwordOn &&
          !_compressOn;
      if (noTransform && widget.sourcePath != null && widget.prepareBytes == null) {
        final src = File(widget.sourcePath!);
        if (await src.length() <= 0) throw 'Nothing to save (0 bytes)';
        final f = File('${dir.path}/$base.pdf');
        await src.copy(f.path);
        final copiedSize = await f.length();
        if (mounted) setState(() => _actualSize = copiedSize);
        return [f];
      }
      final source = await _sourceBytes();
      final bytes = await buildSmartPdfBytes(
        source,
        pageSize: _pageSize,
        watermark: _watermark,
        password: _passwordOn ? _password.text : null,
        compressStrength: _compressOn ? _strength : null,
        onProgress: _setProgress,
        isCancelled: () => _cancelled,
      );
      final f = File('${dir.path}/$base.pdf');
      await f.writeAsBytes(bytes, flush: true);
      return [f];
    }
    // IMAGE (JPG, 100% quality). Password does not apply to images;
    // compression only lowers the render resolution.
    _setProgress(null, 'Preparing images…');
    final pdf = await buildSmartPdfBytes(await _sourceBytes(),
        pageSize: _pageSize, watermark: _watermark);
    final files = <File>[];
    final pad = math.max(3, '$_pages'.length);
    String seq(int n) => n.toString().padLeft(pad, '0');
    if (!_longImage) {
      var i = 0;
      await for (final raster in Printing.raster(pdf, dpi: _imageDpi)) {
        if (_cancelled) throw 'Cancelled';
        i++;
        final encoded =
            await compute(_pngToJpgJob, (await raster.toPng(), 100));
        if (encoded == null) continue;
        final jpg = encoded.$1;
        final f = File('${dir.path}/$base-${seq(i)}.jpg');
        await f.writeAsBytes(jpg, flush: true);
        files.add(f);
        _setProgress(_pages == 0 ? null : i / _pages,
            'Image $i of $_pages ready');
      }
    } else {
      files.addAll(await _materializeLong(pdf, dir, base));
    }
    if (files.isEmpty) throw 'Could not create images from this PDF.';
    return files;
  }

  /// One tall JPG; very long documents split into parts so the phone
  /// gallery does not choke. Only one chunk is held in memory at a time.
  Future<List<File>> _materializeLong(
      Uint8List pdf, Directory dir, String base) async {
    const maxHeight = 14000;
    final chunk = <Uint8List>[];
    var chunkHeight = 0;
    var chunkWidth = 0;
    var part = 0;
    var pageNo = 0;
    final files = <File>[];

    Future<void> flush() async {
      if (chunk.isEmpty) return;
      part++;
      final jpg = await compute(
          _longImageJob, (List<Uint8List>.of(chunk), chunkWidth, chunkHeight));
      final f = File(
          '${dir.path}/$base-long-${part.toString().padLeft(2, '0')}.jpg');
      await f.writeAsBytes(jpg, flush: true);
      files.add(f);
      chunk.clear();
      chunkHeight = 0;
      chunkWidth = 0;
      _setProgress(null, 'Long image part $part ready');
    }

    await for (final raster in Printing.raster(pdf, dpi: _imageDpi)) {
      if (_cancelled) throw 'Cancelled';
      pageNo++;
      final encoded =
          await compute(_pngToJpgJob, (await raster.toPng(), 100));
      if (encoded == null) continue;
      if (chunk.isNotEmpty && chunkHeight + encoded.$3 > maxHeight) {
        await flush();
      }
      chunk.add(encoded.$1);
      chunkHeight += encoded.$3;
      chunkWidth = math.max(chunkWidth, encoded.$2);
      _setProgress(_pages == 0 ? null : pageNo / _pages,
          'Joining page $pageNo of $_pages');
    }
    await flush();
    // A single part does not need a part number.
    if (files.length == 1) {
      final renamed = await files.first.rename('${dir.path}/$base-long.jpg');
      return [renamed];
    }
    return files;
  }

  Future<File> _uniqueCopy(File src, Directory destDir) async {
    await destDir.create(recursive: true);
    final name = src.path.split('/').last;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var dest = File('${destDir.path}/$name');
    var n = 1;
    while (await dest.exists()) {
      dest = File('${destDir.path}/$stem ($n)$ext');
      n++;
    }
    return src.copy(dest.path);
  }

  /// Keeps part6 Library's metadata.json in sync (same JSON shape).
  Future<void> _registerInLibrary(List<File> saved) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final meta = File('${docs.path}/library/metadata.json');
      var list = <Map<String, dynamic>>[];
      if (await meta.exists()) {
        list = (jsonDecode(await meta.readAsString()) as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
      for (final f in saved) {
        if (!f.path.toLowerCase().endsWith('.pdf')) continue;
        list.removeWhere((e) => e['path'] == f.path);
        list.insert(0, {
          'name': f.path.split('/').last,
          'path': f.path,
          'favorite': false,
          'folder': '',
          'deleted': false,
          'date': DateTime.now().millisecondsSinceEpoch,
        });
      }
      await meta.parent.create(recursive: true);
      await meta.writeAsString(jsonEncode(list));
    } catch (_) {
      // Library also scans the folder, so a metadata miss is not fatal.
    }
  }

  Future<void> _saveToGallery(List<File> files) async {
    final folder = _longImage ? 'Long Images' : _effectiveBase;
    var done = 0;
    for (final f in files) {
      final name = f.path.split('/').last;
      try {
        await saveImageFileToGallery(f, name, folder);
      } on MissingPluginException {
        await _galleryFallbackFile(f, name, folder);
      } on PlatformException {
        await _galleryFallbackFile(f, name, folder);
      }
      done++;
      _setProgress(done / files.length, 'Saved $done of ${files.length} to Gallery');
    }
  }

  Future<void> _galleryFallbackFile(
      File src, String name, String folder) async {
    final dirs =
        await getExternalStorageDirectories(type: StorageDirectory.pictures);
    final base = (dirs != null && dirs.isNotEmpty)
        ? dirs.first.path
        : (await getApplicationDocumentsDirectory()).path;
    final dir = Directory('$base/SP Docs Pro/$folder');
    await dir.create(recursive: true);
    await src.copy('${dir.path}/$name');
  }

  /// WhatsApp / Telegram DIRECT share: package-targeted SEND intent
  /// opens that app's own chat-select screen. No generic share sheet
  /// fallback — if the app is missing, say so plainly.
  Future<void> _shareDirect(String app, List<File> files) async {
    final mime = _format == _Format.pdf ? 'application/pdf' : 'image/jpeg';
    bool? ok;
    try {
      ok = await _shareChannel.invokeMethod<bool>('shareTo', {
        'app': app, // 'whatsapp' | 'telegram'
        'paths': files.map((f) => f.path).toList(),
        'mime': mime,
        'text': _effectiveBase,
      });
    } catch (_) {
      ok = false;
    }
    if (ok != true) {
      throw '${app == 'whatsapp' ? 'WhatsApp' : 'Telegram'} is not installed on this phone';
    }
  }

  /// Runs one destination action. Returns a success message, or null when
  /// the user cancelled a picker (sheet stays open).
  Future<String?> _dispatch(_SaveAction action, List<File> files) async {
    final docs = await getApplicationDocumentsDirectory();
    switch (action) {
      case _SaveAction.whatsapp:
        _setProgress(null, 'Opening WhatsApp…');
        await _shareDirect('whatsapp', files);
        return 'Shared on WhatsApp';
      case _SaveAction.telegram:
        _setProgress(null, 'Opening Telegram…');
        await _shareDirect('telegram', files);
        return 'Shared on Telegram';
      case _SaveAction.share:
        _setProgress(null, 'Opening share…');
        await Share.shareXFiles(
          files.map((f) => XFile(f.path)).toList(),
          subject: _effectiveBase,
        );
        return 'Shared';
      case _SaveAction.gallery:
        if (_format == _Format.pdf) {
          // Gallery holds images: export JPG pages instead.
          final images = await _materialize(forceImage: true);
          await _saveToGallery(images);
        } else {
          await _saveToGallery(files);
        }
        return 'Saved to Gallery';
      case _SaveAction.phone:
        return _saveToPhone(files);
      case _SaveAction.privateFolder:
        final dir = Directory('${docs.path}/private');
        for (final f in files) {
          await _uniqueCopy(f, dir);
        }
        return 'Saved in Private Folder';
      case _SaveAction.app:
        if (_saveOriginal &&
            widget.originalPath != null &&
            files.length == 1 &&
            _format == _Format.pdf) {
          try {
            await files.first.copy(widget.originalPath!);
            await _registerInLibrary([File(widget.originalPath!)]);
            widget.onOriginalSaved?.call();
            return 'Original file updated';
          } catch (_) {
            // Original came from another app (content:// / read-only):
            // keep the edit safe in Downloads instead of failing.
            await saveFileToDownloads(files.first);
            return 'Original was read-only, saved to Downloads/SP Docs Pro';
          }
        }
        final dir = Directory('${docs.path}/library');
        final saved = <File>[];
        for (final f in files) {
          saved.add(await _uniqueCopy(f, dir));
        }
        await _registerInLibrary(saved);
        return 'Saved in App Library';
    }
  }

  Future<String?> _saveToPhone(List<File> files) async {
    // Primary: Downloads/SP Docs Pro via MediaStore (permission popup on
    // Android 9 and below, none needed on Android 10+).
    try {
      await requestStoragePermission();
      var done = 0;
      for (final f in files) {
        await saveFileToDownloads(f);
        done++;
        _setProgress(done / files.length,
            'Saved $done of ${files.length} to Downloads');
      }
      return files.length == 1
          ? 'Saved to Downloads/SP Docs Pro'
          : 'Saved ${files.length} files to Downloads/SP Docs Pro';
    } on MissingPluginException {
      // fall through to SAF picker below
    } on PlatformException catch (e) {
      if (e.code == 'PERMISSION_DENIED') rethrow;
      // fall through to SAF picker below
    }
    // Fallback: let the user pick the exact location (SAF). The picked
    // location is a content:// URI on Android, written natively.
    // Native SAF picker (getSaveLocation is unimplemented on Android).
    var done = 0;
    for (final f in files) {
      final name = f.path.split('/').last;
      final saved = await saveFileViaPicker(f);
      if (saved == null) return done == 0 ? null : 'Saved $done files';
      done++;
      _setProgress(done / files.length, 'Saved $done of ${files.length}');
    }
    return 'Saved ${files.length} files to phone storage';
  }

  Future<void> _run(_SaveAction action) async {
    if (_busy || !_validate()) return;
    if (widget.unavailableMessage != null) {
      await showError(context, widget.unavailableMessage!);
      return;
    }
    _celebrateSmart(context, FeedbackKind.select, big: false);
    setState(() {
      _busy = true;
      _cancelled = false;
      _progress = null;
      _status = _preparing ? 'Preparing PDF…' : 'Working…';
    });
    try {
      await _savePrefs();
      if (_preparing) _setProgress(null, 'Preparing PDF…');
      await _ensurePrepared();
      if (_cancelled) throw 'Cancelled';
      // Gallery from a PDF materialises its own JPGs in _dispatch.
      final files = (action == _SaveAction.gallery && _format == _Format.pdf)
          ? <File>[]
          : await _materialize();
      if (_cancelled) throw 'Cancelled';
      final message = await _dispatch(action, files);
      if (!mounted) return;
      if (message == null) {
        setState(() => _busy = false); // picker cancelled, stay open
        return;
      }
      _celebrateSmart(
        context,
        action == _SaveAction.privateFolder
            ? FeedbackKind.lock
            : _format == _Format.image
                ? FeedbackKind.image
                : FeedbackKind.save,
        message: message,
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      if (e.toString().contains('Cancelled')) {
        _toast('Cancelled.');
      } else {
        await showError(context, e);
      }
    }
  }

  Widget _section(String title, Widget child) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFE8DFF5)),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, color: kInk, fontSize: 15)),
          const SizedBox(height: 10),
          child,
          ]),
        ),
      );

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(right: 8, bottom: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: selected,
          onSelected: _busy
              ? null
              : (_) {
                  _celebrateSmart(context, FeedbackKind.select, big: false);
                  onTap();
                },
        ),
      );

  Widget _actionTile(
          _SaveAction action, IconData icon, String label, Color color) =>
      InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _busy ? null : () => _run(action),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: color, size: 26),
            const SizedBox(height: 6),
            Text(label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w700, color: kInk)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final isPdf = _format == _Format.pdf;
    return Container(
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.92),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFF6EC), Color(0xFFF1EAFE), Color(0xFFE6FBF3)],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(height: 10),
        Container(
          width: 44,
          height: 5,
          decoration: BoxDecoration(
              color: kMuted.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(3)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 8, 0),
          child: Row(children: [
            const Icon(Icons.save_alt, color: kPrimary),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Save & Share',
                  style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w900, color: kInk)),
            ),
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            ),
          ]),
        ),
        Flexible(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              TextField(
                controller: _name,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: 'File name',
                  suffixText: isPdf
                      ? '.pdf'
                      : _longImage
                          ? '-long.jpg'
                          : '-001.jpg',
                  prefixIcon: Icon(
                      isPdf ? Icons.picture_as_pdf : Icons.image,
                      color: isPdf ? Colors.redAccent : Colors.teal),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 6, children: [
                Chip(
                    avatar: const Icon(Icons.description, size: 16),
                    label: Text(_pages > 0 ? '$_pages pages' : 'Pages: —')),
                Chip(
                    avatar: const Icon(Icons.storage, size: 16),
                    label: Text(_knownSize > 0
                        ? formatFileSize(_knownSize)
                        : 'Preparing…')),
                Chip(
                  avatar: const Icon(Icons.auto_awesome, size: 16),
                  label: Text('Estimated: ${formatFileSize(_estimatedBytes)}'),
                  backgroundColor: const Color(0xFFE6FBF3),
                ),
              ]),
              if (widget.unavailableMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFE9EC),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(widget.unavailableMessage!,
                      style: const TextStyle(color: kInk, height: 1.4)),
                ),
              ],
              if (_preparing && !_busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(minHeight: 6),
                const SizedBox(height: 6),
                const Text('Preparing PDF in background…',
                    style: TextStyle(color: kMuted)),
              ],
              const SizedBox(height: 14),
              SegmentedButton<_Format>(
                segments: const [
                  ButtonSegment(
                      value: _Format.pdf,
                      icon: Icon(Icons.picture_as_pdf),
                      label: Text('PDF')),
                  ButtonSegment(
                      value: _Format.image,
                      icon: Icon(Icons.image),
                      label: Text('IMAGE (JPG)')),
                ],
                selected: {_format},
                onSelectionChanged: _busy
                    ? null
                    : (s) {
                        _celebrateSmart(context, FeedbackKind.convert, big: false);
                        _touched.add('format');
                        setState(() => _format = s.first);
                      },
              ),
              const SizedBox(height: 14),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: isPdf
                    ? _section(
                        'Password protection (AES-256)',
                        Column(children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Set a password'),
                            subtitle: const Text(
                                'Anyone opening the PDF will need it.'),
                            value: _passwordOn,
                            onChanged: _busy
                                ? null
                                : (v) {
                                    _celebrateSmart(
                                        context,
                                        v
                                            ? FeedbackKind.lock
                                            : FeedbackKind.unlock,
                                        big: false);
                                    setState(() => _passwordOn = v);
                                  },
                          ),
                          if (_passwordOn) ...[
                            TextField(
                              controller: _password,
                              obscureText: !_showPassword,
                              decoration: InputDecoration(
                                labelText: 'Password',
                                suffixIcon: IconButton(
                                  icon: Icon(_showPassword
                                      ? Icons.visibility_off
                                      : Icons.visibility),
                                  onPressed: () => setState(
                                      () => _showPassword = !_showPassword),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _confirm,
                              obscureText: !_showPassword,
                              decoration: const InputDecoration(
                                  labelText: 'Confirm password'),
                            ),
                          ],
                        ]),
                      )
                    : _section(
                        'Image options',
                        Column(children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Long image'),
                            subtitle: const Text(
                                'Join all pages into one tall JPG (very long PDFs split into parts).'),
                            value: _longImage,
                            onChanged: _busy
                                ? null
                                : (v) {
                                    _celebrateSmart(context, FeedbackKind.image,
                                        big: false);
                                    _touched.add('longImage');
                                    setState(() => _longImage = v);
                                  },
                          ),
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                                'JPG at 100% quality, named in sequence (…-001, …-002). Password applies to PDF only.',
                                style: TextStyle(color: kMuted, fontSize: 13)),
                          ),
                        ]),
                      ),
              ),
              _section(
                'Compress',
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(isPdf ? 'Compress PDF' : 'Reduce image size'),
                    subtitle: Text(isPdf
                        ? 'Smaller file, easier to share.'
                        : 'Lowers render resolution; JPG stays 100% quality.'),
                    value: _compressOn,
                    onChanged: _busy
                        ? null
                        : (v) {
                            _celebrateSmart(context, FeedbackKind.compress,
                                big: false);
                            _touched.add('compress');
                            setState(() => _compressOn = v);
                          },
                  ),
                  if (_compressOn) ...[
                    Row(children: [
                      const Text('10%', style: TextStyle(color: kMuted)),
                      Expanded(
                        child: Slider(
                          value: _strength,
                          min: 10,
                          max: 90,
                          divisions: 80,
                          label: '${_strength.round()}%',
                          onChanged: _busy
                              ? null
                              : (v) {
                                  _touched.add('compress');
                                  setState(() => _strength = v);
                                },
                        ),
                      ),
                      const Text('90%', style: TextStyle(color: kMuted)),
                      const SizedBox(width: 8),
                      Text('${_strength.round()}%',
                          style: const TextStyle(
                              fontWeight: FontWeight.w900, color: kInk)),
                    ]),
                    Wrap(children: [
                      for (final (label, value) in [
                        ('Light', 20.0),
                        ('Balanced', 50.0),
                        ('Strong', 75.0),
                        ('Maximum', 90.0),
                      ])
                        _chip(label, _strength == value,
                            () {
                              _touched.add('compress');
                              setState(() => _strength = value);
                            }),
                    ]),
                    Text(
                      isPdf
                          ? (_strength <= 30
                              ? 'Light: text stays selectable, size drops a little.'
                              : 'Above 30% pages become images — text will not be selectable.')
                          : 'Render resolution: ${_imageDpi.round()} DPI.',
                      style: const TextStyle(color: kMuted, fontSize: 13),
                    ),
                  ],
                ]),
              ),
              _section(
                'Watermark & page size',
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Watermark: $watermarkText'),
                    subtitle: const Text('Light diagonal mark on every page.'),
                    value: _watermark,
                    onChanged: _busy
                        ? null
                        : (v) {
                            _celebrateSmart(context, FeedbackKind.watermark,
                                big: false);
                            setState(() => _watermark = v);
                          },
                  ),
                  const Text('Page size',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(children: [
                    for (final (label, value) in [
                      ('Auto', SmartPageSize.auto),
                      ('A4', SmartPageSize.a4),
                      ('Letter', SmartPageSize.letter),
                      ('Legal', SmartPageSize.legal),
                    ])
                      _chip(label, _pageSize == value,
                          () {
                          _touched.add('pageSize');
                          setState(() => _pageSize = value);
                        }),
                  ]),
                ]),
              ),
              if (widget.originalPath != null)
                _section(
                  'Save as',
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                            value: true,
                            icon: Icon(Icons.edit_document),
                            label: Text('Original file')),
                        ButtonSegment(
                            value: false,
                            icon: Icon(Icons.copy),
                            label: Text('Copy')),
                      ],
                      selected: {_saveOriginal},
                      onSelectionChanged: _busy
                          ? null
                          : (s) {
                              _celebrateSmart(context, FeedbackKind.select,
                                  big: false);
                              setState(() => _saveOriginal = s.first);
                            },
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _saveOriginal
                          ? '“Save in App” will overwrite the original file.'
                          : 'The original file stays untouched.',
                      style: const TextStyle(color: kMuted, fontSize: 13),
                    ),
                  ]),
                ),
              if (_busy) ...[
                LinearProgressIndicator(value: _progress, minHeight: 8),
                const SizedBox(height: 8),
                Row(children: [
                  Expanded(
                      child: Text(_status,
                          style: const TextStyle(color: kMuted))),
                  TextButton.icon(
                    onPressed: () => setState(() => _cancelled = true),
                    icon: const Icon(Icons.cancel_outlined),
                    label: const Text('Cancel'),
                  ),
                ]),
                const SizedBox(height: 8),
              ],
              const Text('Where to?',
                  style: TextStyle(
                      fontWeight: FontWeight.w900, color: kInk, fontSize: 16)),
              const SizedBox(height: 10),
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 0.95,
                children: [
                  _actionTile(_SaveAction.whatsapp, Icons.chat, 'WhatsApp',
                      const Color(0xFF25D366)),
                  _actionTile(_SaveAction.telegram, Icons.send, 'Telegram',
                      const Color(0xFF229ED9)),
                  _actionTile(_SaveAction.phone, Icons.phone_android,
                      'Phone Storage', kPrimary),
                  _actionTile(_SaveAction.gallery, Icons.photo_library,
                      'Gallery', const Color(0xFF9B5DE5)),
                  _actionTile(_SaveAction.privateFolder, Icons.lock,
                      'Private Folder', const Color(0xFFF15BB5)),
                  _actionTile(_SaveAction.share, Icons.cloud_upload,
                      'Drive / More', const Color(0xFF00B4A2)),
                  _actionTile(_SaveAction.app, Icons.library_books,
                      'Save in App', const Color(0xFFFF8A3D)),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Gallery saves JPG images to Pictures/SP Docs Pro. Drive / More opens the system share sheet.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ]),
    );
  }
}


/// Save & Share sheet for non-PDF files (docx/jpg/png/txt...): same
/// destinations as the PDF sheet. Watermark/page-size are PDF-only.
Future<bool> showGenericSaveSheet(BuildContext context, File file) async {
  final name = file.path.split('/').last;
  final choice = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Save & Share',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          FutureBuilder<int>(
            future: file.length(),
            builder: (_, snap) => Text(
                snap.hasData ? '$name · ${formatFileSize(snap.data!)}' : name,
                style: const TextStyle(color: Colors.black54)),
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final (label, icon) in [
              ('WhatsApp', Icons.chat), ('Telegram', Icons.send),
              ('Phone Storage', Icons.phone_android),
              ('Gallery', Icons.photo_library),
              ('Private Folder', Icons.lock),
              ('Drive / More', Icons.cloud_upload),
              ('Save in App', Icons.library_books),
            ])
              ActionChip(
                avatar: Icon(icon, size: 18),
                label: Text(label),
                onPressed: () => Navigator.pop(ctx, label),
              ),
          ]),
        ]),
      ),
    ),
  );
  if (choice == null || !context.mounted) return false;
  if (await file.length() <= 0) throw 'Nothing to save (0 bytes)';
  final docs = await getApplicationDocumentsDirectory();
  switch (choice) {
    case 'WhatsApp':
    case 'Telegram':
      final ok = await _shareChannel.invokeMethod<bool>('shareTo', {
        'app': choice.toLowerCase(),
        'paths': [file.path],
        'mime': mimeForName(name),
        'text': name,
      });
      if (ok != true) throw '$choice is not installed on this phone';
    case 'Phone Storage':
      await saveFileToDownloads(file);
    case 'Gallery':
      if (name.toLowerCase().endsWith('.jpg') ||
          name.toLowerCase().endsWith('.jpeg') ||
          name.toLowerCase().endsWith('.png')) {
        await saveImageFileToGallery(file, name, 'SP Docs Pro');
      } else {
        await saveFileToDownloads(file);
      }
    case 'Private Folder':
      final dir = Directory('${docs.path}/private');
      await dir.create(recursive: true);
      await file.copy('${dir.path}/$name');
    case 'Drive / More':
      await Share.shareXFiles([XFile(file.path)], subject: name);
    case 'Save in App':
      final dir = Directory('${docs.path}/library');
      await dir.create(recursive: true);
      await file.copy('${dir.path}/$name');
  }
  if (context.mounted) {
    showActionFeedback(context, FeedbackKind.save, message: 'Saved');
  }
  return true;
}
