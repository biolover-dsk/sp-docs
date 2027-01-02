// Advanced PDF Reader for SP Docs Pro.
//
// English UI, pastel theme. Uses only packages already in pubspec.yaml:
// syncfusion_flutter_pdf, printing, image_picker, image, flutter_tts,
// shared_preferences, file_selector, share_plus, path_provider.
//
// Existing app APIs used here:
//  - showActionFeedback(context, FeedbackKind.x, message: ...) from
//    feedback.dart  (animation + light sound; there is no celebrate()/Act
//    in this codebase, this is the real equivalent)
//  - AppSettings (watermarkOn / soundOn / animationOn) from settings.dart
//  - PastelBackground + kBg/kPrimary/kInk/kMuted from theme.dart
//  - addWatermark / copyPages / safeName / saveFileFlow from utils.dart
//  - showError from errors.dart
//  - Library / LibEntry from part6.dart (recent + favorite files)
//
// API assumptions (syncfusion_flutter_pdf 27.x / printing 5.x):
//  - PdfDocument(inputBytes: bytes, password: pw) throws on a wrong or
//    missing password for an encrypted file.
//  - doc.pages[i].size, doc.pages.count, page.createTemplate(),
//    page.graphics.drawImage/drawString/drawLine/drawRectangle/drawEllipse,
//    PdfBitmap(bytes), PdfPen(color, width:), PdfSolidBrush(PdfColor(r,g,b)),
//    page.rotation = PdfPageRotateAngle.rotateAngle90 etc.
//  - PdfTextExtractor(doc).extractText(startPageIndex: i, endPageIndex: i)
//  - doc.bookmarks / doc.documentInformation are read through `dynamic`
//    inside try/catch, so a shape change there cannot break compilation.
//  - Printing.raster(bytes, pages: [i], dpi: d) yields PdfRaster with
//    toPng(); Printing.layoutPdf(onLayout: ..., name: ...) prints.
//  - Encrypted PDFs stay encrypted. pdfrx receives the entered
//    password through passwordProvider for viewing/thumbnails;
//    Printing.raster and whole-document decrypted copies are not
//    used for locked or large files.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, KeyDownEvent, LogicalKeyboardKey, MethodChannel, MissingPluginException;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' as pdfrx;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'fast/native_bridge.dart';
import 'large_file.dart';
import 'feedback.dart';
import 'office_reader.dart';
import 'permissions.dart';
import 'phone_save.dart';
import 'reader/smooth_viewer.dart';
import 'reader/thumbnails.dart';
import 'resume.dart';
import 'part6.dart' show Library, LibEntry;
import 'settings.dart';
import 'smart_tts.dart';
import 'text_clean.dart';
import 'theme.dart';
import 'utils.dart';
import 'smart_save.dart' show showSmartSaveSheet;

// ---------------------------------------------------------------------------
// Small shared helpers
// ---------------------------------------------------------------------------

String _fmtBytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  return '${(n / (1024 * 1024)).toStringAsFixed(2)} MB';
}

String _baseName(String name) =>
    name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');

void _toast(BuildContext context, String msg) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(msg)));
}

/// Pastel rounded sheet container used by every reader panel.
Widget _sheet(BuildContext context, String title, Widget child) {
  return SafeArea(
    child: Padding(
      padding: EdgeInsets.only(
        left: 18,
        right: 18,
        top: 14,
        bottom: 18 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 44,
              height: 5,
              decoration: BoxDecoration(
                color: const Color(0xFFD9CFF2),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(title,
              style: const TextStyle(
                  fontSize: 19, fontWeight: FontWeight.w800, color: kInk)),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}

const _sheetShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(26)));

// ---------------------------------------------------------------------------
// Reader dashboard: open a PDF, recent + favorites from the app library
// ---------------------------------------------------------------------------

class ReaderDashboard extends StatefulWidget {
  const ReaderDashboard({super.key});

  @override
  State<ReaderDashboard> createState() => _ReaderDashboardState();
}

class _ReaderDashboardState extends State<ReaderDashboard> {
  List<LibEntry> _all = [];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    List<LibEntry> list = [];
    try {
      // Library.load() already merges metadata.json with every PDF found
      // in the app documents folder and the library folder.
      list = await Library.load();
    } catch (_) {
      try {
        final docs = await getApplicationDocumentsDirectory();
        await for (final e in docs.list()) {
          if (e is File && e.path.toLowerCase().endsWith('.pdf')) {
            list.add(LibEntry(e.path.split('/').last, e.path,
                date: e.statSync().modified.millisecondsSinceEpoch));
          }
        }
        list.sort((a, b) => b.date.compareTo(a.date));
      } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _all = list.where((e) => !e.deleted).toList();
        _loading = false;
      });
    }
  }

  List<LibEntry> get _shown => _query.trim().isEmpty
      ? _all
      : _all
          .where((e) => e.name.toLowerCase().contains(_query.toLowerCase()))
          .toList();

  Future<List<int>> _headerForPath(String? path) async {
    if (path == null || path.isEmpty) return const [];
    try {
      final chunks = await File(path).openRead(0, 8192).toList();
      return [for (final chunk in chunks) ...chunk];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _openPayload(PickedDocument doc) async {
    final header = doc.hasBytes
        ? doc.bytes!.take(8192).toList()
        : await _headerForPath(doc.path);
    final route = documentOpenRoute(
      name: doc.name,
      size: doc.size,
      mime: doc.mime,
      header: header,
      hasBytes: doc.hasBytes,
      hasPath: doc.hasPath,
    );
    if (!mounted) return;
    showActionFeedback(context, FeedbackKind.open,
        message: 'Opening PDF', big: false);
    switch (route) {
      case DocumentOpenRoute.pdfFile:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderScreen(
              initialFilePath: doc.path,
              initialFileSize: doc.size,
              initialName: doc.name,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
      case DocumentOpenRoute.pdfBytes:
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderScreen(
              initialBytes: doc.bytes,
              initialName: doc.name,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
      case DocumentOpenRoute.largeOfficeBlocked:
        await showLargeOfficeMessage(context, doc.name);
      case DocumentOpenRoute.officeBytes:
      case DocumentOpenRoute.officeFileSmall:
        final bytes = doc.bytes ?? await File(doc.path!).readAsBytes();
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OfficeReaderScreen(
              bytes: bytes,
              name: doc.name,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
    }
    _refresh();
  }

  Future<void> _openEntry(LibEntry e) async {
    try {
      if (e.isExternal) {
        // Push the full reader immediately. It opens the content URI
        // by fd; Recent/Resume/cache work happens after first page.
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderScreen(
              initialExternalUri: e.uri,
              initialFileSize: e.size > 0 ? e.size : null,
              initialName: e.name,
              originalPath: e.uri,
              fallbackFilePath: e.path.isEmpty ? null : e.path,
            ),
          ),
        );
        _refresh();
        return;
      }
      final file = File(e.path);
      final size = await file.length();
      await _openPayload(PickedDocument(
        name: e.name,
        uri: '',
        path: e.path,
        size: size,
      ));
    } catch (err) {
      if (mounted) await showError(context, err);
    }
  }

  Future<void> _deleteEntry(LibEntry e) async {
    try {
      await Library.deleteFromHome(e);
      if (e.isExternal) await releaseUriPermission(e.uri);
      if (!mounted) return;
      setState(() => _all.removeWhere((x) => x.key == e.key));
      showActionFeedback(context, FeedbackKind.delete,
          message: e.isExternal
              ? 'Removed from Recent'
              : 'Deleted',
          big: false);
    } catch (err) {
      if (mounted) await showError(context, err);
    }
  }

  Future<void> _toggleFavorite(LibEntry e) async {
    setState(() => e.favorite = !e.favorite);
    try {
      await Library.save(_all);
    } catch (_) {}
    if (mounted) {
      showActionFeedback(context, FeedbackKind.star,
          message: e.favorite ? 'Added to favorites' : 'Removed from favorites',
          big: false);
    }
  }

  Widget _entryTile(LibEntry e) {
    int size = e.size;
    if (!e.isExternal) {
      try {
        size = File(e.path).lengthSync();
      } catch (_) {}
    }
    final date = e.date > 0
        ? DateTime.fromMillisecondsSinceEpoch(e.date)
        : null;
    return _SwipeDeleteTile(
      key: ValueKey('home-${e.key}'),
      onDelete: () => _deleteEntry(e),
      child: Card(
      child: ListTile(
        leading: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: const Color(0xFFFFE9EC),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(Icons.picture_as_pdf, color: Color(0xFFE63946)),
        ),
        title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text([
          if (size > 0) _fmtBytes(size),
          if (date != null)
            '${date.day}/${date.month}/${date.year}',
          if (e.isExternal) 'Phone file',
          if (e.folder.isNotEmpty) e.folder,
        ].join('  ·  ')),
        trailing: IconButton(
          icon: Icon(
            e.favorite ? Icons.star : Icons.star_border,
            color: e.favorite ? const Color(0xFFFFB703) : kMuted,
          ),
          tooltip: 'Favorite',
          onPressed: () => _toggleFavorite(e),
        ),
        onTap: () => _openEntry(e),
      ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favorites = _shown.where((e) => e.favorite).toList();
    // Body only: MainShell provides the Scaffold, AppBar and background.
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [
                    Color(0xFFBFE3FF),
                    Color(0xFFE4D9FF),
                    Color(0xFFCFF7E8),
                  ]),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.menu_book, size: 34, color: kInk),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text('Read, annotate and study',
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: kInk)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Dark and sepia modes, notes, bookmarks, read aloud, '
                      'and dictionary — all in one reader.',
                      style: TextStyle(color: Color(0xFF5B5470), height: 1.35),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const ReaderScreen()),
                        );
                        _refresh();
                      },
                      icon: const Icon(Icons.folder_open),
                      label: const Text('Open PDF / PPT / Word / Excel'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: 'Search recent and favorite files',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 18),
              if (_loading)
                const Center(
                    child: Padding(
                  padding: EdgeInsets.all(28),
                  child: CircularProgressIndicator(),
                ))
              else if (_all.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(22),
                    child: Text(
                      'No files yet.\nTap "Open" to pick a PDF, PPT, Word, Excel, text or image file. '
                      'Files you save in SP Docs Pro will appear here as Recent.',
                      textAlign: TextAlign.center,
                      style: TextStyle(height: 1.45, color: kMuted),
                    ),
                  ),
                )
              else ...[
                if (favorites.isNotEmpty) ...[
                  const Text('Favorites',
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: kInk)),
                  const SizedBox(height: 8),
                  ...favorites.map(_entryTile),
                  const SizedBox(height: 14),
                ],
                const Text('Recent',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: kInk)),
                const SizedBox(height: 8),
                if (_shown.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(14),
                    child: Text('Nothing matches your search.',
                        style: TextStyle(color: kMuted)),
                  )
                else
                  ..._shown.map(_entryTile),
              ],
            ],
          ),
    );
  }
}

/// Left swipe reveals a Delete button underneath; tapping Delete
/// removes the entry. A plain swipe alone never deletes anything.
class _SwipeDeleteTile extends StatefulWidget {
  final Widget child;
  final VoidCallback onDelete;
  const _SwipeDeleteTile(
      {super.key, required this.child, required this.onDelete});
  @override
  State<_SwipeDeleteTile> createState() => _SwipeDeleteTileState();
}

class _SwipeDeleteTileState extends State<_SwipeDeleteTile> {
  double _dx = 0;
  static const _reveal = 92.0;
  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Stack(children: [
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              width: _reveal,
              height: double.infinity,
              child: Material(
                color: const Color(0xFFE63946),
                child: InkWell(
                  onTap: widget.onDelete,
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.delete, color: Colors.white),
                      SizedBox(height: 3),
                      Text('Delete',
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (d) => setState(
              () => _dx = (_dx + d.delta.dx).clamp(-_reveal, 0.0)),
          onHorizontalDragEnd: (d) => setState(
              () => _dx = (_dx < -_reveal / 2 || (d.primaryVelocity ?? 0) < -250)
                  ? -_reveal
                  : 0),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            transform: Matrix4.translationValues(_dx, 0, 0),
            child: widget.child,
          ),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Reader models
// ---------------------------------------------------------------------------

enum _ViewMode { normal, dark, sepia, night }

enum _LayoutMode { smooth, single, continuous, twoPage, autoScroll, reflow, split }

enum _Tool {
  none,
  pen,
  highlighter,
  eraser,
  rect,
  circle,
  line,
  arrow,
  underline,
  strikethrough,
  highlight,
  sticky,
}

/// One page as currently shown: either an original PDF page, an inserted
/// blank page, or an inserted gallery-photo page. Rotation and crop are
/// stored per shown page so inserts never disturb other pages.
class _PageRef {
  int? orig; // index into the original PDF, null for inserted pages
  Uint8List? photo; // gallery photo bytes for an inserted photo page
  Size size; // page size in PDF points
  int rotation = 0; // 0 / 90 / 180 / 270 (extra, on top of the PDF's own)
  double cropL = 0, cropT = 0, cropR = 0, cropB = 0; // fractions 0..0.45

  _PageRef({this.orig, this.photo, required this.size});

  bool get isBlank => orig == null && photo == null;
  bool get hasCrop => cropL + cropT + cropR + cropB > 0.001;
  Size get croppedSize => Size(
        size.width * (1 - cropL - cropR),
        size.height * (1 - cropT - cropB),
      );
}

/// A drawn annotation. Points are normalised (0..1) to the full page, so
/// they survive zoom, rotation of the view and different screen sizes.
class _Stroke {
  bool locked = false;
  Rect get bounds {
    var l = 1.0, t = 1.0, r = 0.0, b = 0.0;
    for (final q in pts) {
      l = math.min(l, q.dx); t = math.min(t, q.dy);
      r = math.max(r, q.dx); b = math.max(b, q.dy);
    }
    // Minimum tappable box for dots / thin lines.
    return Rect.fromLTRB(math.max(0, l - 0.02), math.max(0, t - 0.02),
        math.min(1, r + 0.02), math.min(1, b + 0.02));
  }
  int page;
  _Tool tool;
  int color; // ARGB
  double width; // in normalised page-width units (approx)
  List<Offset> pts;
  _Stroke(this.page, this.tool, this.color, this.width, this.pts);

  Map<String, dynamic> toJson() => {
        'p': page,
        't': tool.name,
        'c': color,
        'w': width,
        'pts': pts.map((o) => [o.dx, o.dy]).toList(),
        'locked': locked,
      };

  factory _Stroke.fromJson(Map<String, dynamic> j) => _Stroke(
        (j['p'] as num?)?.toInt() ?? 0,
        _Tool.values.firstWhere((t) => t.name == j['t'],
            orElse: () => _Tool.pen),
        (j['c'] as num?)?.toInt() ?? 0xFF066CFF,
        (j['w'] as num?)?.toDouble() ?? 0.006,
        ((j['pts'] as List?) ?? [])
            .map((e) => Offset((e[0] as num).toDouble(),
                (e[1] as num).toDouble()))
            .toList(),
      )..locked = j['locked'] == true;
}

class _Note {
  bool locked = false;
  int page;
  double x, y; // normalised pin position
  String text;
  _Note(this.page, this.x, this.y, this.text);
  Map<String, dynamic> toJson() =>
      {'p': page, 'x': x, 'y': y, 't': text, 'locked': locked};
  factory _Note.fromJson(Map<String, dynamic> j) => _Note(
        (j['p'] as num?)?.toInt() ?? 0,
        (j['x'] as num?)?.toDouble() ?? 0.5,
        (j['y'] as num?)?.toDouble() ?? 0.5,
        cleanExtractedText('${j['t'] ?? ''}'),
      )..locked = j['locked'] == true;
}

class _Bookmark {
  int page;
  String tag;
  String note;
  _Bookmark(this.page, this.tag, this.note);
  Map<String, dynamic> toJson() => {'p': page, 'tag': tag, 'n': note};
  factory _Bookmark.fromJson(Map<String, dynamic> j) => _Bookmark(
        (j['p'] as num?)?.toInt() ?? 0,
        cleanExtractedText('${j['tag'] ?? 'Revision'}'),
        cleanExtractedText('${j['n'] ?? ''}'),
      );
}

/// A gallery photo placed on top of a page. Position/size are normalised
/// to the page. Kept in memory (and burned in on save); photo bytes are
/// deliberately not stored in SharedPreferences.
class _OverlayImage {
  bool locked = false;
  int page;
  Uint8List bytes;
  double x = 0.25, y = 0.25, w = 0.5, h = 0.35;
  int rotation = 0; // degrees, steps of 90
  double cropL = 0, cropT = 0, cropR = 0, cropB = 0;
  _OverlayImage(this.page, this.bytes);
}

class _TocEntry {
  final String title;
  final int page; // shown-page index, -1 when unknown
  final int level;
  const _TocEntry(this.title, this.page, this.level);
}

class _SearchHit {
  final int page;
  final int count;
  final String snippet;
  const _SearchHit(this.page, this.count, this.snippet);
}

/// Whole-PDF undo snapshot: document bytes + pages + every edit layer.
/// Byte arrays (PDF/photo) are shared references, never copied.
class _Snapshot {
  final Uint8List? bytes;
  final List<_PageRef> pages;
  final List<_Stroke> strokes;
  final List<_Note> notes;
  final List<_Bookmark> bookmarks;
  final List<_OverlayImage> images;
  final int current;
  final bool edited;
  const _Snapshot(this.bytes, this.pages, this.strokes, this.notes,
      this.bookmarks, this.images, this.current, this.edited);
}

// ---------------------------------------------------------------------------
// Reader screen
// ---------------------------------------------------------------------------

class ReaderScreen extends StatefulWidget {
  final Uint8List? initialBytes;

  /// File-backed route for large PDFs. When this is set, the whole
  /// file is never loaded into Dart memory.
  final String? initialFilePath;
  final int? initialFileSize;
  final String? initialName;
  final String? originalPath;
  final int? initialPage; // resume: open at this page

  /// External content:// URI (WhatsApp/Open With/Recent). The reader
  /// screen is pushed with metadata only and opens by fd.
  final String? initialExternalUri;
  final String? initialMime;
  final String? fallbackFilePath;

  const ReaderScreen({
    super.key,
    this.initialBytes,
    this.initialFilePath,
    this.initialFileSize,
    this.initialName,
    this.originalPath,
    this.initialPage,
    this.initialExternalUri,
    this.initialMime,
    this.fallbackFilePath,
  });

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  // Document
  Uint8List? _bytes; // small-file working bytes; null in large mode
  String? _filePath; // file-backed large PDF path
  int _fileSize = 0;
  bool _largeMode = false;
  String _name = 'PDF Reader';
  String? _originalPath;
  PdfDocument? _doc; // Syncfusion doc for small-file text/bookmarks
  pdfrx.PdfDocument? _pdfrxDoc; // one opened document reused by viewer
  String? _externalUri;
  String? _externalMime;
  double? _openProgress;
  String _openStatus = 'Opening…';
  String? _openCopyJob;
  bool _afterFirstPageStarted = false;
  List<_PageRef> _pages = [];
  bool _loading = true;
  bool _edited = false;
  String? _passwordUsed;

  bool get _lockedMode => _passwordUsed != null;
  bool get _memorySafeMode => _largeMode || _lockedMode;
  bool get _hasDocument =>
      _pageCount > 0 &&
      (_bytes != null || _filePath != null || _pdfrxDoc != null);

  // Reading position / appearance
  int _current = 0;
  _ViewMode _viewMode = _ViewMode.normal;
  // Default: continuous scroll (as before). Tapping a page in the scroll
  // list opens that page in single-page swipe mode.
  _LayoutMode _layout = _LayoutMode.smooth; // Claude Part 1: pdfrx default
  bool _singleFromScroll = false; // single mode opened by tapping a page
  double _brightness = 1.0;
  bool _keepScreenOn = false; // FLAG_KEEP_SCREEN_ON via native channel
  double _autoSpeed = 40; // px per second
  bool _autoPlaying = false;
  double _reflowFont = 17;
  bool _reflowSelectable = false;
  int _splitA = 0;
  int _splitB = 1;
  // 100-feature hub state (3-dot menu). Existing tools stay same.
  String _filter = 'Normal';
  double _contrast = 1, _saturation = 1, _warmth = 0;
  bool _focusRuler = false, _guideLine = false, _tapZones = false;
  bool _keyboardNav = true;
  double _focusY = 0.45, _focusHeight = 96, _marginDim = 0;
  DateTime _sessionStart = DateTime.now();
  Timer? _eyeTimer;
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  // Controllers
  final _pageCtrl = PageController();
  final _pairCtrl = PageController();
  final _scrollCtrl = ScrollController();
  final _smoothKey = GlobalKey<SmoothPdfViewerState>();
  Timer? _autoTimer;

  // Render + text caches
  final Map<String, Future<Uint8List?>> _rasterCache = {};
  // Drawer thumbnails: pdfrx 180px + 32MB RAM / 100MB disk cache,
  // urgent+idle nearest-first queues (see reader/thumbnails.dart).
  PdfThumbnailService? _thumbs;
  final Map<int, String> _textCache = {};
  // At most 2 native page renders at once: fast scrolling used to fire
  // many simultaneous high-DPI renders -> lag and OOM kills.
  int _rasterRunning = 0;
  final List<Completer<void>> _rasterWaiters = [];
  Timer? _persistTimer;
  // Cumulative page offsets for O(log n) scroll tracking.
  List<double> _cumHeights = const [];
  double _cumWidth = -1;
  int _cumCount = -1;
  List<_TocEntry> _toc = [];

  // Annotations
  final List<_Stroke> _strokes = [];
  final List<_Note> _notes = [];
  final List<_Bookmark> _bookmarks = [];
  final List<_OverlayImage> _images = [];
  _Tool _tool = _Tool.none;
  Color _inkColor = const Color(0xFF066CFF);
  double _inkSize = 6; // thickness 1-20 for pen/highlighter/shapes
  _Stroke? _liveStroke;
  // Live ink repaints only the stroke layer (via this notifier), never
  // the whole reader: setState per finger-move rebuilt the page image,
  // toolbar and list on every event and made writing lag badly.
  final ValueNotifier<_Stroke?> _liveStrokeNotifier =
      ValueNotifier<_Stroke?>(null);
  final ValueNotifier<int> _liveTick = ValueNotifier<int>(0);
  bool _exitingToReading = false;
  // One-screen read+edit: edit mode overlays ink/photos on the same
  // PdfViewer; it is NOT a different layout/renderer any more.
  bool _editMode = false;
  bool _structuralBusy = false;
  int _erasePage = 0;
  int? _inkPointer; // active drawing finger; others are ignored
  _OverlayImage? _selectedImage;
  _Stroke? _selectedStroke;
  _Note? _selectedNote;
  // Visual crop (drag handles on the page/photo itself, no sliders).
  bool _cropMode = false;
  _OverlayImage? _cropImage; // null = cropping the page
  Rect _cropRect = const Rect.fromLTRB(0, 0, 1, 1); // fractions
  bool _cropAll = false;
  Offset? _tapDownPos;
  // Whole-PDF undo/redo (pen, photo, crop, rotate, add page, notes...).
  final List<_Snapshot> _undoStack = [];
  final List<_Snapshot> _redoStack = [];
  _Snapshot? _lastSnap;
  DateTime _lastSnapAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _restoring = false;
  bool _keepUndoOnLoad = false;
  DateTime? _tapDownAt;
  bool _keepAspect = true; // photo resize keeps its shape
  double _imgStartW = 0, _imgStartH = 0, _imgStartX = 0, _imgStartY = 0;
  Offset _imgFocalStart = Offset.zero;
  bool _pageZoomed = false; // current page zoomed >1: PageView locked so pan works
  bool _listZoomed = false; // a scroll-list page is zoomed: list locked so pan works
  // Immersive reading (Google Drive style): toolbars hide in landscape,
  // tap the page to show them, tap again to hide. Always shown while a
  // drawing tool / selected photo needs its bar.
  bool _chromeVisible = true;
  bool? _wasLandscape;
  bool get _chromeShown =>
      _chromeVisible || _tool != _Tool.none || _selectedImage != null ||
      _selectedStroke != null || _selectedNote != null || _cropMode;
  bool get _isLandscape {
    final size = MediaQuery.of(context).size;
    return size.width > size.height;
  }
  // Page side inset in the scroll list: edge-to-edge in landscape so the
  // page fills the whole width, small margin in portrait.
  double get _pageInset => _isLandscape ? 0 : 8;

  void _toggleChrome() {
    if (_tool != _Tool.none || _selectedImage != null || _cropMode) return;
    setState(() => _chromeVisible = !_chromeVisible);
  }

  /// On rotation: landscape -> continuous scroll (page fills the width,
  /// readable like Google Drive) with tools hidden; portrait -> tools back.
  void _onOrientationChanged(bool landscape) {
    if (!mounted) return;
    setState(() {
      _chromeVisible = !landscape;
      if (landscape &&
          (_layout == _LayoutMode.single ||
              _layout == _LayoutMode.twoPage)) {
        _layout = _LayoutMode.smooth;
        _singleFromScroll = false;
        _pageZoomed = false;
      }
    });
    if (landscape && _pageCount > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            (_layout == _LayoutMode.continuous ||
                _layout == _LayoutMode.autoScroll)) {
          _jumpTo(_current, animate: false);
        }
      });
    }
  }

  // Search
  String _searchQuery = '';
  int _searchTotal = 0;

  // TTS
  final FlutterTts _tts = FlutterTts();
  final SmartTts _smartTts = SmartTts();
  bool? _ttsHindi; // null = auto language per word/segment
  double _ttsRate = 0.48;
  bool _ttsPlaying = false;
  bool _ttsStop = false;

  static const _palette = <Color>[
    Color(0xFF066CFF),
    Color(0xFFE63946),
    Color(0xFF00B4A2),
    Color(0xFF9B5DE5),
    Color(0xFFFF8A3D),
    Color(0xFFFFD60A),
    Color(0xFF2D2440),
    Color(0xFFF15BB5),
  ];

  String get _fileKey =>
      '${_name}_${_fileSize > 0 ? _fileSize : (_bytes?.length ?? 0)}'.replaceAll(RegExp(r'[^\w\-]'), '_');

  int get _pageCount => _pages.length;
  double get _progress =>
      _pageCount == 0 ? 0 : (_current + 1) / _pageCount;

  @override
  void initState() {
    super.initState();
    _name = widget.initialName ?? 'PDF Reader';
    _originalPath = widget.originalPath ?? widget.initialExternalUri;
    _externalUri = widget.initialExternalUri;
    _externalMime = widget.initialMime;
    _fileSize = widget.initialFileSize ?? 0;
    _scrollCtrl.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  /// Asli keep-screen-on: native FLAG_KEEP_SCREEN_ON. Reader khula
  /// ho aur setting ON ho tabhi screen jagi rahegi; reader band
  /// (dispose) hote hi flag hat jata hai, battery bachegi.
  Future<void> _applyKeepScreenOn(bool on) async {
    try {
      await const MethodChannel('pdf_tools_shubh/gallery')
          .invokeMethod('setKeepScreenOn', {'on': on});
    } catch (_) {}
  }

  Future<void> _setKeepScreenOn(bool v) async {
    setState(() => _keepScreenOn = v);
    await _applyKeepScreenOn(v);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('reader_keep_on', v);
    } catch (_) {}
  }

  @override
  void dispose() {
    _applyKeepScreenOn(false);
    _persistTimer?.cancel();
    _liveStrokeNotifier.dispose();
    _liveTick.dispose();
    _rasterCache.clear();
    _textCache.clear();
    _thumbs?.dispose();
    _autoTimer?.cancel();
    _eyeTimer?.cancel();
    _ttsStop = true;
    _smartTts.stop();
    _tts.stop();
    _pageCtrl.dispose();
    _pairCtrl.dispose();
    _scrollCtrl.dispose();
    _doc?.dispose();
    _pdfrxDoc?.dispose();
    final copyJob = _openCopyJob;
    if (copyJob != null) unawaited(Native.cancel(copyJob));
    super.dispose();
  }

  Future<void> _start() async {
    if (widget.initialExternalUri != null) {
      await _loadExternal(PdfInput(
        uri: widget.initialExternalUri,
        name: _name,
        size: widget.initialFileSize ?? -1,
        mime: widget.initialMime,
      ));
    } else if (widget.initialFilePath != null) {
      await _loadFile(
        widget.initialFilePath!,
        _name,
        size: widget.initialFileSize,
      );
    } else if (widget.initialBytes != null) {
      await _load(widget.initialBytes!, _name);
    } else {
      setState(() => _loading = false);
      await _pickPdf();
    }
  }

  Future<List<int>> _headerForPath(String? path) async {
    if (path == null || path.isEmpty) return const [];
    try {
      final chunks = await File(path).openRead(0, 8192).toList();
      return [for (final chunk in chunks) ...chunk];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _openPickedPayload(PickedDocument doc) async {
    final header = doc.hasBytes
        ? doc.bytes!.take(8192).toList()
        : await _headerForPath(doc.path);
    final route = documentOpenRoute(
      name: doc.name,
      size: doc.size,
      mime: doc.mime,
      header: header,
      hasBytes: doc.hasBytes,
      hasPath: doc.hasPath,
    );
    if (!mounted) return;
    switch (route) {
      case DocumentOpenRoute.pdfFile:
        _originalPath = doc.uri.isNotEmpty ? doc.uri : doc.path;
        await _loadFile(doc.path!, doc.name, size: doc.size);
      case DocumentOpenRoute.pdfBytes:
        _originalPath = doc.uri.isNotEmpty ? doc.uri : doc.path;
        await _load(doc.bytes!, doc.name);
      case DocumentOpenRoute.largeOfficeBlocked:
        await showLargeOfficeMessage(context, doc.name);
      case DocumentOpenRoute.officeBytes:
      case DocumentOpenRoute.officeFileSmall:
        final bytes = doc.bytes ?? await File(doc.path!).readAsBytes();
        if (!mounted) return;
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => OfficeReaderScreen(
              bytes: bytes,
              name: doc.name,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
    }
  }

  Future<void> _pickPdf() async {
    // Native SAF picker first: it returns a persistable content URI,
    // so this phone file appears in Recent and reopens from its real
    // location later. Large files return a streamed cache path.
    try {
      final picked = await pickDocumentNative();
      if (picked == null) return;
      if (picked.uri.startsWith('content://')) {
        await _loadExternal(PdfInput(
          uri: picked.uri,
          name: picked.name,
          size: picked.size,
          mime: picked.mime,
        ));
      } else {
        await _openPickedPayload(picked);
      }
      return;
    } on MissingPluginException {
      // Non-Android fallback below.
    } catch (e) {
      if (mounted) await showError(context, e);
      return;
    }
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Documents', extensions: [
          'pdf', 'ppt', 'pptx', 'doc', 'docx', 'xls', 'xlsx',
          'txt', 'md', 'csv', 'odt', 'ods', 'odp',
          'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp',
        ])
      ],
    );
    if (file == null) return;
    try {
      final size = await file.length();
      if (file.path.isNotEmpty) {
        await _openPickedPayload(PickedDocument(
          name: file.name,
          uri: '',
          path: file.path,
          size: size,
        ));
        return;
      }
      if (isLargeDocumentSize(size)) {
        if (mounted) await showLargeOfficeMessage(context, file.name);
        return;
      }
      final bytes = await file.readAsBytes();
      await _openPickedPayload(PickedDocument(
        name: file.name,
        uri: '',
        bytes: bytes,
        size: bytes.length,
      ));
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  void _finishLoad({
    required String name,
    required List<_PageRef> pages,
    required int fileSize,
    Uint8List? bytes,
    String? filePath,
    PdfDocument? doc,
    pdfrx.PdfDocument? pdfrxDoc,
    String? password,
  }) {
    _doc?.dispose();
    final oldPdfrx = _pdfrxDoc;
    if (oldPdfrx != null && !identical(oldPdfrx, pdfrxDoc)) {
      unawaited(oldPdfrx.dispose());
    }
    _autoTimer?.cancel();
    _autoTimer = null;
    _thumbs?.dispose();
    _thumbs = pdfrxDoc != null
        ? PdfThumbnailService.document(
            pdfrxDoc,
            sourceName: 'doc:thumbs-$name-$fileSize',
            fileSize: fileSize,
            password: password,
            lowMemory: isLargeDocumentSize(fileSize) || password != null,
          )
        : filePath != null
            ? PdfThumbnailService.file(
                filePath,
                sourceName: 'file:thumbs-$name-$fileSize',
                fileSize: fileSize,
                password: password,
                lowMemory: isLargeDocumentSize(fileSize) || password != null,
              )
            : PdfThumbnailService(
                bytes!,
                sourceName: 'memory:thumbs-$name-${bytes.length}',
                password: password,
                lowMemory: password != null,
              );
    _afterFirstPageStarted = false;
    setState(() {
      _bytes = bytes;
      _filePath = filePath;
      _fileSize = fileSize;
      _largeMode = isLargeDocumentSize(fileSize);
      _name = name;
      _doc = doc;
      _pdfrxDoc = pdfrxDoc;
      _pages = pages;
      _passwordUsed = password;
      _current = (widget.initialPage ?? 0)
          .clamp(0, pages.isEmpty ? 0 : pages.length - 1);
      _splitA = 0;
      _splitB = pages.length > 1 ? 1 : 0;
      _edited = false;
      _editMode = false;
      _tool = _Tool.none;
      _layout = _LayoutMode.smooth;
      _singleFromScroll = false;
      _autoPlaying = false;
      _pageZoomed = false;
      _selectedImage = null;
      _strokes.clear();
      _notes.clear();
      _bookmarks.clear();
      _images.clear();
      _rasterCache.clear();
      _textCache.clear();
      _toc = [];
      _searchQuery = '';
      _searchTotal = 0;
      _loading = false;
      _openProgress = null;
    });
    if (_keepUndoOnLoad) {
      _keepUndoOnLoad = false;
    } else {
      _undoStack.clear();
      _redoStack.clear();
    }
    _lastSnap = _captureSnap();
    _lastSnapAt = DateTime.now();
    if (mounted) {
      showActionFeedback(context, FeedbackKind.open,
          message: '${_pages.length} pages', big: false);
      if (_current > 0) _jumpTo(_current, animate: false);
    }
    // If viewer-ready callback is missed (non-smooth layout), still
    // start deferred work shortly after first paint.
    Future<void>.delayed(const Duration(milliseconds: 1200), () {
      if (mounted && _name == name && _fileSize == fileSize) {
        _afterFirstPage(name, fileSize, bytes, filePath);
      }
    });
  }

  void _onViewerReady() {
    _afterFirstPage(_name, _fileSize, _bytes, _filePath);
  }

  /// Everything that used to delay opening runs here, after the
  /// first page is already on screen.
  void _afterFirstPage(
      String name, int fileSize, Uint8List? bytes, String? filePath) {
    if (_afterFirstPageStarted || !mounted) return;
    _afterFirstPageStarted = true;
    Future<void>.delayed(const Duration(milliseconds: 600), () async {
      if (!mounted || _name != name || _fileSize != fileSize) return;
      unawaited(_readTocAsync());
      await _restoreState();
      if (!mounted) return;
      if (bytes != null && !isLargeDocumentSize(bytes.length)) {
        await ResumeStore.remember(name, bytes, page: _current);
      } else {
        await ResumeStore.rememberMetadata(
          name,
          path: filePath,
          uri: _externalUri ?? _originalPath,
          size: fileSize,
          page: _current,
        );
      }
      await _rememberExternalAfterFirstPage(name, fileSize);
      await _prepareWorkingCopyAfterFirstPage(name, fileSize);
      unawaited(_prefetchPageText(_current));
    });
  }

  Future<void> _rememberExternalAfterFirstPage(
      String name, int fileSize) async {
    final uri = _externalUri;
    if (uri == null || !uri.startsWith('content://')) return;
    try {
      final persisted = await Native.persist(uri);
      if (persisted) {
        await Library.rememberExternal(name, uri, fileSize, null,
            cachePath: _filePath);
        return;
      }
      // Temporary WhatsApp grant: private cache copy in background so
      // Recent/Resume still work after the grant expires.
      var path = _filePath;
      if (path == null) {
        final job = Native.newJob();
        path = await Native.copyToCache(
          PdfInput(uri: uri, name: name, size: fileSize, mime: _externalMime),
          job: job,
        );
        if (mounted && _filePath == null) {
          setState(() => _filePath = path);
        }
      }
      await Library.rememberExternal(name, uri, fileSize, null,
          cachePath: path);
      await ResumeStore.rememberMetadata(
        name,
        path: path,
        uri: uri,
        size: fileSize,
        page: _current,
      );
    } catch (_) {
      // Reading already works; Recent is best-effort background work.
    }
  }

  /// Small external PDFs get their working bytes after first page so
  /// edit/save tools keep working without delaying open. Large or
  /// locked files stay memory-safe and never load whole bytes.
  Future<void> _prepareWorkingCopyAfterFirstPage(
      String name, int fileSize) async {
    if (!mounted || _bytes != null || _largeMode || _lockedMode) return;
    if (fileSize <= 0 || isLargeDocumentSize(fileSize)) return;
    try {
      var path = _filePath;
      final uri = _externalUri;
      if (path == null && uri != null && uri.startsWith('content://')) {
        final job = Native.newJob();
        path = await Native.copyToCache(
          PdfInput(uri: uri, name: name, size: fileSize, mime: _externalMime),
          job: job,
        );
      }
      if (path == null || !mounted || _name != name) return;
      final bytes = await File(path).readAsBytes();
      if (!mounted || _name != name || bytes.isEmpty) return;
      setState(() {
        _bytes = bytes;
        _filePath ??= path;
      });
      _lastSnap = _captureSnap();
    } catch (_) {}
  }

  Future<String?> Function() _passwordProvider(
      PasswordPromptState prompt, String? knownPassword) {
    var suppliedKnown = false;
    return () async {
      if (knownPassword != null && !suppliedKnown) {
        suppliedKnown = true;
        prompt.recordEntered(knownPassword);
        return knownPassword;
      }
      if (!mounted) {
        prompt.recordCancelled();
        return null;
      }
      final entered = await _askPassword(wrong: prompt.nextPromptIsWrong);
      if (entered == null) {
        prompt.recordCancelled();
        return null;
      }
      prompt.recordEntered(entered);
      return entered;
    };
  }

  List<_PageRef> _pagesFromPdfrx(pdfrx.PdfDocument doc) => [
        for (var i = 0; i < doc.pages.length; i++)
          _PageRef(
            orig: i,
            size: Size(doc.pages[i].width, doc.pages[i].height),
          ),
      ];

  /// One-document file open: the same pdfrx document goes straight
  /// to the viewer. No probe/dispose/reopen, no Syncfusion pre-parse.
  Future<void> _loadFile(
    String path,
    String name, {
    int? size,
    String? knownPassword,
  }) async {
    if (mounted) {
      setState(() {
        _loading = true;
        _openStatus = 'Opening…';
        _openProgress = null;
      });
    }
    final prompt = PasswordPromptState();
    try {
      final fileSize = size != null && size > 0 ? size : await File(path).length();
      if (fileSize <= 0) throw 'This PDF file is empty.';
      await pdfrx.pdfrxFlutterInitialize();
      final doc = await pdfrx.PdfDocument.openFile(
        path,
        useProgressiveLoading: true,
        passwordProvider: _passwordProvider(prompt, knownPassword),
      );
      if (!mounted) {
        await doc.dispose();
        return;
      }
      final pages = _pagesFromPdfrx(doc);
      if (pages.isEmpty) {
        await doc.dispose();
        throw 'This PDF has no pages.';
      }
      _finishLoad(
        name: name,
        pages: pages,
        fileSize: fileSize,
        filePath: path,
        pdfrxDoc: doc,
        password: prompt.acceptedPassword,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      if (prompt.cancelled) {
        if (!_hasDocument) _toast(context, 'No PDF opened');
        return;
      }
      await showError(context, e);
    }
  }

  /// External URI open: reader is already visible. PDF opens by fd
  /// with random-access reads; only non-seekable providers fall back
  /// to a progress copy. Office/image files copy with progress, then
  /// route to the office reader.
  Future<void> _loadExternal(PdfInput input) async {
    final uri = input.uri;
    if (uri == null || uri.isEmpty) return;
    _externalUri = uri;
    _externalMime = input.mime;
    _originalPath = uri;
    if (mounted) {
      setState(() {
        _loading = true;
        _name = input.name;
        if (input.size > 0) _fileSize = input.size;
        _openStatus = 'Opening…';
        _openProgress = null;
      });
    }
    // Metadata in parallel; never blocks fd open / password dialog.
    unawaited(() async {
      try {
        final described = await Native.describe(uri);
        if (!mounted || described == null || _externalUri != uri) return;
        setState(() {
          if (described.name.isNotEmpty) _name = described.name;
          if (described.size > 0) _fileSize = described.size;
          _externalMime ??= described.mime;
        });
      } catch (_) {}
    }());

    final lowerName = input.name.toLowerCase();
    final mime = input.mime?.toLowerCase() ?? '';
    final looksPdf = mime == 'application/pdf' || lowerName.endsWith('.pdf');
    final looksOffice = !looksPdf &&
        (mime.isNotEmpty || lowerName.contains('.'));
    if (looksOffice && !looksPdf) {
      await _loadExternalNonPdf(input);
      return;
    }

    final prompt = PasswordPromptState();
    FdSource? source;
    try {
      await pdfrx.pdfrxFlutterInitialize();
      source = await Native.openFd(uri);
      if (source != null) {
        try {
          final doc = await pdfrx.PdfDocument.openCustom(
            read: source.read,
            fileSize: source.size,
            sourceName:
                'fd:${DateTime.now().microsecondsSinceEpoch}:${identityHashCode(source)}',
            passwordProvider: _passwordProvider(prompt, null),
            useProgressiveLoading: true,
            onDispose: source.close,
          );
          source = null; // document owns the fd now
          if (!mounted) {
            await doc.dispose();
            return;
          }
          final pages = _pagesFromPdfrx(doc);
          if (pages.isEmpty) {
            await doc.dispose();
            throw 'This PDF has no pages.';
          }
          _finishLoad(
            name: _name,
            pages: pages,
            fileSize: doc.fileSize > 0 ? doc.fileSize : _fileSize,
            pdfrxDoc: doc,
            password: prompt.acceptedPassword,
          );
          return;
        } on pdfrx.PdfPasswordException {
          source?.close();
          source = null;
          rethrow;
        } catch (e) {
          if (prompt.cancelled) rethrow;
          source?.close();
          source = null;
          // Direct random access failed: progress-copy fallback below.
        }
      }
      await _copyExternalThenLoad(input, prompt);
    } catch (e) {
      source?.close();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _openProgress = null;
      });
      if (prompt.cancelled) {
        if (!_hasDocument) _toast(context, 'No PDF opened');
        return;
      }
      final fallback = widget.fallbackFilePath;
      if (fallback != null && fallback.isNotEmpty) {
        await _loadFile(fallback, _name,
            size: _fileSize > 0 ? _fileSize : null);
        return;
      }
      await showError(context, e);
    }
  }

  Future<void> _copyExternalThenLoad(
      PdfInput input, PasswordPromptState prompt) async {
    if (!mounted) return;
    final job = _openCopyJob = Native.newJob();
    setState(() {
      _loading = true;
      _openStatus = 'Downloading from source app…';
      _openProgress = -1;
    });
    try {
      final path = await Native.copyToCache(
        input,
        job: job,
        onProgress: (v) {
          if (mounted) {
            setState(() {
              _openProgress = v;
              _openStatus = v < 0
                  ? 'Downloading from source app…'
                  : 'Downloading ${(v * 100).round()}%';
            });
          }
        },
      );
      _openCopyJob = null;
      if (!mounted) return;
      setState(() => _openProgress = null);
      await _loadFile(path, _name,
          size: input.size > 0 ? input.size : null);
    } finally {
      if (_openCopyJob == job) _openCopyJob = null;
    }
  }

  Future<void> _loadExternalNonPdf(PdfInput input) async {
    final job = _openCopyJob = Native.newJob();
    if (mounted) {
      setState(() {
        _loading = true;
        _openStatus = 'Downloading from source app…';
        _openProgress = -1;
      });
    }
    try {
      final path = await Native.copyToCache(
        input,
        job: job,
        onProgress: (v) {
          if (mounted) {
            setState(() {
              _openProgress = v;
              _openStatus = v < 0
                  ? 'Downloading from source app…'
                  : 'Downloading ${(v * 100).round()}%';
            });
          }
        },
      );
      _openCopyJob = null;
      if (!mounted) return;
      final size = await File(path).length();
      final header = await _headerForPath(path);
      final route = documentOpenRoute(
        name: _name,
        size: size,
        mime: _externalMime,
        header: header,
        hasBytes: false,
        hasPath: true,
      );
      if (!mounted) return;
      switch (route) {
        case DocumentOpenRoute.pdfFile:
          await _loadFile(path, _name, size: size);
        case DocumentOpenRoute.largeOfficeBlocked:
          setState(() {
            _loading = false;
            _openProgress = null;
          });
          await showLargeOfficeMessage(context, _name);
        case DocumentOpenRoute.pdfBytes:
        case DocumentOpenRoute.officeBytes:
        case DocumentOpenRoute.officeFileSmall:
          final bytes = await File(path).readAsBytes();
          if (!mounted) return;
          setState(() {
            _loading = false;
            _openProgress = null;
          });
          await Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => OfficeReaderScreen(
                bytes: bytes,
                name: _name,
                originalPath: _externalUri,
              ),
            ),
          );
      }
      unawaited(_rememberExternalAfterFirstPage(_name, size));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _openProgress = null;
      });
      await showError(context, e);
    } finally {
      if (_openCopyJob == job) _openCopyJob = null;
    }
  }

  /// Opens [bytes] through pdfrx first (password dialog + first page
  /// fast). Syncfusion is no longer parsed before the viewer; text,
  /// outline and info use pdfrx fallbacks / lazy extraction.
  Future<void> _load(Uint8List bytes, String name) async {
    if (isLargeDocumentSize(bytes.length)) {
      try {
        final dir = await getTemporaryDirectory();
        final cacheDir = Directory('${dir.path}/large_docs');
        await cacheDir.create(recursive: true);
        final safe = name.replaceAll(RegExp(r'[^\w.\-]'), '_');
        final file = File(
            '${cacheDir.path}/bytes-${bytes.length}-${identityHashCode(bytes)}-$safe');
        if (!await file.exists() || await file.length() != bytes.length) {
          await file.writeAsBytes(bytes, flush: true);
        }
        await _loadFile(file.path, name, size: bytes.length);
      } catch (e) {
        if (mounted) {
          setState(() => _loading = false);
          await showError(context, e);
        }
      }
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _openStatus = 'Opening…';
        _openProgress = null;
      });
    }
    final prompt = PasswordPromptState();
    try {
      await pdfrx.pdfrxFlutterInitialize();
      final doc = await pdfrx.PdfDocument.openData(
        bytes,
        sourceName: 'memory:$name-${bytes.length}-${identityHashCode(bytes)}',
        passwordProvider: _passwordProvider(prompt, null),
        useProgressiveLoading: true,
      );
      if (!mounted) {
        await doc.dispose();
        return;
      }
      final pages = _pagesFromPdfrx(doc);
      if (pages.isEmpty) {
        await doc.dispose();
        throw 'This PDF has no pages.';
      }
      _finishLoad(
        name: name,
        pages: pages,
        fileSize: bytes.length,
        bytes: bytes,
        pdfrxDoc: doc,
        password: prompt.acceptedPassword,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      if (prompt.cancelled) {
        if (!_hasDocument) _toast(context, 'No PDF opened');
        return;
      }
      await showError(context, e);
    }
  }

  Future<String?> _askPassword({required bool wrong, Object? error}) {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Row(children: [
          Icon(Icons.lock, color: Color(0xFFF15BB5)),
          SizedBox(width: 8),
          Text('Password needed'),
        ]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(wrong
                ? 'That password did not work. Please try again.'
                : 'This PDF is password protected. Enter its password to read it.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                  hintText: 'PDF password', prefixIcon: Icon(Icons.key)),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(110, 48)),
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Unlock'),
          ),
        ],
      ),
    );
  }

  /// Clear English stop for actions that would need whole-file
  /// bytes, a decrypted copy, or Printing.raster on an encrypted
  /// document. Returns true when the action must not run.
  bool _guardMemorySafe(
    String action, {
    bool allowLockedText = false,
  }) {
    final preparing = _hasDocument && _bytes == null && !allowLockedText;
    final blocked = _largeMode || (_lockedMode && !allowLockedText) || preparing;
    if (!blocked) return false;
    if (mounted) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Text(_largeMode
              ? 'Large PDF mode'
              : _lockedMode
                  ? 'Locked PDF mode'
                  : 'Preparing PDF'),
          content: Text(
            preparing && !_largeMode && !_lockedMode
                ? 'The PDF is open. Its editing copy is still preparing in the background, so $action will be ready in a moment.'
                : memorySafeActionMessage(
                    action: action,
                    large: _largeMode,
                    locked: _lockedMode,
                  ),
            style: const TextStyle(height: 1.45),
          ),
          actions: [
            FilledButton(
              style:
                  FilledButton.styleFrom(minimumSize: const Size(90, 48)),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
    return true;
  }

  // ----- persistence: last position, annotations, bookmarks, settings -----

  Future<void> _restoreState() async {
    try {
      final p = await SharedPreferences.getInstance();
      _keepScreenOn = p.getBool('reader_keep_on') ?? false;
      if (_keepScreenOn) _applyKeepScreenOn(true);
      _brightness = p.getDouble('reader_brightness') ?? 1.0;
      _filter = p.getString('reader_filter') ?? 'Normal';
      _contrast = p.getDouble('reader_contrast') ?? 1;
      _saturation = p.getDouble('reader_saturation') ?? 1;
      _warmth = p.getDouble('reader_warmth') ?? 0;
      _focusRuler = p.getBool('reader_focus') ?? false;
      _guideLine = p.getBool('reader_guide') ?? false;
      _tapZones = p.getBool('reader_tapzones') ?? false;
      _autoSpeed = p.getDouble('reader_autospeed') ?? 40;
      final pos =
          widget.initialPage ?? p.getInt('reader_pos_$_fileKey') ?? 0;
      final raw = p.getString('reader_ann_$_fileKey');
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        _strokes.addAll(((j['strokes'] as List?) ?? [])
            .map((e) => _Stroke.fromJson(Map<String, dynamic>.from(e))));
        _notes.addAll(((j['notes'] as List?) ?? [])
            .map((e) => _Note.fromJson(Map<String, dynamic>.from(e))));
        _bookmarks.addAll(((j['bookmarks'] as List?) ?? [])
            .map((e) => _Bookmark.fromJson(Map<String, dynamic>.from(e))));
        final rotations = (j['rotations'] as Map?) ?? {};
        rotations.forEach((k, v) {
          final i = int.tryParse('$k');
          if (i != null && i >= 0 && i < _pages.length) {
            _pages[i].rotation = ((v as num?)?.toInt() ?? 0) % 360;
            if (_pages[i].rotation != 0) _edited = true;
          }
        });
      }
      if (mounted) {
        setState(() {
          if (pos > 0 && pos < _pageCount) _current = pos;
        });
        if (_current > 0) {
          _toast(context, 'Resumed at page ${_current + 1}');
        }
      }
    } catch (_) {}
  }

  Future<void> _persistAnnotations() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        'reader_ann_$_fileKey',
        jsonEncode({
          'strokes': _strokes.map((s) => s.toJson()).toList(),
          'notes': _notes.map((n) => n.toJson()).toList(),
          'bookmarks': _bookmarks.map((b) => b.toJson()).toList(),
          // Extra quarter-turns per page, so rotation survives reopen
          // even before the user saves the PDF itself.
          'rotations': {
            for (var i = 0; i < _pages.length; i++)
              if (_pages[i].rotation % 360 != 0)
                '$i': _pages[i].rotation % 360,
          },
        }),
      );
    } catch (_) {}
  }

  void _persistPosition() {
    // Debounced: scrolling fires this per page; writing prefs every
    // time janked the scroll. Save once the page settles.
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 700), () async {
      ResumeStore.updatePage(_name, _current);
      try {
        final p = await SharedPreferences.getInstance();
        await p.setInt('reader_pos_$_fileKey', _current);
      } catch (_) {}
    });
  }

  _Snapshot _captureSnap() => _Snapshot(
        _bytes,
        _pages.map((r) => _PageRef(orig: r.orig, photo: r.photo, size: r.size)
          ..rotation = r.rotation
          ..cropL = r.cropL ..cropT = r.cropT
          ..cropR = r.cropR ..cropB = r.cropB).toList(),
        _strokes.map((e) => _Stroke(e.page, e.tool, e.color, e.width,
            List.of(e.pts))..locked = e.locked).toList(),
        _notes.map((n) => _Note(n.page, n.x, n.y, n.text)
          ..locked = n.locked).toList(),
        _bookmarks.map((b) => _Bookmark(b.page, b.tag, b.note)).toList(),
        _images.map((im) => _OverlayImage(im.page, im.bytes)
          ..x = im.x ..y = im.y ..w = im.w ..h = im.h
          ..rotation = im.rotation ..locked = im.locked
          ..cropL = im.cropL ..cropT = im.cropT
          ..cropR = im.cropR ..cropB = im.cropB).toList(),
        _current,
        _edited,
      );

  /// Call BEFORE a discrete edit (crop/rotate/add page/photo/stroke):
  /// current state becomes one undo step.
  void _forceUndoPoint() {
    if (_restoring || !_hasDocument) return;
    _undoStack.add(_captureSnap());
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
    _lastSnap = _captureSnap();
    _lastSnapAt = DateTime.now();
  }

  void _restoreSnap(_Snapshot snap) {
    _restoring = true;
    try {
      PdfDocument? doc;
      if (snap.bytes != null) {
        try { doc = PdfDocument(inputBytes: snap.bytes!); } catch (_) {}
      }
      if (snap.bytes != null && !identical(snap.bytes, _bytes)) {
        _thumbs?.dispose();
        _thumbs = PdfThumbnailService(snap.bytes!,
            sourceName: 'memory:thumbs-$_name-${snap.bytes!.length}',
            password: _passwordUsed,
            lowMemory: _lockedMode);
      }
      setState(() {
        if (doc != null) { _doc?.dispose(); _doc = doc; }
        if (snap.bytes != null) _bytes = snap.bytes;
        _pages = snap.pages;
        _strokes..clear()..addAll(snap.strokes);
        _notes..clear()..addAll(snap.notes);
        _bookmarks..clear()..addAll(snap.bookmarks);
        _images..clear()..addAll(snap.images);
        _current = snap.current.clamp(0, math.max(0, _pages.length - 1));
        _edited = true;
        _clearSelection();
        _cropMode = false;
        _cropImage = null;
        _tool = _Tool.none;
        _rasterCache.clear();
        _textCache.clear();
        _loading = false;
      });
      _readToc();
      _lastSnap = _captureSnap();
      _lastSnapAt = DateTime.now();
      _persistAnnotations();
      _persistPosition();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _smoothKey.currentState?.goToPage(_current);
      });
    } finally {
      _restoring = false;
    }
  }

  void _undo() {
    if (_undoStack.isEmpty || _structuralBusy) return;
    _redoStack.add(_captureSnap());
    _restoreSnap(_undoStack.removeLast());
    showActionFeedback(context, FeedbackKind.edit,
        message: 'Undo', big: false);
  }

  void _redo() {
    if (_redoStack.isEmpty || _structuralBusy) return;
    _undoStack.add(_captureSnap());
    _restoreSnap(_redoStack.removeLast());
    showActionFeedback(context, FeedbackKind.edit,
        message: 'Redo', big: false);
  }

  void _markEdited() {
    if (!_restoring && _hasDocument) {
      // Continuous edits (dragging) coalesce into one undo step:
      // push the pre-edit snapshot at most once per 700ms burst.
      final now = DateTime.now();
      if (_lastSnap != null &&
          now.difference(_lastSnapAt).inMilliseconds > 700) {
        _undoStack.add(_lastSnap!);
        if (_undoStack.length > 40) _undoStack.removeAt(0);
        _redoStack.clear();
      }
      _lastSnap = _captureSnap();
      _lastSnapAt = now;
    }
    if (!_edited && mounted) setState(() => _edited = true);
  }

  // ----- table of contents (PDF bookmarks, read defensively) -----

  void _readToc() {
    unawaited(_readTocAsync());
  }

  Future<void> _readTocAsync() async {
    final out = <_TocEntry>[];
    final pdfrxDoc = _pdfrxDoc;
    if (pdfrxDoc != null) {
      try {
        final dynamic outline = await pdfrxDoc.loadOutline();
        void walk(dynamic nodes, int level) {
          for (final dynamic node in nodes as Iterable) {
            final title = cleanExtractedText('${node.title ?? ''}');
            var page = -1;
            try {
              final dynamic dest = node.dest;
              final dynamic pageNumber = dest?.pageNumber;
              if (pageNumber is int) page = pageNumber - 1;
            } catch (_) {}
            if (title.isNotEmpty) out.add(_TocEntry(title, page, level));
            try {
              final dynamic children = node.children;
              if (children != null) walk(children, level + 1);
            } catch (_) {}
          }
        }
        walk(outline, 0);
      } catch (_) {
        out.clear();
      }
    }
    if (out.isEmpty && _doc != null) {
      try {
        final dynamic bookmarks = _doc!.bookmarks;
        void walk(dynamic col, int level) {
          final int count = col.count as int;
          for (var i = 0; i < count; i++) {
            final dynamic bm = col[i];
            var page = -1;
            try {
              final dynamic destPage = bm.destination?.page;
              if (destPage != null) {
                for (var p = 0; p < _doc!.pages.count; p++) {
                  if (identical(_doc!.pages[p], destPage)) {
                    page = p;
                    break;
                  }
                }
              }
            } catch (_) {}
            final title = cleanExtractedText('${bm.title ?? ''}');
            if (title.isNotEmpty) out.add(_TocEntry(title, page, level));
            try {
              if ((bm.count as int) > 0) walk(bm, level + 1);
            } catch (_) {}
          }
        }
        walk(bookmarks, 0);
      } catch (_) {
        out.clear();
      }
    }
    if (mounted) setState(() => _toc = out);
  }

  // ----- text extraction (lazy, per original page) -----

  String _pageText(int shownPage) {
    if (shownPage < 0 || shownPage >= _pageCount) return '';
    final orig = _pages[shownPage].orig;
    if (orig == null) return '';
    final cached = _textCache.remove(orig);
    if (cached != null) {
      _textCache[orig] = cached;
      return cached;
    }
    if (_doc == null) return '';
    var text = '';
    try {
      text = PdfTextExtractor(_doc!)
          .extractText(startPageIndex: orig, endPageIndex: orig);
    } catch (_) {}
    text = cleanExtractedText(text);
    while (_textCache.length >= 90) {
      _textCache.remove(_textCache.keys.first);
    }
    _textCache[orig] = text;
    return text;
  }

  Future<String> _ensurePageText(int shownPage) async {
    final cached = _pageText(shownPage);
    if (cached.isNotEmpty || _doc != null) return cached;
    if (shownPage < 0 || shownPage >= _pageCount) return '';
    final orig = _pages[shownPage].orig;
    final doc = _pdfrxDoc;
    if (orig == null || doc == null || orig >= doc.pages.length) return '';
    try {
      final dynamic pageText = await doc.pages[orig].loadText();
      final text = cleanExtractedText('${pageText.fullText ?? ''}');
      while (_textCache.length >= 90) {
        _textCache.remove(_textCache.keys.first);
      }
      _textCache[orig] = text;
      return text;
    } catch (_) {
      return '';
    }
  }

  Future<void> _prefetchPageText(int center) async {
    for (final page in [center, center + 1, center - 1]) {
      if (!mounted) return;
      await _ensurePageText(page);
    }
  }

  Future<String> _allText({int maxChars = 60000}) async {
    final buf = StringBuffer();
    for (var i = 0; i < _pageCount && buf.length < maxChars; i++) {
      final t = (await _ensurePageText(i)).trim();
      if (t.isNotEmpty) buf.writeln(t);
      if (i % 8 == 7) await Future<void>.delayed(Duration.zero);
    }
    final s = buf.toString();
    return safeTruncate(s, maxChars);
  }

  // ----- raster rendering (lazy + cached) -----

  Future<Uint8List?> _raster(int orig, double dpi) {
    if (_memorySafeMode || _bytes == null) {
      return Future<Uint8List?>.value(null);
    }
    dpi = dpi.clamp(36, 240); // 320 DPI bitmaps were ~38 MB decoded: OOM
    final key = '${orig}_${dpi.round()}';
    final hit = _rasterCache.remove(key);
    if (hit != null) {
      _rasterCache[key] = hit; // LRU touch
      return hit;
    }
    while (_rasterCache.length >= 14) {
      _rasterCache.remove(_rasterCache.keys.first);
    }
    final fut = () async {
      // Serialize native renders (max 2): unbounded parallel renders
      // during fast scroll caused lag and the app being killed.
      while (_rasterRunning >= 2) {
        final c = Completer<void>();
        _rasterWaiters.add(c);
        await c.future;
      }
      _rasterRunning++;
      try {
        final bytes = _bytes;
        if (bytes == null) throw StateError('no document bytes');
        // Timeout so a stuck native render can never deadlock the
        // queue (which would freeze every later page forever).
        await for (final page in Printing.raster(bytes,
                pages: [orig], dpi: dpi)
            .timeout(const Duration(seconds: 30))) {
          return await page
              .toPng()
              .timeout(const Duration(seconds: 30));
        }
      } catch (_) {
      } finally {
        _rasterRunning--;
        if (_rasterWaiters.isNotEmpty) {
          _rasterWaiters.removeAt(0).complete();
        }
      }
      _rasterCache.remove(key); // do not cache failures
      return null;
    }();
    _rasterCache[key] = fut;
    return fut;
  }

  int _prefetchGen = 0;

  /// Idle prefetch: render the next pages before the user reaches them,
  /// so scrolling never waits on a render. Only runs when the render
  /// queue is idle, so visible pages always win.
  void _prefetchAround(int page) {
    if (_memorySafeMode) return;
    final gen = ++_prefetchGen;
    Future<void>.delayed(const Duration(milliseconds: 300), () async {
      for (final d in [1, 2, -1]) {
        if (!mounted || gen != _prefetchGen) return;
        final i = page + d;
        if (i < 0 || i >= _pageCount) continue;
        final ref = _pages[i];
        if (ref.orig == null) continue;
        // Wait for an idle moment; never compete with visible renders.
        var tries = 0;
        while (_rasterRunning > 0 && tries++ < 40) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          if (!mounted || gen != _prefetchGen) return;
        }
        if (_rasterRunning > 0) return;
        await _raster(ref.orig!, 72); // low-res only; sharp on arrival
      }
    });
  }

  // ----- navigation -----

  double _pageHeightAt(int i, double width) {
    final r = _pages[i];
    final s = r.croppedSize;
    final rotated = r.rotation % 180 != 0;
    final aspect = rotated ? s.height / s.width : s.width / s.height;
    return width / aspect;
  }

  double _offsetForPage(int page, double width) {
    var y = _isLandscape ? 0.0 : 12.0;
    for (var i = 0; i < page && i < _pageCount; i++) {
      y += _pageHeightAt(i, width - _pageInset * 2) + 44; // page + separator
    }
    return y;
  }

  void _onScroll() {
    if (_layout != _LayoutMode.continuous &&
        _layout != _LayoutMode.autoScroll) {
      return;
    }
    if (!_scrollCtrl.hasClients || _pageCount == 0) return;
    final width = MediaQuery.of(context).size.width;
    if (_cumWidth != width || _cumCount != _pageCount) {
      _cumWidth = width;
      _cumCount = _pageCount;
      final cum = <double>[];
      var y = _isLandscape ? 0.0 : 12.0;
      for (var i = 0; i < _pageCount; i++) {
        y += _pageHeightAt(i, width - _pageInset * 2) + 44;
        cum.add(y);
      }
      _cumHeights = cum;
    }
    final offset = _scrollCtrl.offset + 120;
    var lo = 0, hi = _cumHeights.length - 1, page = hi;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (offset < _cumHeights[mid]) {
        page = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }
    if (page != _current && mounted) {
      setState(() => _current = page);
      _persistPosition();
      _prefetchAround(page);
    }
  }

  void _jumpTo(int page, {bool animate = true}) {
    if (_pageCount == 0) return;
    final target = page.clamp(0, _pageCount - 1);
    setState(() => _current = target);
    _persistPosition();
    switch (_layout) {
      case _LayoutMode.smooth:
        _smoothKey.currentState?.goToPage(target);
        break;
      case _LayoutMode.single:
        if (_pageCtrl.hasClients) {
          animate
              ? _pageCtrl.animateToPage(target,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOut)
              : _pageCtrl.jumpToPage(target);
        }
        break;
      case _LayoutMode.twoPage:
        if (_pairCtrl.hasClients) {
          final pair = target ~/ 2;
          animate
              ? _pairCtrl.animateToPage(pair,
                  duration: const Duration(milliseconds: 320),
                  curve: Curves.easeOut)
              : _pairCtrl.jumpToPage(pair);
        }
        break;
      case _LayoutMode.continuous:
      case _LayoutMode.autoScroll:
        if (_scrollCtrl.hasClients) {
          final width = MediaQuery.of(context).size.width;
          final y = _offsetForPage(target, width);
          animate
              ? _scrollCtrl.animateTo(y,
                  duration: const Duration(milliseconds: 380),
                  curve: Curves.easeOut)
              : _scrollCtrl.jumpTo(y);
        }
        break;
      case _LayoutMode.reflow:
      case _LayoutMode.split:
        break; // _current already updated; split pickers are manual
    }
  }

  Future<void> _pageJumpDialog() async {
    final ctrl = TextEditingController(text: '${_current + 1}');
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
              hintText: 'Page number (1 – $_pageCount)',
              prefixIcon: const Icon(Icons.numbers)),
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
      _jumpTo(value - 1);
      if (mounted) {
        showActionFeedback(context, FeedbackKind.page,
            message: 'Page ${value.clamp(1, _pageCount)}', big: false);
      }
    }
  }

  // ----- colour modes -----

  ColorFilter get _colorFilter {
    switch (_viewMode) {
      case _ViewMode.normal:
        return const ColorFilter.matrix(
            [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0]);
      case _ViewMode.dark:
        // Soft dark: dimmed, slightly warm, never pure black.
        return const ColorFilter.matrix([
          0.62, 0.08, 0.02, 0, 18,
          0.04, 0.60, 0.04, 0, 16,
          0.02, 0.06, 0.66, 0, 30,
          0, 0, 0, 1, 0,
        ]);
      case _ViewMode.sepia:
        return const ColorFilter.matrix([
          0.393, 0.769, 0.189, 0, 0,
          0.349, 0.686, 0.168, 0, 0,
          0.272, 0.534, 0.131, 0, 0,
          0, 0, 0, 1, 0,
        ]);
      case _ViewMode.night:
        // Night invert: white paper becomes dark, text becomes light.
        return const ColorFilter.matrix([
          -0.92, 0, 0, 0, 235,
          0, -0.92, 0, 0, 235,
          0, 0, -0.88, 0, 245,
          0, 0, 0, 1, 0,
        ]);
    }
  }

  Color get _readerBg => switch (_viewMode) {
        _ViewMode.normal => Colors.transparent,
        _ViewMode.dark => const Color(0xFF2A2438),
        _ViewMode.sepia => const Color(0xFFF3E5C8),
        _ViewMode.night => const Color(0xFF17131F),
      };

  // ----- one page (image + annotations + overlay images) -----

  Widget _pageImage(_PageRef ref,
      {required bool thumb, double dpi = 110, bool applyFilter = true}) {
    Widget inner;
    if (ref.photo != null) {
      inner = Image.memory(ref.photo!,
          fit: BoxFit.contain, cacheWidth: thumb ? 240 : 1400);
    } else if (ref.isBlank) {
      // Truly blank white page: nothing written on it, ever.
      inner = Container(color: Colors.white);
    } else {
      inner = _RasterImage(
          future: _raster(ref.orig!, thumb ? 48 : dpi),
          // Low-res placeholder: shows instantly (usually prefetched /
          // cached) while the sharp render finishes, then swaps in.
          placeholderFuture: thumb ? null : _raster(ref.orig!, 36),
          decodeWidth: thumb
              ? 240
              : (MediaQuery.of(context).size.width *
                      MediaQuery.of(context).devicePixelRatio *
                      (dpi / 140))
                  .round()
                  .clamp(600, 1400));
    }
    return applyFilter
        ? ColorFiltered(colorFilter: _colorFilter, child: inner)
        : inner;
  }

  /// Full page stack at its natural aspect ratio, with crop applied as a
  /// window over the full page (so annotation coordinates stay stable).
  Widget _buildPage(int index,
      {bool thumb = false, bool interactive = true, double dpi = 110}) {
    final ref = _pages[index];
    final pageStack = LayoutBuilder(
      builder: (ctx, cons) {
        final w = cons.maxWidth;
        final h = cons.maxHeight;
        return Stack(
          fit: StackFit.expand,
          children: [
            _pageImage(ref, thumb: thumb, dpi: dpi),
            if (!thumb)
              CustomPaint(
                painter: _StrokePainter(
                  strokes: _strokes.isEmpty
                      ? const []
                      : _strokes.where((s) => s.page == index).toList(),
                  livePage: index,
                  liveListenable: _liveStrokeNotifier,
                  liveTick: _liveTick,
                ),
              ),
            if (!thumb && interactive && _images.isNotEmpty)
              ..._overlayImageWidgets(index, w, h),
            if (!thumb && interactive && _notes.isNotEmpty) ..._notePins(index, w, h),
            if (!thumb && interactive) ..._strokeSelectionWidgets(index, w, h),
            if (!thumb && interactive && _editMode && _tool == _Tool.none && !_cropMode)
              _selectTapLayer(index, w, h),
            if (!thumb && interactive) ..._cropOverlayWidgets(index, w, h),
            if (!thumb && interactive && _tool != _Tool.none)
              Positioned.fill(
                // Listener, not a pan GestureDetector: ink starts instantly
                // and never enters the scroll gesture arena, so the page
                // cannot move under the finger while writing. Scrolling /
                // page-swipe are also locked while a tool is active.
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (d) {
                    if (_inkPointer != null) return; // one finger only
                    _inkPointer = d.pointer;
                    if (_tool == _Tool.sticky) {
                      _addStickyNote(index, d.localPosition.dx / w,
                          d.localPosition.dy / h);
                    } else {
                      _panStart(index, d.localPosition, w, h);
                    }
                  },
                  onPointerMove: (d) {
                    if (d.pointer != _inkPointer) return;
                    if (_tool != _Tool.sticky) {
                      _panUpdate(d.localPosition, w, h);
                    }
                  },
                  onPointerUp: (d) {
                    if (d.pointer != _inkPointer) return;
                    _inkPointer = null;
                    if (_tool != _Tool.sticky) _panEnd();
                  },
                  onPointerCancel: (d) {
                    if (d.pointer != _inkPointer) return;
                    _inkPointer = null;
                    if (_tool != _Tool.sticky) _panEnd();
                  },
                ),
              ),
          ],
        );
      },
    );

    Widget cropped;
    if (ref.hasCrop) {
      final cs = ref.croppedSize;
      cropped = AspectRatio(
        aspectRatio: cs.width / cs.height,
        child: LayoutBuilder(
          builder: (ctx, cons) {
            final fullW = cons.maxWidth / (1 - ref.cropL - ref.cropR);
            final fullH = fullW * ref.size.height / ref.size.width;
            return ClipRect(
              child: Stack(
                children: [
                  Positioned(
                    left: -ref.cropL * fullW,
                    top: -ref.cropT * fullH,
                    width: fullW,
                    height: fullH,
                    child: pageStack,
                  ),
                ],
              ),
            );
          },
        ),
      );
    } else {
      cropped = AspectRatio(
        aspectRatio: ref.size.width / ref.size.height,
        child: pageStack,
      );
    }

    return RotatedBox(
      quarterTurns: (ref.rotation ~/ 90) % 4,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(thumb ? 6 : 10),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.14),
              blurRadius: thumb ? 4 : 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: cropped,
      ),
    );
  }

  List<Widget> _notePins(int page, double w, double h) {
    return _notes.where((n) => n.page == page).map((n) {
      return Positioned(
        left: n.x * w - 14,
        top: n.y * h - 14,
        child: GestureDetector(
          onTap: () {
            setState(() { _clearSelection(); _selectedNote = n; });
            _showNote(n);
          },
          onPanUpdate: n.locked
              ? null
              : (d) => setState(() {
                    _clearSelection();
                    _selectedNote = n;
                    n.x = (n.x + d.delta.dx / w).clamp(0.0, 1.0);
                    n.y = (n.y + d.delta.dy / h).clamp(0.0, 1.0);
                    _markEdited();
                  }),
          onPanEnd: (_) => _persistAnnotations(),
          child: Container(
            width: 28,
            height: 28,
            decoration: const BoxDecoration(
              color: Color(0xFFFFD60A),
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 4)],
            ),
            child: const Icon(Icons.sticky_note_2,
                size: 16, color: Color(0xFF6B5510)),
          ),
        ),
      );
    }).toList();
  }

  List<Widget> _overlayImageWidgets(int page, double w, double h) {
    return _images.where((im) => im.page == page).map((im) {
      final selected = identical(im, _selectedImage);
      final boxW = im.w * w;
      final boxH = im.h * h;
      final fullW = boxW / math.max(0.1, 1 - im.cropL - im.cropR);
      final fullH = boxH / math.max(0.1, 1 - im.cropT - im.cropB);

      void resizeTo(double newW, double newH) {
        if (im.locked) return;
        final ratio = im.h / im.w;
        im.w = newW.clamp(0.08, 1 - im.x);
        im.h = _keepAspect
            ? (im.w * ratio).clamp(0.05, 1 - im.y)
            : newH.clamp(0.05, 1 - im.y);
        _markEdited();
      }

      return Positioned(
        left: im.x * w,
        top: im.y * h,
        width: boxW,
        height: boxH,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => setState(() {
                  _clearSelection();
                  _selectedImage = im;
                }),
                onScaleStart: _tool == _Tool.none
                    ? (d) {
                        _selectedImage = im;
                        _imgStartW = im.w;
                        _imgStartH = im.h;
                        _imgStartX = im.x;
                        _imgStartY = im.y;
                        _imgFocalStart = d.focalPoint;
                      }
                    : null,
                onScaleUpdate: _tool == _Tool.none
                    ? (d) => setState(() {
                          _selectedImage = im;
                          if (d.pointerCount >= 2 || d.scale != 1.0) {
                            resizeTo(_imgStartW * d.scale, _imgStartH * d.scale);
                          } else if (!im.locked) {
                            final delta = d.focalPoint - _imgFocalStart;
                            im.x = (_imgStartX + delta.dx / w).clamp(0.0, 1 - im.w);
                            im.y = (_imgStartY + delta.dy / h).clamp(0.0, 1 - im.h);
                            _markEdited();
                          }
                        })
                    : null,
                child: Transform.rotate(
                  angle: im.rotation * math.pi / 180,
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: selected
                              ? (im.locked
                                  ? const Color(0xFFFFB703)
                                  : kPrimary)
                              : Colors.transparent,
                        width: 2.5,
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ClipRect(
                      child: Stack(
                        children: [
                          Positioned(
                            left: -im.cropL * fullW,
                            top: -im.cropT * fullH,
                            width: fullW,
                            height: fullH,
                            child: Image.memory(im.bytes, fit: BoxFit.fill, cacheWidth: 1000),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (selected && _tool == _Tool.none && !im.locked)
              for (final (cx, cy) in const [
                (0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)
              ])
                Positioned(
                  left: cx * boxW - 15,
                  top: cy * boxH - 15,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (d) => setState(() {
                      // Drag any corner: opposite corner stays fixed.
                      final dw = (cx == 1 ? d.delta.dx : -d.delta.dx) / w;
                      final dh = (cy == 1 ? d.delta.dy : -d.delta.dy) / h;
                      final oldW = im.w, oldH = im.h;
                      resizeTo(im.w + dw, im.h + dh);
                      if (cx == 0) {
                        im.x = (im.x + (oldW - im.w)).clamp(0.0, 1 - im.w);
                      }
                      if (cy == 0) {
                        im.y = (im.y + (oldH - im.h)).clamp(0.0, 1 - im.h);
                      }
                    }),
                    child: _handleDot(Icons.open_in_full),
                  ),
                ),
            if (selected && im.locked)
              const Positioned(
                left: -8, top: -8,
                child: Icon(Icons.lock,
                    size: 18, color: Color(0xFFFFB703)),
              ),
          ],
        ),
      );
    }).toList();
  }


  // ----- select / move / resize / lock edited objects (pen OFF) -----

  void _clearSelection() {
    _selectedImage = null;
    _selectedStroke = null;
    _selectedNote = null;
  }

  /// Tap (pen off) on anything already written/placed selects it:
  /// topmost photo first, then note pin, then nearest drawing.
  void _selectAt(int page, Offset f) {
    for (final im in _images.reversed) {
      if (im.page == page &&
          f.dx >= im.x && f.dx <= im.x + im.w &&
          f.dy >= im.y && f.dy <= im.y + im.h) {
        setState(() { _clearSelection(); _selectedImage = im; });
        return;
      }
    }
    for (final n in _notes.reversed) {
      if (n.page == page && (Offset(n.x, n.y) - f).distance < 0.045) {
        setState(() { _clearSelection(); _selectedNote = n; });
        return;
      }
    }
    _Stroke? best;
    var bestD = 0.04;
    for (final st in _strokes.reversed) {
      if (st.page != page) continue;
      for (final q in st.pts) {
        final d = (q - f).distance;
        if (d < bestD) { bestD = d; best = st; }
      }
      if (best != null && st.bounds.contains(f)) break;
    }
    setState(() { _clearSelection(); _selectedStroke = best; });
  }

  /// Translucent tap catcher: scrolling still works (Listener never
  /// joins the gesture arena); a short, still tap selects the object.
  Widget _selectTapLayer(int page, double w, double h) {
    return Positioned.fill(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (d) {
          _tapDownPos = d.localPosition;
          _tapDownAt = DateTime.now();
        },
        onPointerUp: (d) {
          final down = _tapDownPos;
          final at = _tapDownAt;
          _tapDownPos = null;
          if (down == null || at == null) return;
          if ((d.localPosition - down).distance > 14) return;
          if (DateTime.now().difference(at).inMilliseconds > 450) return;
          _selectAt(page, Offset(d.localPosition.dx / w,
              d.localPosition.dy / h));
        },
      ),
    );
  }

  Widget _handleDot(IconData icon, {Color color = kPrimary}) => Container(
        width: 30, height: 30,
        decoration: BoxDecoration(
          color: color, shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2.5),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 5)],
        ),
        child: Icon(icon, size: 15, color: Colors.white),
      );

  /// Selection box around a drawing: drag inside = move, corner dot =
  /// resize (scale about the opposite corner), lock freezes both.
  List<Widget> _strokeSelectionWidgets(int page, double w, double h) {
    final st = _selectedStroke;
    if (st == null || st.page != page || _tool != _Tool.none) return const [];
    final b = st.bounds;
    return [
      Positioned(
        left: b.left * w, top: b.top * h,
        width: b.width * w, height: b.height * h,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: st.locked
                  ? null
                  : (d) => setState(() {
                        final dx = d.delta.dx / w, dy = d.delta.dy / h;
                        final nb = st.bounds;
                        final cdx = dx.clamp(-nb.left, 1 - nb.right);
                        final cdy = dy.clamp(-nb.top, 1 - nb.bottom);
                        st.pts = st.pts
                            .map((q) => q + Offset(cdx, cdy)).toList();
                        _markEdited();
                      }),
              onPanEnd: (_) => _persistAnnotations(),
              child: Container(
                decoration: BoxDecoration(
                  color: kPrimary.withValues(alpha: 0.06),
                  border: Border.all(
                      color: st.locked
                          ? const Color(0xFFFFB703) : kPrimary,
                      width: 2),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: st.locked
                    ? const Align(
                        alignment: Alignment.topLeft,
                        child: Icon(Icons.lock,
                            size: 16, color: Color(0xFFFFB703)))
                    : null,
              ),
            ),
          ),
          if (!st.locked)
            Positioned(
              right: -15, bottom: -15,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (d) => setState(() {
                  final nb = st.bounds;
                  final sx = ((nb.width * w + d.delta.dx) /
                          math.max(1.0, nb.width * w)).clamp(0.5, 2.0);
                  final sy = ((nb.height * h + d.delta.dy) /
                          math.max(1.0, nb.height * h)).clamp(0.5, 2.0);
                  final k = math.max(sx, sy) == sx && d.delta.dx.abs() >= d.delta.dy.abs()
                      ? sx : sy;
                  st.pts = st.pts.map((q) => Offset(
                        (nb.left + (q.dx - nb.left) * k).clamp(0.0, 1.0),
                        (nb.top + (q.dy - nb.top) * k).clamp(0.0, 1.0),
                      )).toList();
                  _markEdited();
                }),
                onPanEnd: (_) => _persistAnnotations(),
                child: _handleDot(Icons.open_in_full),
              ),
            ),
        ]),
      ),
    ];
  }

  Widget _selectedObjectBar() {
    final st = _selectedStroke;
    final note = _selectedNote;
    final locked = st?.locked ?? note?.locked ?? false;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white, borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(
            color: Colors.black.withValues(alpha: 0.12), blurRadius: 10)],
      ),
      child: Row(children: [
        Icon(st != null ? Icons.draw : Icons.sticky_note_2, color: kPrimary),
        const SizedBox(width: 6),
        Text(st != null ? 'Drawing' : 'Note',
            style: const TextStyle(fontWeight: FontWeight.w800)),
        if (st != null) ...[
          const SizedBox(width: 8),
          const Text('Thickness', style: TextStyle(fontSize: 12)),
          Expanded(
            child: Slider(
              value: (st.width * 1000).clamp(1, 20),
              min: 1, max: 20, divisions: 19,
              label: '${(st.width * 1000).round()}',
              onChanged: locked
                  ? null
                  : (v) => setState(() {
                        st.width = v / 1000;
                        _inkSize = v;
                        _markEdited();
                      }),
              onChangeEnd: (_) => _persistAnnotations(),
            ),
          ),
        ] else
          const Expanded(child: SizedBox()),
        IconButton(
          tooltip: locked ? 'Unlock' : 'Lock (move/resize band)',
          icon: Icon(locked ? Icons.lock : Icons.lock_open,
              color: locked ? const Color(0xFFFFB703) : kPrimary),
          onPressed: () => setState(() {
            if (st != null) st.locked = !st.locked;
            if (note != null) note.locked = !note.locked;
            _markEdited();
            _persistAnnotations();
          }),
        ),
        IconButton(
          tooltip: 'Delete',
          icon: const Icon(Icons.delete, color: Color(0xFFE63946)),
          onPressed: locked
              ? null
              : () {
                  _forceUndoPoint();
                  setState(() {
                    if (st != null) _strokes.remove(st);
                    if (note != null) _notes.remove(note);
                    _clearSelection();
                    _markEdited();
                    _persistAnnotations();
                  });
                },
        ),
        IconButton(
          tooltip: 'Done',
          icon: const Icon(Icons.check_circle, color: Color(0xFF00B4A2)),
          onPressed: () => setState(_clearSelection),
        ),
      ]),
    );
  }

  // ----- visual crop: dots on all sides/corners, drag inward -----

  void _startPageCrop() {
    if (_guardMemorySafe('page cropping')) return;
    if (_pageCount == 0) return;
    _useEditLayout();
    final ref = _pages[_current];
    setState(() {
      _tool = _Tool.none;
      _clearSelection();
      _cropMode = true;
      _cropImage = null;
      _cropAll = false;
      _cropRect = Rect.fromLTRB(ref.cropL, ref.cropT,
          1 - ref.cropR, 1 - ref.cropB);
    });
    showActionFeedback(context, FeedbackKind.edit,
        message: 'Dots ko andar kheecho, fir Crop dabao', big: false);
  }

  void _startPhotoCrop(_OverlayImage im) {
    setState(() {
      _tool = _Tool.none;
      _clearSelection();
      _selectedImage = im;
      _cropMode = true;
      _cropImage = im;
      _cropRect = const Rect.fromLTRB(0, 0, 1, 1);
    });
  }

  void _applyCrop() {
    final r = _cropRect;
    final im = _cropImage;
    if (im != null) {
      _forceUndoPoint();
      // Shrink the photo box to the kept region: crops instantly.
      setState(() {
        final ow = 1 - im.cropL - im.cropR;
        final oh = 1 - im.cropT - im.cropB;
        im.cropL += r.left * ow;
        im.cropR += (1 - r.right) * ow;
        im.cropT += r.top * oh;
        im.cropB += (1 - r.bottom) * oh;
        im.x += r.left * im.w;
        im.y += r.top * im.h;
        im.w *= r.width;
        im.h *= r.height;
        _cropMode = false;
        _cropImage = null;
        _selectedImage = im;
        _markEdited();
      });
      showActionFeedback(context, FeedbackKind.edit,
          message: 'Photo cropped', big: false);
      return;
    }
    final all = _cropAll;
    _forceUndoPoint();
    setState(() {
      final targets = all ? _pages : [_pages[_current]];
      for (final p in targets) {
        p.cropL = r.left; p.cropT = r.top;
        p.cropR = 1 - r.right; p.cropB = 1 - r.bottom;
      }
      _cropMode = false;
      _clearSelection();
      _markEdited();
    });
    showActionFeedback(context, FeedbackKind.edit,
        message: all ? 'All pages cropped' : 'Page cropped', big: false);
    _reloadAfterStructural(_current);
  }

  /// Crop frame over the current page (or the photo being cropped):
  /// dark outside, 8 dots (4 corners + 4 sides) drag inward/outward,
  /// drag inside moves the frame.
  List<Widget> _cropOverlayWidgets(int page, double w, double h) {
    if (!_cropMode) return const [];
    final im = _cropImage;
    final Rect base;
    if (im != null) {
      if (im.page != page) return const [];
      base = Rect.fromLTWH(im.x, im.y, im.w, im.h);
    } else {
      if (page != _current) return const [];
      base = const Rect.fromLTRB(0, 0, 1, 1);
    }
    final r = Rect.fromLTRB(
      base.left + _cropRect.left * base.width,
      base.top + _cropRect.top * base.height,
      base.left + _cropRect.right * base.width,
      base.top + _cropRect.bottom * base.height,
    );
    void dragEdge(Offset delta, {bool l = false, bool t = false,
        bool rr = false, bool b = false, bool move = false}) {
      setState(() {
        var c = _cropRect;
        final dx = delta.dx / (w * base.width);
        final dy = delta.dy / (h * base.height);
        if (move) {
          final nx = (c.left + dx).clamp(0.0, 1 - c.width);
          final ny = (c.top + dy).clamp(0.0, 1 - c.height);
          c = Rect.fromLTWH(nx, ny, c.width, c.height);
        } else {
          var nl = c.left, nt = c.top, nr = c.right, nb = c.bottom;
          if (l) nl = (nl + dx).clamp(0.0, nr - 0.08);
          if (rr) nr = (nr + dx).clamp(nl + 0.08, 1.0);
          if (t) nt = (nt + dy).clamp(0.0, nb - 0.08);
          if (b) nb = (nb + dy).clamp(nt + 0.08, 1.0);
          c = Rect.fromLTRB(nl, nt, nr, nb);
        }
        _cropRect = c;
      });
    }

    Widget dim(Rect d) => Positioned(
          left: d.left * w, top: d.top * h,
          width: math.max(0, d.width * w), height: math.max(0, d.height * h),
          child: Container(color: Colors.black.withValues(alpha: 0.45)),
        );
    Widget dot(double fx, double fy,
            {bool l = false, bool t = false, bool rr = false, bool b = false}) =>
        Positioned(
          left: fx * w - 24, top: fy * h - 24,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => dragEdge(d.delta, l: l, t: t, rr: rr, b: b),
            child: Container(
              width: 48, height: 48, // 48dp touch target
              alignment: Alignment.center,
              color: Colors.transparent,
              child: Container(
                width: 16, height: 16, // 16dp visible dot
                decoration: BoxDecoration(
                  color: Colors.white, shape: BoxShape.circle,
                  border: Border.all(color: kPrimary, width: 3),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 5)],
                ),
              ),
            ),
          ),
        );
    return [
      dim(Rect.fromLTRB(base.left, base.top, base.right, r.top)),
      dim(Rect.fromLTRB(base.left, r.bottom, base.right, base.bottom)),
      dim(Rect.fromLTRB(base.left, r.top, r.left, r.bottom)),
      dim(Rect.fromLTRB(r.right, r.top, base.right, r.bottom)),
      Positioned(
        left: r.left * w, top: r.top * h,
        width: r.width * w, height: r.height * h,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (d) => dragEdge(d.delta, move: true),
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 2.5),
              boxShadow: [BoxShadow(
                  color: kPrimary.withValues(alpha: 0.35), blurRadius: 0,
                  spreadRadius: 1)],
            ),
            child: CustomPaint(painter: _CropGridPainter()),
          ),
        ),
      ),
      dot(r.left, r.top, l: true, t: true),
      dot(r.center.dx, r.top, t: true),
      dot(r.right, r.top, rr: true, t: true),
      dot(r.left, r.center.dy, l: true),
      dot(r.right, r.center.dy, rr: true),
      dot(r.left, r.bottom, l: true, b: true),
      dot(r.center.dx, r.bottom, b: true),
      dot(r.right, r.bottom, rr: true, b: true),
    ];
  }

  Widget _cropBar() {
    final isPhoto = _cropImage != null;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white, borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(
            color: Colors.black.withValues(alpha: 0.12), blurRadius: 10)],
      ),
      child: Row(children: [
        const Icon(Icons.crop, color: kPrimary, size: 20),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            isPhoto ? 'Crop photo' : 'Crop ${_current + 1}',
            maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          ),
        ),
        if (!isPhoto) ...[
          const Text('All', style: TextStyle(fontSize: 12)),
          Transform.scale(
            scale: 0.8,
            child: Switch(
              value: _cropAll,
              onChanged: (v) => setState(() => _cropAll = v),
            ),
          ),
        ],
        IconButton(
          tooltip: 'Reset', visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.restart_alt, size: 20),
          onPressed: () => setState(
              () => _cropRect = const Rect.fromLTRB(0, 0, 1, 1)),
        ),
        IconButton(
          tooltip: 'Cancel', visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close, size: 20),
          onPressed: () => setState(() {
            _cropMode = false;
            _cropImage = null;
          }),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
              minimumSize: const Size(76, 40),
              padding: const EdgeInsets.symmetric(horizontal: 10)),
          onPressed: _applyCrop,
          icon: const Icon(Icons.crop, size: 16),
          label: const Text('Crop'),
        ),
      ]),
    );
  }

  // ----- drawing gestures -----

  void _panStart(int page, Offset pos, double w, double h) {
    _forceUndoPoint();
    final p = Offset(
        (pos.dx / w).clamp(0.0, 1.0), (pos.dy / h).clamp(0.0, 1.0));
    if (_tool == _Tool.eraser) {
      _erasePage = page;
      _eraseAt(page, p);
      return;
    }
    if (_tool == _Tool.sticky || _tool == _Tool.none) return;
    // Thickness slider (1-20) drives every drawing tool; highlighter
    // stays proportionally fatter, underline/strikethrough slimmer.
    final base = _inkSize / 1000;
    final width = switch (_tool) {
      _Tool.highlighter || _Tool.highlight => (base * 4).clamp(0.004, 0.08),
      _Tool.underline || _Tool.strikethrough => (base * 0.7).clamp(0.001, 0.02),
      _ => base,
    };
    _liveStroke = _Stroke(page, _tool, _inkColor.toARGB32(), width, [p]);
    _liveStrokeNotifier.value = _liveStroke;
    _liveTick.value++;
  }

  void _panUpdate(Offset pos, double w, double h) {
    final p = Offset(
        (pos.dx / w).clamp(0.0, 1.0), (pos.dy / h).clamp(0.0, 1.0));
    if (_tool == _Tool.eraser && _liveStroke == null) {
      _eraseAt(_erasePage, p);
      return;
    }
    final s = _liveStroke;
    if (s == null) return;
    if (s.tool == _Tool.pen || s.tool == _Tool.highlighter) {
      // Skip near-duplicate points: fewer points = faster paint/save.
      if ((s.pts.last - p).distance < 0.0015) return;
      s.pts.add(p);
    } else if (s.pts.length == 1) {
      s.pts.add(p);
    } else {
      s.pts[1] = p; // shapes / lines: start + current end
    }
    _liveTick.value++; // repaint ink layer only
  }

  void _panEnd() {
    final s = _liveStroke;
    if (s == null) return;
    _liveStroke = null;
    _liveStrokeNotifier.value = null;
    _liveTick.value++;
    if (s.pts.length > 1) {
      _strokes.add(s);
      _markEdited();
      if (mounted) setState(() {}); // show finished stroke once
    }
    _persistAnnotations();
    showActionFeedback(context, FeedbackKind.annotate, big: false);
  }

  void _eraseAt(int page, Offset p) {
    final before = _strokes.length;
    _strokes.removeWhere((s) =>
        !s.locked && s.page == page && s.pts.any((q) => (q - p).distance < 0.035));
    if (_strokes.length != before) {
      _markEdited();
      if (mounted) setState(() {});
      _persistAnnotations();
    }
  }

  // ----- layouts -----

  double _displayAspect(int index) {
    final ref = _pages[index];
    final cs = ref.croppedSize;
    final rotated = ref.rotation % 180 != 0;
    return rotated ? cs.height / cs.width : cs.width / cs.height;
  }

  /// Pinch + double-tap zoom for one page. [fit] = whole page fits the
  /// screen (single / two-page / split); otherwise the page keeps its
  /// natural height in the continuous list. Zooming re-renders the page
  /// at higher DPI so text turns sharp instead of blurry.
  Widget _zoomablePage(int index, {bool fit = true}) {
    return _ZoomablePage(
      key: ValueKey('zoom_${_layout.name}_$index'),
      aspect: _displayAspect(index),
      fit: fit,
      locked: _tool != _Tool.none, // pen active: page must not move
      onZoomChanged: (z) {
        if (!mounted) return;
        if (fit && _layout == _LayoutMode.single) {
          if (z != _pageZoomed) setState(() => _pageZoomed = z);
        } else if (!fit && z != _listZoomed) {
          setState(() => _listZoomed = z);
        }
      },
      // Tap behaviour: landscape scroll / single-page -> show/hide the
      // toolbars (immersive, Google Drive style); portrait scroll ->
      // open that page in single-page swipe mode. Double-tap zoom still
      // wins; taps while writing or zoomed do nothing.
      onTap: _tool != _Tool.none
          ? null
          : (_isLandscape || fit)
              ? _toggleChrome
              : () => _openSinglePage(index),
      builder: (dpi) => _buildPage(index, dpi: dpi),
    );
  }

  /// Opens [page] full-screen in single-page swipe mode (from a tap on
  /// the page in continuous scroll, or the fullscreen button). Back
  /// returns to the scroll list at the current page.
  void _openSinglePage(int page) {
    _stopAutoScroll();
    setState(() {
      _current = page;
      _layout = _LayoutMode.single;
      _singleFromScroll = true;
      _pageZoomed = false;
    });
    _persistPosition();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pageCtrl.hasClients) _pageCtrl.jumpToPage(page);
    });
    showActionFeedback(context, FeedbackKind.open,
        message: 'Page ${page + 1} — swipe left for next page', big: false);
  }

  Widget _insertSeparator(int afterPage) {
    if (!_chromeShown) return const SizedBox(height: 44);
    return SizedBox(
      height: 44,
      child: Center(
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(150, 36),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99)),
          ),
          onPressed: () => _insertPageMenu(afterPage),
          icon: const Icon(Icons.add, size: 18),
          label: Text(afterPage >= _pageCount - 1
              ? 'Add page at end'
              : 'Add page here'),
        ),
      ),
    );
  }

  Widget _continuousList() {
    final drawing = _tool != _Tool.none;
    final inset = _pageInset;
    return ListView.builder(
      controller: _scrollCtrl,
      cacheExtent: 900, // faster scroll: next page ready before it arrives
      // Pen active or a page zoomed in: list cannot scroll, so only the
      // ink / the zoomed page pan moves.
      physics: (drawing || _listZoomed)
          ? const NeverScrollableScrollPhysics()
          : const ClampingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
          inset, _isLandscape ? 0 : 12, inset, 24),
      // page, "+" separator, page, "+" separator, ... (also after last)
      itemCount: _pageCount * 2,
      itemBuilder: (ctx, i) {
        if (i.isOdd) return _insertSeparator(i ~/ 2);
        final page = i ~/ 2;
        return RepaintBoundary(
            child: Stack(
          children: [
            _zoomablePage(page, fit: false),
            if (_chromeShown)
              Positioned(
              top: 6,
              right: 6,
              child: Material(
                color: Colors.white.withValues(alpha: 0.92),
                shape: const CircleBorder(),
                elevation: 2,
                child: IconButton(
                  tooltip: 'Open this page full screen',
                  icon: const Icon(Icons.fullscreen, size: 20),
                  onPressed: () => _openSinglePage(page),
                ),
              ),
            ),
          ],
        ));
      },
    );
  }

  Widget _singlePage() {
    final drawing = _tool != _Tool.none;
    return Column(
      children: [
        Expanded(
          child: PageView.builder(
            controller: _pageCtrl,
            // Standard direction: next pages are on the right side, so
            // swipe LEFT = next page, swipe RIGHT = previous page.
            reverse: false,
            // Locked while writing (ink only) or while zoomed (pan the
            // zoomed page; pinch / double-tap out, then swipe to turn).
            physics: (drawing || _pageZoomed)
                ? const NeverScrollableScrollPhysics()
                : const PageScrollPhysics(),
            itemCount: _pageCount,
            allowImplicitScrolling: false,
            onPageChanged: (i) {
              setState(() {
                _current = i;
                _pageZoomed = false;
              });
              _persistPosition();
              _prefetchAround(i);
            },
            itemBuilder: (ctx, i) => RepaintBoundary(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: _zoomablePage(i),
              ),
            ),
          ),
        ),
        _insertSeparator(_current),
      ],
    );
  }

  Widget _twoPage() {
    final pairs = (_pageCount + 1) ~/ 2;
    return PageView.builder(
      controller: _pairCtrl,
      physics: _tool != _Tool.none
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      itemCount: pairs,
      allowImplicitScrolling: false,
      onPageChanged: (i) {
        setState(() => _current = math.min(i * 2, _pageCount - 1));
        _persistPosition();
      },
      itemBuilder: (ctx, pair) {
        final left = pair * 2;
        final right = left + 1;
        return Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: _zoomablePage(left)),
              const SizedBox(width: 8),
              Expanded(
                child: right < _pageCount
                    ? _zoomablePage(right)
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _splitView() {
    Widget side(String label, int page, ValueChanged<int> onChanged) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              children: [
                Text(label,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: kInk)),
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: page > 0 ? () => onChanged(page - 1) : null,
                ),
                Expanded(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    value: page.clamp(0, _pageCount - 1),
                    items: List.generate(
                      _pageCount,
                      (i) => DropdownMenuItem(
                          value: i, child: Text('Page ${i + 1}')),
                    ),
                    onChanged: (v) {
                      if (v != null) onChanged(v);
                    },
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed:
                      page < _pageCount - 1 ? () => onChanged(page + 1) : null,
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: _zoomablePage(page.clamp(0, _pageCount - 1)),
            ),
          ),
        ],
      );
    }

    return Row(
      children: [
        Expanded(
            child: side('Left', _splitA, (v) => setState(() => _splitA = v))),
        const VerticalDivider(width: 1),
        Expanded(
            child: side('Right', _splitB, (v) => setState(() => _splitB = v))),
      ],
    );
  }

  Widget _reflowView() {
    final text = _pageText(_current).trim();
    if (text.isEmpty) {
      unawaited(_ensurePageText(_current).then((_) {
        if (mounted) setState(() {});
      }));
    }
    final dark = _viewMode == _ViewMode.dark || _viewMode == _ViewMode.night;
    final bg = switch (_viewMode) {
      _ViewMode.normal => Colors.white,
      _ViewMode.sepia => const Color(0xFFFBF0D9),
      _ViewMode.dark => const Color(0xFF332C47),
      _ViewMode.night => const Color(0xFF100D18),
    };
    final fg = dark ? const Color(0xFFF1EAFE) : kInk;
    final words = text.isEmpty
        ? <String>[]
        : text.split(RegExp(r'\s+')).take(2500).toList();
    final query = _searchQuery.toLowerCase();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Row(
            children: [
              const Icon(Icons.text_fields, size: 20, color: kMuted),
              const SizedBox(width: 6),
              const Text('Text size'),
              Expanded(
                child: Slider(
                  value: _reflowFont,
                  min: 13,
                  max: 28,
                  divisions: 15,
                  label: _reflowFont.round().toString(),
                  onChanged: (v) => setState(() => _reflowFont = v),
                ),
              ),
              ChoiceChip(
                label: const Text('Tap words'),
                selected: !_reflowSelectable,
                onSelected: (_) =>
                    setState(() => _reflowSelectable = false),
              ),
              const SizedBox(width: 6),
              ChoiceChip(
                label: const Text('Select text'),
                selected: _reflowSelectable,
                onSelected: (_) => setState(() => _reflowSelectable = true),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 12)
              ],
            ),
            child: text.isEmpty
                ? Center(
                    child: Text(
                      'No extractable text on this page.\n'
                      'It may be a scanned image page — try OCR from the tools.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: fg.withValues(alpha: 0.7)),
                    ),
                  )
                : SingleChildScrollView(
                    child: _reflowSelectable
                        ? SelectableText(
                            text,
                            style: TextStyle(
                                fontSize: _reflowFont,
                                height: 1.55,
                                letterSpacing: 0,
                                fontFamilyFallback: kFontFallback,
                                color: fg),
                          )
                        : Wrap(
                            spacing: 5,
                            runSpacing: 7,
                            children: words.map((word) {
                              final hit = query.isNotEmpty &&
                                  word.toLowerCase().contains(query);
                              return GestureDetector(
                                onTap: () => _wordPopup(word),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 2, vertical: 1),
                                  decoration: hit
                                      ? BoxDecoration(
                                          color: const Color(0xFFFFE082),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        )
                                      : null,
                                  child: Text(
                                    word,
                                    style: TextStyle(
                                        fontSize: _reflowFont,
                                        height: 1.35,
                                        color: hit ? kInk : fg),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                  ),
          ),
        ),
        if (!_reflowSelectable)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Tap any word for its meaning',
                style: TextStyle(color: kMuted, fontSize: 12.5)),
          ),
      ],
    );
  }

  /// Claude Part 1: pdfrx smooth viewer is the default reading surface.
  /// Editing features (pen, add page/photo, rotate, crop) live in the
  /// old reader; switching to them keeps every feature working.
  /// Overlay for one page of the smooth viewer, in page fractions:
  /// ink, placed photos and note pins. Same widgets/coordinate system
  /// as the old edit reader, but drawn on the live PdfViewer page, so
  /// entering edit mode is instant (no raster re-render at all).
  Widget _smoothPageOverlay(int index, Size size) {
    if (index < 0 || index >= _pageCount) return const SizedBox.shrink();
    final w = size.width, h = size.height;
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: CustomPaint(
            painter: _StrokePainter(
              strokes: _strokes.isEmpty
                  ? const []
                  : _strokes.where((s) => s.page == index).toList(),
              livePage: index,
              liveListenable: _liveStrokeNotifier,
              liveTick: _liveTick,
            ),
          ),
        ),
        if (_images.isNotEmpty) ..._overlayImageWidgets(index, w, h),
        if (_notes.isNotEmpty) ..._notePins(index, w, h),
        ..._strokeSelectionWidgets(index, w, h),
        if (_editMode && _tool == _Tool.none && !_cropMode)
          _selectTapLayer(index, w, h),
        ..._cropOverlayWidgets(index, w, h),
        if (_tool != _Tool.none)
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (d) {
                if (_inkPointer != null) return;
                _inkPointer = d.pointer;
                if (_tool == _Tool.sticky) {
                  _addStickyNote(
                      index, d.localPosition.dx / w, d.localPosition.dy / h);
                } else {
                  _panStart(index, d.localPosition, w, h);
                }
              },
              onPointerMove: (d) {
                if (d.pointer != _inkPointer) return;
                if (_tool != _Tool.sticky) _panUpdate(d.localPosition, w, h);
              },
              onPointerUp: (d) {
                if (d.pointer != _inkPointer) return;
                _inkPointer = null;
                if (_tool != _Tool.sticky) _panEnd();
              },
              onPointerCancel: (d) {
                if (d.pointer != _inkPointer) return;
                _inkPointer = null;
                if (_tool != _Tool.sticky) _panEnd();
              },
            ),
          ),
      ],
    );
  }

  Widget _smoothView() {
    return SmoothPdfViewer(
      key: _smoothKey,
      bytes: _bytes,
      filePath: _filePath,
      document: _pdfrxDoc,
      onViewerReady: _onViewerReady,
      password: _passwordUsed,
      lowMemory: _memorySafeMode,
      name: _name,
      pageCount: _pageCount,
      initialPage: _current,
      colorMode: switch (_viewMode) {
        _ViewMode.normal => SmoothColorMode.light,
        _ViewMode.sepia => SmoothColorMode.sepia,
        _ViewMode.dark => SmoothColorMode.dark,
        _ViewMode.night => SmoothColorMode.dark,
      },
      onPageChanged: (page) {
        if (page != _current && mounted) {
          setState(() => _current = page);
          _persistPosition();
        }
      },
      pageTurns: [for (final r in _pages) (r.rotation ~/ 90) % 4],
      pageOverlayBuilder: _smoothPageOverlay,
      interactionEnabled: _tool == _Tool.none && _selectedImage == null &&
          _selectedStroke == null && _selectedNote == null && !_cropMode,
    );
  }

  /// Enter edit mode on the SAME screen/viewer: only the toolbars and
  /// overlay change, the page is never re-rendered. Instant.
  void _useEditLayout() {
    if (_layout != _LayoutMode.smooth) {
      // Other layouts keep their own edit surface; book returns here.
      setState(() => _editMode = true);
      return;
    }
    if (!_editMode) setState(() => _editMode = true);
  }

  /// Book button: leave edit mode, keep reading on the same viewer at
  /// the same page and zoom. Nothing reloads; drawn overlays stay
  /// visible and the edited flag stays for Save.
  Future<void> _exitToReading() async {
    if (_exitingToReading) return;
    setState(() {
      _editMode = false;
      _tool = _Tool.none;
      _selectedImage = null;
      _selectedStroke = null;
      _selectedNote = null;
      _cropMode = false;
      _cropImage = null;
      _layout = _LayoutMode.smooth;
      _singleFromScroll = false;
      _pageZoomed = false;
    });
  }

  /// Structural edits (insert / rotate / crop) change the document
  /// itself: burn them in a background isolate, then reload the same
  /// viewer at the same page (matrix restored when possible).
  Future<void> _reloadAfterStructural(int showPage) async {
    if (_guardMemorySafe('structural editing')) return;
    if (!_editMode || _structuralBusy || _bytes == null) return;
    _structuralBusy = true;
    final matrix = _smoothKey.currentState?.captureMatrix();
    final savedBookmarks = List<_Bookmark>.of(_bookmarks);
    setState(() => _loading = true);
    try {
      final bytes = await _buildEditedBytes()
          .timeout(const Duration(seconds: 120)); // compute() isolate
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('reader_ann_$_fileKey');
      } catch (_) {}
      _keepUndoOnLoad = true;
      await _load(bytes, _name);
      if (!mounted) return;
      setState(() {
        _bookmarks
          ..clear()
          ..addAll(savedBookmarks);
        _editMode = true;
        _layout = _LayoutMode.smooth;
        _current = showPage.clamp(0, _pageCount - 1);
      });
      _persistAnnotations();
      _persistPosition();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final state = _smoothKey.currentState;
        if (matrix != null) {
          state?.restoreMatrix(matrix);
        } else {
          state?.goToPage(_current);
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        await showError(context, e);
      }
    } finally {
      _structuralBusy = false;
      // Spinner must never stick, even on timeout/error.
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  /// Fast blank/photo page insert. The old path burned the WHOLE
  /// document (every page template + watermark) in an isolate and
  /// reloaded it behind a full-screen spinner: on a 90-108 page scan
  /// that looked like infinite loading. This inserts ONE page into
  /// the existing bytes (Syncfusion pages.insert) in an isolate,
  /// keeps overlays/notes/bookmarks untouched, and never shows the
  /// full-screen spinner. State changes only after success, so a
  /// failure/timeout leaves the document exactly as it was.
  Future<void> _insertPageFast(int afterPage, {Uint8List? photo}) async {
    if (_guardMemorySafe('adding pages')) return;
    if (_structuralBusy || _bytes == null || _pageCount == 0) return;
    _structuralBusy = true;
    final insertAt = (afterPage + 1).clamp(0, _pageCount);
    final neighbour = _pages[afterPage.clamp(0, _pageCount - 1)];
    _forceUndoPoint();
    try {
      final bytes = await compute(_insertPageJob, <String, dynamic>{
        'src': _bytes,
        'index': insertAt,
        'w': neighbour.size.width,
        'h': neighbour.size.height,
        'photo': photo,
      }).timeout(const Duration(seconds: 60));
      if (!mounted) return;
      PdfDocument? doc;
      try {
        doc = PdfDocument(inputBytes: bytes);
      } catch (_) {}
      _thumbs?.dispose();
      _thumbs = PdfThumbnailService(bytes,
          sourceName: 'memory:thumbs-$_name-${bytes.length}');
      setState(() {
        // Existing refs now point one page later in the new bytes.
        for (final r in _pages) {
          if (r.orig != null && r.orig! >= insertAt) r.orig = r.orig! + 1;
        }
        _shiftAnnotations(insertAt, 1);
        _pages.insert(
            insertAt, _PageRef(orig: insertAt, size: neighbour.size));
        _bytes = bytes;
        if (doc != null) {
          _doc?.dispose();
          _doc = doc;
        }
        _current = insertAt;
        _edited = true;
        _loading = false;
        _rasterCache.clear();
      });
      _lastSnap = _captureSnap();
      _lastSnapAt = DateTime.now();
      _readToc();
      _persistAnnotations();
      _persistPosition();
      ResumeStore.remember(_name, bytes, page: insertAt);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _smoothKey.currentState?.goToPage(insertAt);
      });
      showActionFeedback(context, FeedbackKind.add,
          message: photo == null ? 'Blank page added' : 'Photo page added');
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      _structuralBusy = false;
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  Widget _body() {
    if (_loading) {
      final progress = _openProgress;
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(
              value: progress == null || progress < 0 ? null : progress),
          const SizedBox(height: 16),
          Text(_openStatus, style: const TextStyle(color: kMuted)),
          if (_openCopyJob != null) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () {
                final job = _openCopyJob;
                if (job != null) unawaited(Native.cancel(job));
              },
              child: const Text('Cancel'),
            ),
          ],
        ]),
      );
    }
    if (!_hasDocument) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.menu_book, size: 64, color: kMuted),
              const SizedBox(height: 14),
              const Text('Open a PDF to start reading',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: kInk)),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _pickPdf,
                icon: const Icon(Icons.folder_open),
                label: const Text('Open PDF / PPT / Word / Excel'),
              ),
            ],
          ),
        ),
      );
    }
    final content = switch (_layout) {
      _LayoutMode.smooth => _smoothView(),
      _LayoutMode.single => _singlePage(),
      _LayoutMode.continuous => _continuousList(),
      _LayoutMode.twoPage => _twoPage(),
      _LayoutMode.autoScroll => _continuousList(),
      _LayoutMode.reflow => _reflowView(),
      _LayoutMode.split => _splitView(),
    };
    return Container(color: _readerBg, child: content);
  }

  // ----- page insertion (the "+" between pages) -----

  void _shiftAnnotations(int fromPage, int delta) {
    for (final s in _strokes) {
      if (s.page >= fromPage) s.page += delta;
    }
    for (final n in _notes) {
      if (n.page >= fromPage) n.page += delta;
    }
    for (final b in _bookmarks) {
      if (b.page >= fromPage) b.page += delta;
    }
    for (final im in _images) {
      if (im.page >= fromPage) im.page += delta;
    }
  }

  Future<void> _insertPageMenu(int afterPage) async {
    if (_guardMemorySafe('adding pages')) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      shape: _sheetShape,
      builder: (ctx) => _sheet(
        ctx,
        afterPage >= _pageCount - 1
            ? 'Add a page at the end'
            : 'Add a page after page ${afterPage + 1}',
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'blank'),
              icon: const Icon(Icons.note_add_outlined),
              label: const Text('Blank page (same size)'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'photo'),
              icon: const Icon(Icons.photo_library),
              label: const Text('Gallery photo page (auto-fit)'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'blank') {
      await _insertPageFast(afterPage);
    } else {
      final picked = await pickImageWithPermission(context,
          source: ImageSource.gallery);
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      await _insertPageFast(afterPage, photo: bytes);
    }
  }

  // ----- gallery photo on top of the current page -----

  Future<void> _addImageToPage() async {
    if (_guardMemorySafe('adding a photo to the PDF')) return;
    _useEditLayout();
    final picked = await pickImageWithPermission(context,
        source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    final bytes = await picked.readAsBytes();
    _forceUndoPoint();
    final im = _OverlayImage(_current, bytes);
    // Match the photo's own aspect ratio as closely as normalised
    // coordinates allow.
    final decoded = img.decodeImage(bytes);
    final page = _pages[_current].size;
    if (decoded != null && decoded.height > 0) {
      final photoAspect = decoded.width / decoded.height;
      im.h = (im.w * page.width / page.height) / photoAspect;
      im.h = im.h.clamp(0.08, 0.85);
    }
    setState(() {
      _images.add(im);
      _selectedImage = im;
      _tool = _Tool.none;
      _markEdited();
    });
    if (mounted) {
      showActionFeedback(context, FeedbackKind.image,
          message: 'Photo added — drag to move it');
    }
  }

  // Visual crop replaces the old slider dialog (see _cropOverlayWidgets).
  void _cropImageDialog(_OverlayImage im) => _startPhotoCrop(im);

  Widget _selectedImageBar() {
    final im = _selectedImage!;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.12), blurRadius: 10)
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.image, color: kPrimary),
          const SizedBox(width: 4),
          const Text('Size'),
          Expanded(
            child: Slider(
              value: im.w,
              min: 0.12,
              max: 1.0,
              onChanged: im.locked
                ? null
                : (v) => setState(() {
                final ratio = im.h / im.w;
                im.w = v;
                im.h = (v * ratio).clamp(0.05, 1.0);
                im.x = im.x.clamp(0.0, 1 - im.w);
                im.y = im.y.clamp(0.0, 1 - im.h);
                _markEdited();
                    }),
            ),
          ),
          IconButton(
            tooltip: _keepAspect ? 'Keep shape: ON' : 'Keep shape: OFF',
            icon: Icon(_keepAspect ? Icons.aspect_ratio : Icons.crop_free,
                color: _keepAspect ? kPrimary : kMuted),
            onPressed: () => setState(() => _keepAspect = !_keepAspect),
          ),
          IconButton(
            tooltip: im.locked ? 'Unlock photo' : 'Lock photo',
            icon: Icon(im.locked ? Icons.lock : Icons.lock_open,
                color: im.locked ? const Color(0xFFFFB703) : kPrimary),
            onPressed: () => setState(() {
              im.locked = !im.locked;
              _markEdited();
            }),
          ),
          IconButton(
            tooltip: 'Crop photo',
            icon: const Icon(Icons.crop),
            onPressed: im.locked ? null : () => _cropImageDialog(im),
          ),
          IconButton(
            tooltip: 'Rotate photo',
            icon: const Icon(Icons.rotate_right),
            onPressed: im.locked ? null : () {
              setState(() {
                im.rotation = (im.rotation + 90) % 360;
                _markEdited();
              });
              showActionFeedback(context, FeedbackKind.rotate, big: false);
            },
          ),
          IconButton(
            tooltip: 'Delete photo',
            icon: const Icon(Icons.delete, color: Color(0xFFE63946)),
            onPressed: im.locked ? null : () {
              _forceUndoPoint();
              setState(() {
                _images.remove(im);
                _selectedImage = null;
                _markEdited();
              });
              showActionFeedback(context, FeedbackKind.delete,
                  message: 'Photo removed', big: false);
            },
          ),
          IconButton(
            tooltip: 'Done',
            icon: const Icon(Icons.check_circle, color: Color(0xFF00B4A2)),
            onPressed: () => setState(_clearSelection),
          ),
        ],
      ),
    );
  }

  // ----- rotate / crop current page -----

  void _rotateCurrentPage() {
    if (_pageCount == 0) return;
    _useEditLayout();
    _forceUndoPoint();
    setState(() {
      final ref = _pages[_current];
      ref.rotation = (ref.rotation + 90) % 360;
      _markEdited();
    });
    showActionFeedback(context, FeedbackKind.rotate,
        message: 'Page ${_current + 1} rotated 90°', big: false);
    // No _reloadAfterStructural here: that rebuilt the whole PDF in an
    // isolate and reloaded the viewer on every tap (the lag). The page
    // turns instantly inside the open pdfrx document (pages setter +
    // rotatedCW90, see SmoothPdfViewer.pageTurns); turns are persisted
    // as JSON in the background and burned into the PDF on save via
    // the Syncfusion isolate job.
    _persistAnnotations();
  }

  // Visual crop replaces the old slider dialog (see _cropOverlayWidgets).
  void _cropPageDialog() => _startPageCrop();

  // ----- sticky notes + tagged bookmarks -----

  Future<void> _addStickyNote(int page, double x, double y) async {
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('Sticky note'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 4,
          decoration: const InputDecoration(hintText: 'Write your note…'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Pin it'),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || !mounted) return;
    _forceUndoPoint();
    setState(() {
      _notes.add(_Note(page, x, y, text));
      _markEdited();
    });
    _persistAnnotations();
    showActionFeedback(context, FeedbackKind.annotate,
        message: 'Note pinned', big: false);
  }

  Future<void> _showNote(_Note note) async {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text('Note · page ${note.page + 1}'),
        content: Text(note.text, style: const TextStyle(height: 1.45)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: const Text('Delete',
                  style: TextStyle(color: Color(0xFFE63946)))),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (action == 'delete' && mounted) {
      setState(() {
        _notes.remove(note);
        _clearSelection();
        _markEdited();
      });
      _persistAnnotations();
      showActionFeedback(context, FeedbackKind.delete,
          message: 'Note deleted', big: false);
    }
  }

  Future<void> _addBookmark() async {
    const tags = ['Exam Imp', 'Formula', 'Revision'];
    var tag = tags.first;
    final customCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Text('Bookmark page ${_current + 1}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  for (final t in tags)
                    ChoiceChip(
                      label: Text(t),
                      selected: tag == t,
                      onSelected: (_) => setLocal(() => tag = t),
                    ),
                  ChoiceChip(
                    label: const Text('Custom'),
                    selected: tag == 'Custom',
                    onSelected: (_) => setLocal(() => tag = 'Custom'),
                  ),
                ],
              ),
              if (tag == 'Custom') ...[
                const SizedBox(height: 10),
                TextField(
                  controller: customCtrl,
                  decoration:
                      const InputDecoration(hintText: 'Your tag name'),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                controller: noteCtrl,
                decoration: const InputDecoration(
                    hintText: 'Short note (optional)'),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final finalTag = tag == 'Custom'
        ? (customCtrl.text.trim().isEmpty
            ? 'Custom'
            : customCtrl.text.trim())
        : tag;
    setState(() {
      _bookmarks.removeWhere(
          (b) => b.page == _current && b.tag == finalTag);
      _bookmarks.add(_Bookmark(_current, finalTag, noteCtrl.text.trim()));
      _bookmarks.sort((a, b) => a.page.compareTo(b.page));
    });
    _persistAnnotations();
    showActionFeedback(context, FeedbackKind.star,
        message: 'Bookmarked · $finalTag', big: false);
  }

  // ----- annotation toolbar -----

  Widget _annotationBar() {
    final tools = <(_Tool, IconData, String)>[
      (_Tool.none, Icons.touch_app_outlined, 'Select'),
      (_Tool.pen, Icons.edit, 'Pen'),
      (_Tool.highlighter, Icons.highlight, 'Highlighter'),
      (_Tool.underline, Icons.format_underline, 'Underline'),
      (_Tool.strikethrough, Icons.format_strikethrough, 'Strike'),
      (_Tool.highlight, Icons.border_color, 'Highlight box'),
      (_Tool.rect, Icons.crop_square, 'Rectangle'),
      (_Tool.circle, Icons.circle_outlined, 'Circle'),
      (_Tool.line, Icons.horizontal_rule, 'Line'),
      (_Tool.arrow, Icons.north_east, 'Arrow'),
      (_Tool.sticky, Icons.sticky_note_2, 'Sticky note'),
      (_Tool.eraser, Icons.auto_fix_off, 'Eraser'),
    ];
    final toolName = tools.firstWhere((t) => t.$1 == _tool).$3;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.12), blurRadius: 10)
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header: current tool + quick actions
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFF0E9FF),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.draw, size: 15, color: kPrimary),
                const SizedBox(width: 5),
                Text(_tool == _Tool.none
                    ? 'Select — likhe par tap karo'
                    : toolName,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 12.5)),
              ]),
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Undo (sab edits)',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.undo, size: 20),
              onPressed: _undoStack.isEmpty ? null : _undo,
            ),
            IconButton(
              tooltip: 'Redo',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.redo, size: 20),
              onPressed: _redoStack.isEmpty ? null : _redo,
            ),
            IconButton(
              tooltip: 'Clear drawings on this page (locked bachega)',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.layers_clear, size: 20),
              onPressed: () {
                _forceUndoPoint();
                setState(() {
                  _strokes.removeWhere(
                      (e) => e.page == _current && !e.locked);
                  _clearSelection();
                  _markEdited();
                });
                _persistAnnotations();
                showActionFeedback(context, FeedbackKind.delete,
                    message: 'Page drawings cleared', big: false);
              },
            ),
            IconButton(
              tooltip: 'Add page after this page',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.note_add_outlined, size: 20),
              onPressed: () => _insertPageMenu(_current),
            ),
            IconButton(
              tooltip: 'Done — back to reading',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.menu_book,
                  size: 20, color: Color(0xFF00B4A2)),
              onPressed: _exitToReading,
            ),
          ]),
          const SizedBox(height: 6),
          // Tools: icon + name tiles, sideways scroll
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final (tool, icon, label) in tools)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    avatar: Icon(icon, size: 17),
                    label: Text(label),
                    selected: _tool == tool,
                    onSelected: (_) => setState(() {
                      _tool = tool;
                      if (tool != _Tool.none) _clearSelection();
                    }),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          // Colours: own scroll row so nothing gets squeezed
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final c in _palette)
                GestureDetector(
                  onTap: () => setState(() => _inkColor = c),
                  child: Container(
                    margin: const EdgeInsets.only(right: 9),
                    width: 30, height: 30,
                    decoration: BoxDecoration(
                      color: c, shape: BoxShape.circle,
                      border: Border.all(
                        color: _inkColor == c
                            ? kInk
                            : Colors.black.withValues(alpha: 0.15),
                        width: _inkColor == c ? 3.5 : 1,
                      ),
                    ),
                    child: _inkColor == c
                        ? const Icon(Icons.check,
                            size: 15, color: Colors.white)
                        : null,
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 4),
          // Thickness: full-width row, - / slider / + / value / preview
          Row(children: [
            const Text('Thickness',
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w700)),
            IconButton(
              tooltip: 'Patla',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.remove_circle_outline, size: 20),
              onPressed: _inkSize <= 1
                  ? null
                  : () => setState(
                      () => _inkSize = (_inkSize - 1).clamp(1, 20)),
            ),
            Expanded(
              child: Slider(
                value: _inkSize,
                min: 1, max: 20, divisions: 19,
                label: '${_inkSize.round()}',
                onChanged: (v) => setState(() => _inkSize = v),
              ),
            ),
            IconButton(
              tooltip: 'Mota',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.add_circle_outline, size: 20),
              onPressed: _inkSize >= 20
                  ? null
                  : () => setState(
                      () => _inkSize = (_inkSize + 1).clamp(1, 20)),
            ),
            Container(
              width: 30,
              alignment: Alignment.center,
              child: Text('${_inkSize.round()}',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800)),
            ),
            Container(
              width: 46, height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFFF7F2FF),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Container(
                width: 34,
                height: _inkSize.clamp(1, 20),
                decoration: BoxDecoration(
                  color: _tool == _Tool.highlighter ||
                          _tool == _Tool.highlight
                      ? _inkColor.withValues(alpha: 0.45)
                      : _inkColor,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
          ]),
        ],
      ),
    );
  }

  // ----- view / layout settings sheet -----

  void _setLayout(_LayoutMode layout) {
    if (_memorySafeMode && layout != _LayoutMode.smooth) {
      _guardMemorySafe('this layout');
      return;
    }
    _stopAutoScroll();
    setState(() {
      _layout = layout;
      _singleFromScroll = false; // chosen manually, not by tapping a page
      _pageZoomed = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpTo(_current, animate: false);
    });
  }

  void _startAutoScroll() {
    if (_layout != _LayoutMode.smooth &&
        _layout != _LayoutMode.continuous &&
        _layout != _LayoutMode.autoScroll) {
      _setLayout(_LayoutMode.smooth);
    }
    _autoTimer?.cancel();
    setState(() => _autoPlaying = true);
    var last = DateTime.now();
    _autoTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      final dt = now.difference(last).inMilliseconds / 1000;
      last = now;
      final dy = _autoSpeed * dt;
      if (_layout == _LayoutMode.smooth) {
        _smoothKey.currentState?.scrollBy(dy);
        if (_current >= _pageCount - 1 && _autoSpeed > 120) {
          // Near the end at high speed: keep gentle, user can pause.
        }
      } else if (_scrollCtrl.hasClients) {
        final next = _scrollCtrl.offset + dy;
        if (next >= _scrollCtrl.position.maxScrollExtent) {
          _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
          _stopAutoScroll();
          return;
        }
        _scrollCtrl.jumpTo(next);
      }
    });
  }

  void _stopAutoScroll() {
    _autoTimer?.cancel();
    _autoTimer = null;
    if (_autoPlaying && mounted) setState(() => _autoPlaying = false);
  }

  Future<void> _settingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      shape: _sheetShape,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          void refresh(VoidCallback f) {
            setState(f);
            setLocal(() {});
          }

          Widget section(String title) => Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 8),
                child: Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: kInk)),
              );

          return _sheet(
            ctx,
            'Reader settings',
            SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.66,
              child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  section('Reading mode'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final (mode, label, icon) in [
                      (_ViewMode.normal, 'Normal', Icons.light_mode),
                      (_ViewMode.dark, 'Dark', Icons.dark_mode),
                      (_ViewMode.sepia, 'Sepia', Icons.menu_book),
                      (_ViewMode.night, 'Night invert', Icons.nightlight),
                    ])
                      ChoiceChip(
                        avatar: Icon(icon, size: 17),
                        label: Text(label),
                        selected: _viewMode == mode,
                        onSelected: (_) =>
                            refresh(() => _viewMode = mode),
                      ),
                  ]),
                  section('Layout'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final (layout, label, icon) in [
                      (_LayoutMode.smooth, 'Smooth scroll', Icons.bolt),
                      (_LayoutMode.single, 'Single page', Icons.description),
                      (
                        _LayoutMode.continuous,
                        'Continuous scroll',
                        Icons.view_day
                      ),
                      (_LayoutMode.twoPage, 'Two-page spread', Icons.book),
                      (
                        _LayoutMode.autoScroll,
                        'Auto-scroll',
                        Icons.play_circle_outline
                      ),
                      (_LayoutMode.reflow, 'Text reflow', Icons.text_fields),
                      (
                        _LayoutMode.split,
                        'Split screen',
                        Icons.vertical_split
                      ),
                    ])
                      ChoiceChip(
                        avatar: Icon(icon, size: 17),
                        label: Text(label),
                        selected: _layout == layout,
                        onSelected: (_) {
                          _setLayout(layout);
                          setLocal(() {});
                        },
                      ),
                  ]),
                  if (_layout == _LayoutMode.autoScroll) ...[
                    section('Auto-scroll speed'),
                    Row(children: [
                      IconButton(
                        icon: Icon(_autoPlaying
                            ? Icons.pause_circle
                            : Icons.play_circle),
                        onPressed: () {
                          _autoPlaying
                              ? _stopAutoScroll()
                              : _startAutoScroll();
                          setLocal(() {});
                        },
                      ),
                      Expanded(
                        child: Slider(
                          value: _autoSpeed,
                          min: 10,
                          max: 160,
                          divisions: 30,
                          label: '${_autoSpeed.round()} px/s',
                          onChanged: (v) =>
                              refresh(() => _autoSpeed = v),
                        ),
                      ),
                      Text('${_autoSpeed.round()} px/s'),
                    ]),
                  ],
                  section('Brightness'),
                  Row(children: [
                    const Icon(Icons.brightness_low, color: kMuted),
                    Expanded(
                      child: Slider(
                        value: _brightness,
                        min: 0.3,
                        max: 1.0,
                        onChanged: (v) async {
                          refresh(() => _brightness = v);
                          final p = await SharedPreferences.getInstance();
                          await p.setDouble('reader_brightness', v);
                        },
                      ),
                    ),
                    const Icon(Icons.brightness_high, color: kMuted),
                  ]),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Keep screen on while reading'),
                    subtitle: const Text(
                        'ON ho to reader khula rehne tak screen '
                        'sleep nahi hogi.'),
                    value: _keepScreenOn,
                    onChanged: (v) async {
                      refresh(() => _keepScreenOn = v);
                      await _setKeepScreenOn(v);
                    },
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Tip: pinch or double-tap to zoom any page — zoomed text '
                    're-renders sharp. Swipe right for the next page, '
                    'left for the previous. Your last page is remembered '
                    'automatically.',
                    style: TextStyle(color: kMuted, height: 1.4),
                  ),
                ],
              ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ----- 100 reader features (3-dot hub; existing tools unchanged) -----

  Future<void> _saveFeaturePrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('reader_filter', _filter);
      await p.setDouble('reader_contrast', _contrast);
      await p.setDouble('reader_saturation', _saturation);
      await p.setDouble('reader_warmth', _warmth);
      await p.setBool('reader_focus', _focusRuler);
      await p.setBool('reader_guide', _guideLine);
      await p.setBool('reader_tapzones', _tapZones);
      await p.setDouble('reader_autospeed', _autoSpeed);
    } catch (_) {}
  }

  ColorFilter _featureFilter() {
    // Preset matrix, then contrast/saturation/warmth adjustments.
    var m = switch (_filter) {
      'Paper' => <double>[1.02,0,0,0,8, 0,1.0,0,0,4, 0,0,0.92,0,-6, 0,0,0,1,0],
      'Sepia+' => <double>[0.393,0.769,0.189,0,10, 0.349,0.686,0.168,0,5, 0.272,0.534,0.131,0,0, 0,0,0,1,0],
      'Dark' => <double>[-0.88,0,0,0,228, 0,-0.88,0,0,228, 0,0,-0.84,0,238, 0,0,0,1,0],
      'Night invert' => <double>[-1,0,0,0,255, 0,-1,0,0,255, 0,0,-1,0,255, 0,0,0,1,0],
      'Grayscale' => <double>[0.299,0.587,0.114,0,0, 0.299,0.587,0.114,0,0, 0.299,0.587,0.114,0,0, 0,0,0,1,0],
      'High contrast' => <double>[1.45,0,0,0,-58, 0,1.45,0,0,-58, 0,0,1.45,0,-58, 0,0,0,1,0],
      'Soft contrast' => <double>[0.78,0,0,0,28, 0,0.78,0,0,28, 0,0,0.78,0,28, 0,0,0,1,0],
      'Warm' => <double>[1.08,0,0,0,10, 0,1.0,0,0,2, 0,0,0.86,0,-12, 0,0,0,1,0],
      'Cool' => <double>[0.9,0,0,0,-8, 0,0.98,0,0,0, 0,0,1.1,0,14, 0,0,0,1,0],
      'Blue-light cut' => <double>[1.05,0,0,0,12, 0,0.96,0,0,4, 0,0,0.62,0,-20, 0,0,0,1,0],
      'Amber' => <double>[1.05,0.12,0,0,16, 0.08,0.82,0,0,4, 0,0,0.45,0,-16, 0,0,0,1,0],
      'Green tint' => <double>[0.86,0,0,0,0, 0,1.06,0,0,6, 0,0,0.88,0,0, 0,0,0,1,0],
      'Rose' => <double>[1.08,0,0,0,10, 0,0.92,0,0,0, 0,0,0.96,0,4, 0,0,0,1,0],
      'Cyan' => <double>[0.84,0,0,0,0, 0,1.04,0,0,6, 0,0,1.08,0,10, 0,0,0,1,0],
      'Mono blue' => <double>[0.12,0.25,0.35,0,10, 0.1,0.3,0.45,0,20, 0.15,0.4,0.75,0,55, 0,0,0,1,0],
      _ => <double>[1,0,0,0,0, 0,1,0,0,0, 0,0,1,0,0, 0,0,0,1,0],
    };
    final c = _contrast, sat = _saturation, warm = _warmth * 24;
    final lumR = 0.299 * (1 - sat), lumG = 0.587 * (1 - sat), lumB = 0.114 * (1 - sat);
    final adj = <double>[
      (lumR + sat) * c, lumG * c, lumB * c, 0, (1 - c) * 128 + warm,
      lumR * c, (lumG + sat) * c, lumB * c, 0, (1 - c) * 128,
      lumR * c, lumG * c, (lumB + sat) * c, 0, (1 - c) * 128 - warm,
      0, 0, 0, 1, 0,
    ];
    final out = List<double>.filled(20, 0);
    for (var row = 0; row < 4; row++) {
      for (var col = 0; col < 5; col++) {
        var v = col == 4 ? adj[row * 5 + 4] : 0.0;
        for (var k = 0; k < 4; k++) {
          v += adj[row * 5 + k] * m[k * 5 + col];
        }
        out[row * 5 + col] = v;
      }
    }
    return ColorFilter.matrix(out);
  }

  List<Widget> _featureOverlays(bool hasDoc) {
    if (!hasDoc) return const [];
    return [
      if (_marginDim > 0)
        Positioned.fill(child: IgnorePointer(child: Row(children: [
          Container(width: 26, color: Colors.black.withValues(alpha: _marginDim)),
          const Spacer(),
          Container(width: 26, color: Colors.black.withValues(alpha: _marginDim)),
        ]))),
      if (_focusRuler)
        Positioned.fill(child: LayoutBuilder(builder: (ctx, box) {
          final top = (box.maxHeight * _focusY - _focusHeight / 2).clamp(0.0, box.maxHeight);
          return Stack(children: [
            Positioned(left: 0, right: 0, top: 0, height: top,
                child: IgnorePointer(child: Container(color: Colors.black.withValues(alpha: 0.42)))),
            Positioned(left: 0, right: 0, top: top + _focusHeight, bottom: 0,
                child: IgnorePointer(child: Container(color: Colors.black.withValues(alpha: 0.42)))),
            Positioned(left: 0, right: 0, top: top, height: _focusHeight,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragUpdate: (d) => setState(() =>
                      _focusY = (_focusY + d.delta.dy / box.maxHeight).clamp(0.05, 0.95)),
                  child: Container(decoration: BoxDecoration(
                    border: Border.symmetric(horizontal: BorderSide(color: kPrimary.withValues(alpha: 0.65), width: 2)),
                  )),
                )),
          ]);
        })),
      if (_guideLine)
        Positioned.fill(child: LayoutBuilder(builder: (ctx, box) => Stack(children: [
              Positioned(left: 0, right: 0, top: box.maxHeight * _focusY,
                  child: IgnorePointer(child: Container(height: 2.5, color: const Color(0xFFF15BB5)))),
            ]))),
      if (_tapZones && _tool == _Tool.none && !_editMode)
        Positioned.fill(child: Row(children: [
          Expanded(child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () { if (_current > 0) _jumpTo(_current - 1); })),
          Expanded(child: GestureDetector(
              behavior: HitTestBehavior.translucent, onTap: _toggleChrome)),
          Expanded(child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () { if (_current < _pageCount - 1) _jumpTo(_current + 1); })),
        ])),
    ];
  }

  void _setTool(_Tool tool, {Color? color, double? size}) {
    _useEditLayout();
    setState(() {
      _editMode = true;
      _tool = tool;
      if (color != null) _inkColor = color;
      if (size != null) _inkSize = size;
      _clearSelection();
    });
  }

  Future<List<String>> _wordsFromPageText(int start, int end) async {
    final words = <String>[];
    for (var i = start; i <= end && i < _pageCount; i++) {
      words.addAll((await _ensurePageText(i))
          .split(RegExp(r'\s+'))
          .where((w) => w.trim().isNotEmpty));
      if (i % 8 == 7) await Future<void>.delayed(Duration.zero);
    }
    return words;
  }

  Future<void> _copyPageText() async {
    if (_guardMemorySafe('copying page text', allowLockedText: true)) return;
    final text = (await _ensurePageText(_current)).trim();
    if (text.isEmpty) {
      _toast(context, 'No extractable text on this page');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) _toast(context, 'Page text copied');
  }

  Future<void> _dictionaryPrompt() async {
    final ctrl = TextEditingController();
    final word = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Dictionary'),
        content: TextField(controller: ctrl, autofocus: true,
            decoration: const InputDecoration(hintText: 'Type a word')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Meaning')),
        ],
      ),
    );
    if (word != null && word.trim().isNotEmpty && mounted) _wordPopup(word.trim());
  }

  Future<void> _readingStats() async {
    if (_guardMemorySafe('word counting', allowLockedText: true)) return;
    final progress = ProgressBox()..show(context, 'Counting words in background…');
    try {
      final words = _lockedMode
          ? await _wordsFromPageText(0, _pageCount - 1)
          : _bytes == null
              ? <String>[]
              : await compute(
                  _extractWordsJob, (_bytes!, 0, _pageCount - 1));
      progress.close(context);
      if (!mounted) return;
      final mins = DateTime.now().difference(_sessionStart).inMinutes;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reading stats'),
          content: Text(
            'Pages: $_pageCount\nCurrent page: ${_current + 1} (${(_progress * 100).round()}%)\n'
            'Words (extractable): ${words.length}\n'
            'Estimated reading time: ${(words.length / 180).ceil()} min at 180 wpm\n'
            'This session: $mins min\nBookmarks: ${_bookmarks.length} · Notes: ${_notes.length}',
            style: const TextStyle(height: 1.55),
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
        ),
      );
    } catch (e) {
      progress.close(context);
      if (mounted) await showError(context, e);
    }
  }

  void _eyeRest(int minutes) {
    _eyeTimer?.cancel();
    if (minutes <= 0) {
      _toast(context, 'Eye-rest reminder off');
      return;
    }
    _eyeTimer = Timer(Duration(minutes: minutes), () {
      if (mounted) _toast(context, 'Eye rest: 20 seconds door dekho');
    });
    _toast(context, 'Eye-rest reminder: $minutes min');
  }

  Future<void> _speedReading() async {
    if (_guardMemorySafe('speed reading', allowLockedText: true)) return;
    if (_bytes == null && !_lockedMode) return;
    final progress = ProgressBox()..show(context, 'Preparing speed reading…');
    List<String> words;
    try {
      words = _lockedMode
          ? await _wordsFromPageText(_current, _pageCount - 1)
          : await compute(
              _extractWordsJob, (_bytes!, _current, _pageCount - 1));
    } catch (e) {
      progress.close(context);
      if (mounted) await showError(context, e);
      return;
    }
    progress.close(context);
    if (!mounted) return;
    if (words.isEmpty) {
      _toast(context, 'No extractable text — scanned page ho sakta hai');
      return;
    }
    var index = 0, wpm = 300.0, chunk = 1, font = 34.0;
    // Auto-start: sheet khulte hi words chalne chahiye, Play dhundhna na pade.
    var playing = true;
    var started = false;
    Timer? timer;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: _sheetShape,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        void tick() {
          timer?.cancel();
          if (!playing) return;
          timer = Timer(
              Duration(milliseconds: (60000 / wpm * chunk).round()), () {
            if (!ctx.mounted) return;
            setLocal(() {
              index += chunk;
              if (index >= words.length) {
                index = words.length - chunk;
                playing = false;
              }
            });
            tick();
          });
        }
        if (!started) {
          started = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted && playing) tick();
          });
        }
        void toggle() {
          setLocal(() => playing = !playing);
          if (playing) {
            tick();
          } else {
            timer?.cancel();
          }
        }
        final shown = words.skip(index.clamp(0, words.length - 1)).take(chunk).join(' ');
        return _sheet(ctx, 'Speed Reading', Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: toggle,
              child: Container(
                height: 150, alignment: Alignment.center,
                decoration: BoxDecoration(color: const Color(0xFFF7F3FF),
                    borderRadius: BorderRadius.circular(20)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(shown, textAlign: TextAlign.center,
                      style: TextStyle(fontSize: font, fontWeight: FontWeight.w800,
                          color: kInk, fontFamilyFallback: kFontFallback)),
                  const SizedBox(height: 6),
                  Text(playing ? 'Chal raha hai · rokne ke liye tap karo'
                      : 'Ruka hai · chalane ke liye tap karo',
                      style: const TextStyle(color: kMuted, fontSize: 12.5)),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
                value: words.isEmpty ? 0 : (index + chunk) / words.length),
            Text('${index + 1} / ${words.length} words · ${wpm.round()} wpm'),
            const SizedBox(height: 8),
            // Bada, poori width ka Play/Pause — screen par turant dikhe.
            SizedBox(
              width: double.infinity, height: 58,
              child: FilledButton.icon(
                onPressed: toggle,
                icon: Icon(playing ? Icons.pause_circle_filled
                    : Icons.play_circle_filled, size: 30),
                label: Text(playing ? 'Pause karo' : 'Play karo',
                    style: const TextStyle(fontSize: 18,
                        fontWeight: FontWeight.w800)),
              ),
            ),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              IconButton(icon: const Icon(Icons.replay),
                  tooltip: 'Shuru se',
                  onPressed: () {
                    setLocal(() { index = 0; playing = true; });
                    tick();
                  }),
              IconButton(icon: const Icon(Icons.skip_previous),
                  tooltip: 'Peeche',
                  onPressed: () => setLocal(() =>
                      index = (index - chunk * 5).clamp(0, words.length - 1))),
              IconButton(icon: const Icon(Icons.skip_next),
                  tooltip: 'Aage',
                  onPressed: () => setLocal(() =>
                      index = (index + chunk * 5).clamp(0, words.length - 1))),
            ]),
            Row(children: [
              const Text('WPM'),
              Expanded(child: Slider(value: wpm, min: 100, max: 1000, divisions: 45,
                  label: '${wpm.round()}',
                  onChanged: (v) { setLocal(() => wpm = v); tick(); })),
              Text('${wpm.round()}'),
            ]),
            Wrap(spacing: 8, children: [
              for (final c in [1, 2, 3, 5])
                ChoiceChip(label: Text('$c word${c > 1 ? 's' : ''}'),
                    selected: chunk == c,
                    onSelected: (_) { setLocal(() => chunk = c); tick(); }),
              for (final f in [26.0, 34.0, 44.0])
                ChoiceChip(label: Text('${f.round()}pt'), selected: font == f,
                    onSelected: (_) => setLocal(() => font = f)),
            ]),
            const SizedBox(height: 10),
          ],
        ));
      }),
    );
    timer?.cancel();
  }

  Future<void> _featureHub() async {
    var query = '';
    // Accordion: ek group khule to dusra auto band ho jaye.
    final tileControllers = <String, ExpansionTileController>{};
    ExpansionTileController tileCtrl(String key) =>
        tileControllers.putIfAbsent(key, ExpansionTileController.new);
    void accordion(String key, bool expanded) {
      if (!expanded) return;
      for (final e in tileControllers.entries) {
        if (e.key != key) e.value.collapse();
      }
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: _sheetShape,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        final features = _readerFeatures();
        final shown = query.trim().isEmpty
            ? features
            : features.where((f) =>
                '${f.$1} ${f.$2}'.toLowerCase().contains(query.toLowerCase())).toList();
        final groups = <String, List<(String, String, IconData, VoidCallback)>>{};
        for (final f in shown) {
          groups.putIfAbsent(f.$1, () => []).add(f);
        }
        return _sheet(ctx, 'Additional Feature', SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.78,
          child: Column(children: [
            TextField(
              decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search feature… (mode, scroll, focus)'),
              onChanged: (v) => setLocal(() => query = v),
            ),
            const SizedBox(height: 6),
            Text('${features.length} features · purane tools same to same',
                style: const TextStyle(color: kMuted, fontSize: 12.5)),
            Expanded(child: ListView(children: [
              ExpansionTile(
                controller: tileCtrl('__adjust'),
                onExpansionChanged: (v) => accordion('__adjust', v),
                title: const Text('Adjust (contrast, brightness…)',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                children: [_featureSliders(setLocal)],
              ),
              for (final entry in groups.entries)
                ExpansionTile(
                  controller: tileCtrl(entry.key),
                  onExpansionChanged: (v) => accordion(entry.key, v),
                  title: Text('${entry.key} (${entry.value.length})',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  children: [
                    for (final f in entry.value)
                      ListTile(
                        dense: true,
                        leading: Icon(f.$3, color: kPrimary),
                        title: Text(f.$2),
                        onTap: () {
                          Navigator.pop(ctx);
                          f.$4();
                        },
                      ),
                  ],
                ),
            ])),
          ]),
        ));
      }),
    );
  }

  Widget _featureSliders(void Function(VoidCallback) setLocal) {
    Widget slider(String label, double value, double min, double max,
            ValueChanged<double> onChanged) =>
        Row(children: [
          SizedBox(width: 92, child: Text(label)),
          Expanded(child: Slider(value: value.clamp(min, max), min: min, max: max,
              onChanged: (v) { setState(() => onChanged(v)); setLocal(() {}); _saveFeaturePrefs(); })),
          Text(value.toStringAsFixed(2)),
        ]);
    return Column(children: [
      slider('Contrast', _contrast, 0.6, 1.6, (v) => _contrast = v),
      slider('Saturation', _saturation, 0, 1.8, (v) => _saturation = v),
      slider('Warmth', _warmth, -1, 1, (v) => _warmth = v),
      slider('Focus height', _focusHeight, 48, 220, (v) => _focusHeight = v),
      slider('Margin dim', _marginDim, 0, 0.8, (v) => _marginDim = v),
    ]);
  }

  List<(String, String, IconData, VoidCallback)> _readerFeatures() {
    void filter(String name) {
      setState(() => _filter = name);
      _saveFeaturePrefs();
      _toast(context, '$name mode');
    }
    void layout(_LayoutMode mode, String label) {
      _setLayout(mode);
      _toast(context, label);
    }
    final list = <(String, String, IconData, VoidCallback)>[];
    void add(String group, String title, IconData icon, VoidCallback action) =>
        list.add((group, title, icon, action));

    // Modes & filters (16)
    for (final name in ['Paper', 'Sepia+',
        'Grayscale', 'High contrast', 'Soft contrast', 'Warm', 'Cool',
        'Blue-light cut', 'Amber', 'Green tint', 'Rose', 'Cyan', 'Mono blue']) {
      add('Modes & filters', '$name mode', Icons.palette_outlined, () => filter(name));
    }
    // Layouts & navigation (16)
    add('Layouts & navigation', 'First page', Icons.first_page, () => _jumpTo(0));
    add('Layouts & navigation', 'Last page', Icons.last_page, () => _jumpTo(_pageCount - 1));
    add('Layouts & navigation', 'Zoom in', Icons.zoom_in, () => _smoothKey.currentState?.zoomBy(1.25));
    add('Layouts & navigation', 'Zoom out', Icons.zoom_out, () => _smoothKey.currentState?.zoomBy(0.8));
    add('Layouts & navigation', 'Fit width', Icons.fit_screen, () => _smoothKey.currentState?.fitWidth());
    // Reading aids (16)
    add('Reading aids', 'Reading guide line on/off', Icons.linear_scale, () { setState(() => _guideLine = !_guideLine); _saveFeaturePrefs(); });
    add('Reading aids', 'Tap zones (left/centre/right)', Icons.touch_app, () { setState(() => _tapZones = !_tapZones); _saveFeaturePrefs(); });
    add('Reading aids', 'Keyboard navigation on/off', Icons.keyboard, () => setState(() => _keyboardNav = !_keyboardNav));
    add('Reading aids', 'Reading stats + word count', Icons.bar_chart, _readingStats);
    add('Reading aids', 'Eye-rest reminder 20 min', Icons.visibility, () => _eyeRest(20));
    add('Reading aids', 'Eye-rest reminder off', Icons.visibility_off, () => _eyeRest(0));
    add('Reading aids', 'Immersive (hide/show tools)', Icons.fullscreen, _toggleChrome);
    // Search, text & language (14)
    add('Search, text & language', 'Copy this page text', Icons.copy, _copyPageText);
    add('Search, text & language', 'Dictionary (offline)', Icons.menu_book, _dictionaryPrompt);
    add('Search, text & language', 'Reflow bigger text', Icons.text_increase, () { layout(_LayoutMode.reflow, 'Reflow'); setState(() => _reflowFont = (_reflowFont + 2).clamp(13, 32)); });
    add('Search, text & language', 'Reflow smaller text', Icons.text_decrease, () { layout(_LayoutMode.reflow, 'Reflow'); setState(() => _reflowFont = (_reflowFont - 2).clamp(13, 32)); });
    add('Search, text & language', 'Reflow selectable text', Icons.select_all, () { layout(_LayoutMode.reflow, 'Reflow'); setState(() => _reflowSelectable = true); });
    add('Search, text & language', 'Reflow tap-a-word meaning', Icons.touch_app, () { layout(_LayoutMode.reflow, 'Reflow'); setState(() => _reflowSelectable = false); });
    // Annotate & bookmarks (14)
    // Page & document (14)
    add('Page & document', 'Split: same page both sides', Icons.vertical_split, () { setState(() { _splitA = _current; _splitB = _current; }); layout(_LayoutMode.split, 'Split'); });
    add('Page & document', 'Split: this + next page', Icons.vertical_split, () { setState(() { _splitA = _current; _splitB = math.min(_current + 1, _pageCount - 1); }); layout(_LayoutMode.split, 'Split'); });
    add('Page & document', 'Resume position saved', Icons.bookmark_added, () { _persistPosition(); _toast(context, 'Position saved: page ${_current + 1}'); });
    add('Page & document', 'Session timer reset', Icons.timer_outlined, () { _sessionStart = DateTime.now(); _toast(context, 'Session timer reset'); });
    add('Page & document', 'Reset filters', Icons.restart_alt, () { setState(() { _filter = 'Normal'; _contrast = 1; _saturation = 1; _warmth = 0; _marginDim = 0; }); _saveFeaturePrefs(); });
    // Performance & accessibility (10)
    add('Performance & accessibility', 'Prefetch next pages', Icons.bolt, () { _prefetchAround(_current); _toast(context, 'Next pages prefetch ho rahe hain'); });
    add('Performance & accessibility', 'Clear page cache', Icons.cleaning_services, () { _rasterCache.clear(); _toast(context, 'Page cache cleared'); });
    add('Performance & accessibility', 'Clear text cache', Icons.text_snippet_outlined, () { _textCache.clear(); _toast(context, 'Text cache cleared'); });
    add('Performance & accessibility', 'Cache status', Icons.storage, () => _toast(context, 'Page cache ${_rasterCache.length} · Text cache ${_textCache.length} pages'));
    add('Performance & accessibility', 'Large reflow text (24)', Icons.format_size, () { layout(_LayoutMode.reflow, 'Reflow'); setState(() => _reflowFont = 24); });
    // Additional Feature me sirf wahi hai jo bahar repeat nahi hota.
    return list;
  }

  // ----- drawer: thumbnails / contents / bookmarks -----

  /// One drawer thumbnail. Real PDF pages go through the pdfrx
  /// thumbnail service; inserted blank/photo pages render directly.
  Widget _thumbTile(int i) {
    final ref = _pages[i];
    Widget inner;
    if (ref.photo != null) {
      inner = ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.memory(ref.photo!,
            fit: BoxFit.contain, cacheWidth: 180),
      );
    } else if (ref.isBlank || _thumbs == null) {
      inner = const ColoredBox(color: Colors.white);
    } else {
      inner = PdfThumbnail(
        service: _thumbs!,
        orig: ref.orig!,
        pageNumber: i + 1,
        cropL: ref.cropL,
        cropT: ref.cropT,
        cropR: ref.cropR,
        cropB: ref.cropB,
        fallback: (orig) => _raster(orig, 48),
      );
    }
    return RotatedBox(
      quarterTurns: (ref.rotation ~/ 90) % 4,
      child: ColorFiltered(colorFilter: _colorFilter, child: inner),
    );
  }

  Widget _drawer() {
    return Drawer(
      backgroundColor: const Color(0xFFFFFBF4),
      child: SafeArea(
        child: DefaultTabController(
          length: 3,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.picture_as_pdf,
                    color: Color(0xFFE63946)),
                title: Text(_name,
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('$_pageCount pages · '
                    '${(_progress * 100).round()}% read'),
              ),
              const TabBar(
                labelColor: kPrimary,
                tabs: [
                  Tab(icon: Icon(Icons.grid_view), text: 'Pages'),
                  Tab(icon: Icon(Icons.toc), text: 'Contents'),
                  Tab(icon: Icon(Icons.bookmark), text: 'Bookmarks'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    // Thumbnails: pdfrx 180px, urgent+idle queues,
                    // opens at the current page (highlighted).
                    ThumbGrid(
                      itemCount: _pageCount,
                      current: _current,
                      onFocusChanged: (i) {
                        if (i >= 0 && i < _pageCount) {
                          _thumbs?.setFocus(_pages[i].orig ?? i);
                        }
                      },
                      onClose: () => _thumbs?.clearIdle(),
                      itemBuilder: (ctx, i) => GestureDetector(
                        onTap: () {
                          Navigator.pop(ctx);
                          _jumpTo(i);
                        },
                        child: Column(
                          children: [
                            Expanded(
                              child: Container(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: i == _current
                                        ? kPrimary
                                        : Colors.transparent,
                                    width: 3,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                  boxShadow: i == _current
                                      ? [
                                          BoxShadow(
                                            color: kPrimary
                                                .withValues(alpha: 0.35),
                                            blurRadius: 8,
                                          )
                                        ]
                                      : null,
                                ),
                                child: _thumbTile(i),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text('${i + 1}',
                                style: TextStyle(
                                  fontWeight: i == _current
                                      ? FontWeight.w800
                                      : FontWeight.normal,
                                  color: i == _current ? kPrimary : kMuted,
                                )),
                          ],
                        ),
                      ),
                    ),
                    // Contents
                    _toc.isEmpty
                        ? ListView.builder(
                            itemCount: _pageCount,
                            itemBuilder: (ctx, i) {
                              final text = _textCache[_pages[i].orig];
                              final heading = (text ?? '')
                                  .split('\n')
                                  .map((s) => s.trim())
                                  .firstWhere((s) => s.length > 3,
                                      orElse: () => '');
                              return ListTile(
                                leading: CircleAvatar(
                                  radius: 16,
                                  backgroundColor: const Color(0xFFEAF2FF),
                                  child: Text('${i + 1}',
                                      style: const TextStyle(
                                          fontSize: 12, color: kPrimary)),
                                ),
                                title: Text(
                                  heading.isEmpty
                                      ? 'Page ${i + 1}'
                                      : heading,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _jumpTo(i);
                                },
                              );
                            },
                          )
                        : ListView(
                            children: [
                              for (final e in _toc)
                                ListTile(
                                  contentPadding: EdgeInsets.only(
                                      left: 16.0 + e.level * 18, right: 16),
                                  leading: const Icon(Icons.bookmark_border,
                                      color: kPrimary),
                                  title: Text(e.title),
                                  trailing: e.page >= 0
                                      ? Text('${e.page + 1}')
                                      : null,
                                  onTap: e.page < 0
                                      ? null
                                      : () {
                                          Navigator.pop(context);
                                          _jumpTo(e.page);
                                        },
                                ),
                            ],
                          ),
                    // Tagged bookmarks
                    _bookmarks.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(20),
                              child: Text(
                                'No bookmarks yet.\nUse the bookmark button '
                                'and tag pages as Exam Imp, Formula or Revision.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: kMuted, height: 1.45),
                              ),
                            ),
                          )
                        : ListView(
                            children: [
                              for (final b in _bookmarks)
                                ListTile(
                                  leading: const Icon(Icons.bookmark,
                                      color: Color(0xFFFFB703)),
                                  title: Text('${b.tag} · page ${b.page + 1}'),
                                  subtitle:
                                      b.note.isEmpty ? null : Text(b.note),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () {
                                      setState(() => _bookmarks.remove(b));
                                      _persistAnnotations();
                                    },
                                  ),
                                  onTap: () {
                                    Navigator.pop(context);
                                    _jumpTo(b.page);
                                  },
                                ),
                            ],
                          ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ----- smart search -----

  Future<void> _searchSheet() async {
    if (_guardMemorySafe('search', allowLockedText: true)) return;
    final ctrl = TextEditingController(text: _searchQuery);
    var caseSensitive = false;
    var useRegex = false;
    var hits = <_SearchHit>[];
    var total = 0;
    var searched = false;
    String? regexError;

    await showModalBottomSheet<void>(
      context: context,
      shape: _sheetShape,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> run() async {
            final q = ctrl.text.trim();
            hits = [];
            total = 0;
            regexError = null;
            searched = true;
            if (q.isEmpty) {
              setLocal(() {});
              return;
            }
            RegExp? re;
            if (useRegex) {
              try {
                re = RegExp(q, caseSensitive: caseSensitive);
              } catch (e) {
                regexError = 'Invalid pattern: $e';
                setLocal(() {});
                return;
              }
            }
            for (var i = 0; i < _pageCount; i++) {
              if (i % 8 == 7) {
                await Future<void>.delayed(Duration.zero);
              }
              final text = await _ensurePageText(i);
              if (text.isEmpty) continue;
              int count;
              int firstAt;
              if (re != null) {
                final matches = re.allMatches(text).toList();
                count = matches.length;
                firstAt = matches.isEmpty ? -1 : matches.first.start;
              } else {
                final hay = caseSensitive ? text : text.toLowerCase();
                final needle = caseSensitive ? q : q.toLowerCase();
                count = needle.allMatches(hay).length;
                firstAt = hay.indexOf(needle);
              }
              if (count > 0) {
                total += count;
                final start = math.max(0, firstAt - 45);
                final end = math.min(text.length, firstAt + q.length + 65);
                final snippet = text
                    .substring(start, end)
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .trim();
                hits.add(_SearchHit(i, count, '…$snippet…'));
              }
            }
            setState(() {
              _searchQuery = q;
              _searchTotal = total;
            });
            setLocal(() {});
          }

          return _sheet(
            ctx,
            'Smart search',
            SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.62,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: ctrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: 'Search inside this PDF',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.arrow_forward),
                        onPressed: run,
                      ),
                    ),
                    onSubmitted: (_) => run(),
                  ),
                  Wrap(spacing: 8, children: [
                    FilterChip(
                      label: const Text('Case sensitive'),
                      selected: caseSensitive,
                      onSelected: (v) => setLocal(() => caseSensitive = v),
                    ),
                    FilterChip(
                      label: const Text('Regex'),
                      selected: useRegex,
                      onSelected: (v) => setLocal(() => useRegex = v),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  if (regexError != null)
                    Text(regexError!,
                        style: const TextStyle(color: Color(0xFFE63946)))
                  else if (searched)
                    Text(
                      total == 0
                          ? 'No matches found.'
                          : '$total highlight${total == 1 ? '' : 's'} on '
                              '${hits.length} page${hits.length == 1 ? '' : 's'}. '
                              'Matches are highlighted in Text reflow view.',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, color: kInk),
                    ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: hits.length,
                      itemBuilder: (_, i) {
                        final hit = hits[i];
                        return Card(
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: const Color(0xFFFFF3C4),
                              child: Text('${hit.count}',
                                  style: const TextStyle(
                                      color: Color(0xFF8A6D00),
                                      fontWeight: FontWeight.w800)),
                            ),
                            title: Text('Page ${hit.page + 1}'),
                            subtitle: Text(hit.snippet, maxLines: 2),
                            onTap: () {
                              Navigator.pop(ctx);
                              _jumpTo(hit.page);
                              showActionFeedback(
                                  context, FeedbackKind.page,
                                  message:
                                      '${hit.count} on page ${hit.page + 1}',
                                  big: false);
                            },
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ----- file info / share / print -----

  Future<void> _fileInfo() async {
    String title = '', author = '', creator = '', producer = '';
    try {
      final dynamic info = _doc!.documentInformation;
      title = '${info.title ?? ''}';
      author = '${info.author ?? ''}';
      creator = '${info.creator ?? ''}';
      producer = '${info.producer ?? ''}';
    } catch (_) {}
    final size = _pageCount > 0 ? _pages.first.size : Size.zero;
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('File information'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (k, v) in [
                ('Name', _name),
                if (title.trim().isNotEmpty) ('Title', title),
                if (author.trim().isNotEmpty) ('Author', author),
                if (creator.trim().isNotEmpty) ('Creator', creator),
                if (producer.trim().isNotEmpty) ('Producer', producer),
                ('Pages', '$_pageCount'),
                ('File size', _fmtBytes(_fileSize)),
                (
                  'First page size',
                  '${size.width.round()} × ${size.height.round()} pt'
                ),
                ('Password protected', _passwordUsed != null ? 'Yes' : 'No'),
                ('Unsaved edits', _edited ? 'Yes' : 'No'),
                if (_originalPath != null) ('Location', _originalPath!),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: RichText(
                    text: TextSpan(
                      style: const TextStyle(color: kInk, height: 1.4),
                      children: [
                        TextSpan(
                            text: '$k:  ',
                            style:
                                const TextStyle(fontWeight: FontWeight.w800)),
                        TextSpan(text: v),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<Uint8List> _currentBytesForOutput() async {
    if (_memorySafeMode || _bytes == null) {
      throw StateError(memorySafeActionMessage(
        action: 'exporting this PDF',
        large: _largeMode,
        locked: _lockedMode,
      ));
    }
    return _edited ? await _buildEditedBytes() : _bytes!;
  }

  Future<void> _share() async {
    try {
      if (_edited && _guardMemorySafe('sharing edited pages')) return;
      if (!_edited && _filePath != null) {
        // Share the original file directly; no whole-file copy.
        await Share.shareXFiles([XFile(_filePath!)], text: _name);
        return;
      }
      final bytes = await _currentBytesForOutput();
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${safeName(_baseName(_name))}.pdf');
      await file.writeAsBytes(bytes, flush: true);
      await Share.shareXFiles([XFile(file.path)], text: _name);
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  Future<void> _print() async {
    if (_guardMemorySafe('printing')) return;
    try {
      final bytes = await _currentBytesForOutput();
      showActionFeedback(context, FeedbackKind.print,
          message: 'Print preview', big: false);
      await Printing.layoutPdf(
          onLayout: (_) async => bytes, name: _baseName(_name));
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  // ----- read aloud (TTS) -----

  /// Styled lines of one page (font size + bold) so headings can be
  /// read like headings. Falls back to plain page text.
  List<TtsLine> _styledLines(int shownPage) {
    if (shownPage < 0 || shownPage >= _pageCount) return const [];
    final orig = _pages[shownPage].orig;
    if (orig == null) return const [];
    if (_doc != null) try {
      final lines = PdfTextExtractor(_doc!)
          .extractTextLines(startPageIndex: orig, endPageIndex: orig);
      final out = <TtsLine>[];
      for (final l in lines) {
        var bold = false;
        try {
          final dynamic d = l;
          final style = '${d.fontStyle ?? ''}'.toLowerCase();
          final name = '${d.fontName ?? ''}'.toLowerCase();
          bold = style.contains('bold') || name.contains('bold');
        } catch (_) {}
        out.add(TtsLine(l.text, fontSize: l.fontSize, bold: bold));
      }
      if (out.any((l) => l.text.trim().isNotEmpty)) return out;
    } catch (_) {}
    return [for (final l in _pageText(shownPage).split('\n')) TtsLine(l)];
  }

  Future<void> _speak(String text) async {
    await _speakLines([for (final l in text.split('\n')) TtsLine(l)]);
  }

  Future<void> _speakLines(List<TtsLine> lines) async {
    if (_smartTts.segmentCount(lines, forceHindi: _ttsHindi) == 0) {
      _toast(context, 'No text to read on this page');
      return;
    }
    await _smartTts.stop();
    _ttsStop = false;
    if (mounted) setState(() => _ttsPlaying = true);
    showActionFeedback(context, FeedbackKind.open,
        message: 'Reading aloud', big: false);
    await _smartTts.speakLines(lines,
        baseRate: _ttsRate, forceHindi: _ttsHindi);
    if (mounted) setState(() => _ttsPlaying = false);
  }

  Future<void> _speakAllPages() async {
    if (_guardMemorySafe('read aloud', allowLockedText: true)) return;
    final lines = <TtsLine>[];
    var chars = 0;
    for (var i = 0; i < _pageCount && chars < 60000; i++) {
      await _ensurePageText(i);
      final pageLines = _styledLines(i);
      lines.addAll(pageLines);
      lines.add(const TtsLine(''));
      chars += pageLines.fold(0, (a, l) => a + l.text.length);
      if (i % 8 == 7) await Future<void>.delayed(Duration.zero);
    }
    await _speakLines(lines);
  }

  Future<void> _ttsSheet() async {
    if (_guardMemorySafe('read aloud', allowLockedText: true)) return;
    await showModalBottomSheet<void>(
      context: context,
      shape: _sheetShape,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => _sheet(
          ctx,
          'Read aloud',
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: 8, children: [
                ChoiceChip(
                  label: const Text('Auto language (Hindi/English/other)'),
                  selected: _ttsHindi == null,
                  onSelected: (_) {
                    setState(() => _ttsHindi = null);
                    setLocal(() {});
                  },
                ),
                ChoiceChip(
                  label: const Text('English voice'),
                  selected: _ttsHindi == false,
                  onSelected: (_) {
                    setState(() => _ttsHindi = false);
                    setLocal(() {});
                  },
                ),
                ChoiceChip(
                  label: const Text('Hindi voice'),
                  selected: _ttsHindi == true,
                  onSelected: (_) {
                    setState(() => _ttsHindi = true);
                    setLocal(() {});
                  },
                ),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                const Text('Speed'),
                Expanded(
                  child: Slider(
                    value: _ttsRate,
                    min: 0.25,
                    max: 0.85,
                    divisions: 12,
                    label: _ttsRate.toStringAsFixed(2),
                    onChanged: (v) {
                      setState(() => _ttsRate = v);
                      setLocal(() {});
                    },
                  ),
                ),
                Text(_ttsRate.toStringAsFixed(2)),
              ]),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  () async {
                    await _ensurePageText(_current);
                    await _speakLines(_styledLines(_current));
                  }();
                },
                icon: const Icon(Icons.play_arrow),
                label: Text('Read current page (${_current + 1})'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  await _speakAllPages();
                },
                icon: const Icon(Icons.playlist_play),
                label: const Text('Read all pages'),
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () async {
                  _ttsStop = true;
                  await _smartTts.stop();
                  await _tts.stop();
                  if (mounted) setState(() => _ttsPlaying = false);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('Stop reading'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ----- word dictionary popup (reflow tap) -----

  Future<void> _wordPopup(String rawWord) async {
    final word = rawWord
        .toLowerCase()
        .replaceAll(RegExp(r'^[^a-z]+|[^a-z]+$'), '');
    if (word.isEmpty) return;
    final entry = _dictionary[word];
    if (!mounted) return;
    showActionFeedback(context, FeedbackKind.text, big: false);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Text(word,
              style: const TextStyle(
                  fontWeight: FontWeight.w800, color: kInk)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (entry != null) ...[
                Text('Hindi: ${entry.$1}',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(entry.$2, style: const TextStyle(height: 1.45)),
              ] else
                const Text(
                  'This word is not in the built-in offline dictionary '
                  '(about 200 common study words).',
                  style: TextStyle(height: 1.45, color: kMuted),
                ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                _tts.setLanguage('en-US');
                _tts.setSpeechRate(0.45);
                _tts.speak(word);
              },
              icon: const Icon(Icons.volume_up),
              label: const Text('Say it'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(80, 44)),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
    );
  }

  // ----- building the edited PDF (annotations burned in) -----

  PdfColor _pdfColor(int argb, {double alpha = 1}) {
    final c = Color(argb);
    return PdfColor(
      (c.r * 255).round(),
      (c.g * 255).round(),
      (c.b * 255).round(),
      (alpha * 255).round(),
    );
  }

  /// Normalised full-page point -> point on the cropped output page.
  Offset _toOut(_PageRef ref, Offset p) {
    final cs = ref.croppedSize;
    return Offset(
      (p.dx - ref.cropL) / (1 - ref.cropL - ref.cropR) * cs.width,
      (p.dy - ref.cropT) / (1 - ref.cropT - ref.cropB) * cs.height,
    );
  }

  Uint8List _prepareOverlayBytes(_OverlayImage im) {
    try {
      var decoded = img.decodeImage(im.bytes);
      if (decoded == null) return im.bytes;
      if (im.cropL + im.cropT + im.cropR + im.cropB > 0.001) {
        decoded = img.copyCrop(
          decoded,
          x: (im.cropL * decoded.width).round(),
          y: (im.cropT * decoded.height).round(),
          width: ((1 - im.cropL - im.cropR) * decoded.width).round(),
          height: ((1 - im.cropT - im.cropB) * decoded.height).round(),
        );
      }
      if (im.rotation % 360 != 0) {
        decoded = img.copyRotate(decoded, angle: im.rotation);
      }
      return Uint8List.fromList(img.encodeJpg(decoded, quality: 88));
    } catch (_) {
      return im.bytes;
    }
  }

  /// Serialised job for the background isolate (compute): burning
  /// 90-1000 pages must never block the UI thread.
  Map<String, dynamic> _editedJob() => {
        'src': _bytes,
        'watermark': AppSettings.watermarkOn.value,
        'watermarkText': AppSettings.watermarkText.value,
        'pages': [
          for (final r in _pages)
            {
              'orig': r.orig,
              'photo': r.photo,
              'w': r.size.width,
              'h': r.size.height,
              'rotation': r.rotation,
              'crop': [r.cropL, r.cropT, r.cropR, r.cropB],
            }
        ],
        'strokes': [for (final s in _strokes) s.toJson()],
        'notes': [for (final n in _notes) n.toJson()],
        'images': [
          for (final im in _images)
            {
              'page': im.page,
              'bytes': im.bytes,
              'x': im.x, 'y': im.y, 'w': im.w, 'h': im.h,
              'rotation': im.rotation,
              'crop': [im.cropL, im.cropT, im.cropR, im.cropB],
            }
        ],
      };

  Future<Uint8List> _buildEditedBytes() async {
    if (_memorySafeMode) {
      throw StateError(memorySafeActionMessage(
        action: 'saving edited pages',
        large: _largeMode,
        locked: _lockedMode,
      ));
    }
    if (_bytes == null) {
      await _prepareWorkingCopyAfterFirstPage(_name, _fileSize);
    }
    if (_bytes == null) {
      throw StateError(
          'The editing copy is still preparing. Please try again in a moment.');
    }
    return compute(_buildEditedJob, _editedJob());
  }

  // ----- save flows -----

  Future<bool> _saveOriginal() async {
    if (_guardMemorySafe('saving edited pages')) return false;
    final path = _originalPath;
    if (path == null || path.isEmpty) {
      _toast(context, 'Original location is not writable — saving a copy');
      return _saveCopy();
    }
    try {
      final bytes = await _buildEditedBytes();
      await writeToPickedLocation(path, bytes);
      // The edits are now part of the file: reload cleanly so overlays
      // are not drawn twice, and drop the persisted annotation copy.
      try {
        final p = await SharedPreferences.getInstance();
        await p.remove('reader_ann_$_fileKey');
      } catch (_) {}
      await _load(bytes, _name);
      if (mounted) {
        showActionFeedback(context, FeedbackKind.save,
            message: 'Saved in original');
      }
      return true;
    } catch (e) {
      if (mounted) {
        _toast(context,
            'Could not write the original file — please save a copy');
        await showError(context, e);
      }
      return false;
    }
  }

  Future<bool> _saveCopy() async {
    try {
      final suggested = '${safeName(_baseName(_name))}-edited';
      Uint8List? prepared;
      var originalSaved = false;
      final unavailable = _memorySafeMode
          ? memorySafeActionMessage(
              action: 'saving edited pages',
              large: _largeMode,
              locked: _lockedMode,
            )
          : null;
      // Sheet first frame immediately; edited rebuild starts behind it.
      final saved = await showSmartSaveSheet(
        context,
        prepareBytes: unavailable == null
            ? () async {
                prepared = await _buildEditedBytes();
                return prepared!;
              }
            : null,
        unavailableMessage: unavailable,
        onOriginalSaved: () => originalSaved = true,
        knownPages: _pageCount,
        knownFirstPageSize: _pages.isEmpty ? null : _pages.first.size,
        sourceSize: _fileSize > 0 ? _fileSize : null,
        defaultName: suggested,
        originalPath: _originalPath,
        initialWatermark: false,
      );
      if (saved && mounted) {
        if (originalSaved && prepared != null) {
          try {
            final p = await SharedPreferences.getInstance();
            await p.remove('reader_ann_$_fileKey');
          } catch (_) {}
          await _load(prepared!, _name);
        } else {
          setState(() => _edited = false);
        }
      }
      return saved;
    } catch (e) {
      if (mounted) await showError(context, e);
      return false;
    }
  }

  Future<void> _saveDialog() async {
    // Save tap goes straight to the full Save & Share sheet.
    // Original/Copy choice lives inside that sheet.
    await _saveCopy();
  }

  Future<void> _handleBack() async {
    // Single-page mode was opened by tapping a page in the scroll list:
    // back first returns to continuous scroll at the current page.
    if (_singleFromScroll) {
      await _exitToReading();
      return;
    }
    if (!_edited) {
      Navigator.pop(context);
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('Unsaved changes'),
        content: const Text(
            'You edited this PDF. Save before leaving?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard',
                  style: TextStyle(color: Color(0xFFE63946)))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'copy'),
              child: const Text('Save Copy')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(120, 48)),
            onPressed: () => Navigator.pop(ctx, 'original'),
            child: const Text('Save Original'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == 'cancel') return;
    if (choice == 'discard') {
      Navigator.pop(context);
    } else if (choice == 'copy') {
      if (await _saveCopy() && mounted) Navigator.pop(context);
    } else if (choice == 'original') {
      if (await _saveOriginal() && mounted) Navigator.pop(context);
    }
  }

  // ----- scaffold -----

  @override
  Widget build(BuildContext context) {
    final hasDoc = _hasDocument;
    final landscape = _isLandscape;
    if (_wasLandscape != landscape) {
      final first = _wasLandscape == null;
      _wasLandscape = landscape;
      // First build in portrait needs no change; rotation (or opening
      // already in landscape) switches layout + chrome after this frame.
      if (!first || landscape) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _onOrientationChanged(landscape));
      }
    }
    return PopScope(
      canPop: !_edited && !_singleFromScroll,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawer: hasDoc ? _drawer() : null,
        appBar: !_chromeShown
            ? null
            : AppBar(
          titleSpacing: 0,
          title: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (hasDoc) ...[
              if (_editMode || _layout != _LayoutMode.smooth)
                IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                  tooltip: 'Back to reading',
                  icon: const Icon(Icons.menu_book),
                  onPressed: _exitToReading,
                ),
              IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                tooltip: 'Undo',
                icon: const Icon(Icons.undo),
                onPressed: _undoStack.isEmpty ? null : _undo,
              ),
              IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                tooltip: 'Redo',
                icon: const Icon(Icons.redo),
                onPressed: _redoStack.isEmpty ? null : _redo,
              ),
              IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                tooltip: 'Add photo on this page',
                icon: const Icon(Icons.add_photo_alternate_outlined),
                onPressed: _addImageToPage,
              ),
              IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                tooltip: 'Rotate page 90°',
                icon: const Icon(Icons.rotate_right),
                onPressed: _rotateCurrentPage,
              ),
              IconButton(
                  constraints:
                      const BoxConstraints(minWidth: 38, minHeight: 48),
                  padding: EdgeInsets.zero,
                tooltip: 'Crop page',
                icon: const Icon(Icons.crop),
                onPressed: _cropPageDialog,
              ),
              PopupMenuButton<String>(
                tooltip: 'More',
                padding: const EdgeInsets.symmetric(horizontal: 7),
                // 3-dot me sab rahega. Additional Feature ke andar
                // bahar (top/bottom/3-dot/settings) wale repeat nahi hain.
                onSelected: (v) {
                  switch (v) {
                    case 'features':
                      _featureHub();
                      break;
                    case 'speedread':
                      _speedReading();
                      break;
                    case 'autoscroll':
                      _autoPlaying ? _stopAutoScroll() : _startAutoScroll();
                      break;
                    case 'focus':
                      setState(() => _focusRuler = !_focusRuler);
                      _saveFeaturePrefs();
                      break;
                    case 'bookmark':
                      _addBookmark();
                      break;
                    case 'search':
                      _searchSheet();
                      break;
                    case 'open':
                      _pickPdf();
                      break;
                    case 'save':
                      _saveDialog();
                      break;
                    case 'share':
                      _share();
                      break;
                    case 'print':
                      _print();
                      break;
                    case 'info':
                      _fileInfo();
                      break;
                    case 'settings':
                      _settingsSheet();
                      break;
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                      value: 'features',
                      child: ListTile(
                          leading: Icon(Icons.auto_awesome),
                          title: Text('Additional Feature'))),
                  PopupMenuItem(
                      value: 'speedread',
                      child: ListTile(
                          leading: Icon(Icons.speed),
                          title: Text('Speed Reading'))),
                  PopupMenuItem(
                      value: 'autoscroll',
                      child: ListTile(
                          leading: Icon(Icons.play_circle_outline),
                          title: Text('Auto-scroll on/off'))),
                  PopupMenuItem(
                      value: 'focus',
                      child: ListTile(
                          leading: Icon(Icons.horizontal_rule),
                          title: Text('Focus ruler on/off'))),
                  PopupMenuDivider(),
                  PopupMenuItem(
                      value: 'bookmark',
                      child: ListTile(
                          leading: Icon(Icons.bookmark_border),
                          title: Text('Bookmark this page'))),
                  PopupMenuItem(
                      value: 'search',
                      child: ListTile(
                          leading: Icon(Icons.search),
                          title: Text('Search in PDF'))),
                  PopupMenuItem(
                      value: 'open',
                      child: ListTile(
                          leading: Icon(Icons.folder_open),
                          title: Text('Open another PDF'))),
                  PopupMenuItem(
                      value: 'save',
                      child: ListTile(
                          leading: Icon(Icons.save),
                          title: Text('Save…'))),
                  PopupMenuItem(
                      value: 'share',
                      child: ListTile(
                          leading: Icon(Icons.share),
                          title: Text('Share'))),
                  PopupMenuItem(
                      value: 'print',
                      child: ListTile(
                          leading: Icon(Icons.print),
                          title: Text('Print'))),
                  PopupMenuItem(
                      value: 'info',
                      child: ListTile(
                          leading: Icon(Icons.info_outline),
                          title: Text('File information'))),
                  PopupMenuItem(
                      value: 'settings',
                      child: ListTile(
                          leading: Icon(Icons.tune),
                          title: Text('Reader settings'))),
                ],
              ),
            ],
          ],
          bottom: hasDoc
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(4),
                  child: LinearProgressIndicator(
                    value: _progress,
                    minHeight: 4,
                    backgroundColor: const Color(0xFFE8DFF5),
                    color: kPrimary,
                  ),
                )
              : null,
        ),
        body: PastelBackground(
          child: Stack(
            children: [
              Positioned.fill(
                child: Focus(
                  autofocus: true,
                  onKeyEvent: (node, event) {
                    if (!_keyboardNav || event is! KeyDownEvent) {
                      return KeyEventResult.ignored;
                    }
                    final k = event.logicalKey;
                    if (k == LogicalKeyboardKey.arrowRight ||
                        k == LogicalKeyboardKey.pageDown ||
                        k == LogicalKeyboardKey.space) {
                      if (_current < _pageCount - 1) _jumpTo(_current + 1);
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.arrowLeft ||
                        k == LogicalKeyboardKey.pageUp) {
                      if (_current > 0) _jumpTo(_current - 1);
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.home) {
                      _jumpTo(0);
                      return KeyEventResult.handled;
                    }
                    if (k == LogicalKeyboardKey.end) {
                      _jumpTo(_pageCount - 1);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: ColorFiltered(
                    colorFilter: _featureFilter(),
                    child: _body(),
                  ),
                ),
              ),
              ..._featureOverlays(hasDoc),
              if (_brightness < 0.999)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Container(
                      color: Colors.black
                          .withValues(alpha: (1 - _brightness) * 0.75),
                    ),
                  ),
                ),
              if (hasDoc && !_chromeShown)
                Positioned(
                  right: 14,
                  bottom: 14,
                  child: GestureDetector(
                    onTap: _toggleChrome,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text('${_current + 1} / $_pageCount',
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5)),
                    ),
                  ),
                ),
            ],
          ),
        ),
        bottomNavigationBar: hasDoc && _chromeShown
            ? SafeArea(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_layout == _LayoutMode.autoScroll || _autoPlaying)
                      Container(
                        margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              tooltip:
                                  _autoPlaying ? 'Pause' : 'Auto-scroll',
                              icon: Icon(_autoPlaying
                                  ? Icons.pause_circle
                                  : Icons.play_circle),
                              onPressed: () => _autoPlaying
                                  ? _stopAutoScroll()
                                  : _startAutoScroll(),
                            ),
                            const Text('Speed'),
                            Expanded(
                              child: Slider(
                                value: _autoSpeed.clamp(5, 300),
                                min: 5,
                                max: 300,
                                divisions: 59,
                                label: '${_autoSpeed.round()} px/s',
                                onChanged: (v) {
                                  setState(() => _autoSpeed = v);
                                  _saveFeaturePrefs();
                                },
                              ),
                            ),
                            Text('${_autoSpeed.round()}'),
                          ],
                        ),
                      ),
                    if (_cropMode) _cropBar(),
                    if (!_cropMode &&
                        (_selectedStroke != null || _selectedNote != null))
                      _selectedObjectBar(),
                    if (!_cropMode && _selectedImage != null)
                      _selectedImageBar(),
                    if (!_cropMode && (_editMode || _tool != _Tool.none))
                      _annotationBar(),
                    Container(
                      margin: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(22),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.10),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'Previous page',
                            icon: const Icon(Icons.chevron_left),
                            onPressed: _current > 0
                                ? () => _jumpTo(_current - 1)
                                : null,
                          ),
                          TextButton(
                            style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 2), minimumSize: const Size(0, 42), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                            onPressed: _pageJumpDialog,
                            child: Text(
                              '${_current + 1} / $_pageCount · '
                              '${(_progress * 100).round()}%',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, color: kInk, fontSize: 14),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'Next page',
                            icon: const Icon(Icons.chevron_right),
                            onPressed: _current < _pageCount - 1
                                ? () => _jumpTo(_current + 1)
                                : null,
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'Annotate',
                            icon: Icon(Icons.draw,
                                color: _editMode ? kPrimary : null),
                            onPressed: () {
                              if (!_editMode) {
                                _useEditLayout();
                                setState(() {
                                  _tool = _Tool.pen;
                                  _clearSelection();
                                });
                              } else {
                                _exitToReading();
                              }
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'Add page after this page',
                            icon: const Icon(Icons.note_add_outlined),
                            onPressed: () => _insertPageMenu(_current),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: _ttsPlaying
                                ? 'Stop reading'
                                : 'Read aloud',
                            icon: Icon(_ttsPlaying
                                ? Icons.stop_circle
                                : Icons.volume_up),
                            onPressed: () async {
                              if (_ttsPlaying) {
                                _ttsStop = true;
                                await _smartTts.stop();
                                await _tts.stop();
                                if (mounted) {
                                  setState(() => _ttsPlaying = false);
                                }
                              } else {
                                _ttsSheet();
                              }
                            },
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'View and layout',
                            icon: const Icon(Icons.tune),
                            onPressed: _settingsSheet,
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 36, minHeight: 42),
                            iconSize: 23,
                            tooltip: 'Save',
                            icon: Badge(
                              isLabelVisible: _edited,
                              smallSize: 8,
                              child: const Icon(Icons.save_outlined),
                            ),
                            onPressed: _saveDialog,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            : null,
      ),
    );
  }
}


// ---------------------------------------------------------------------------
// Background job (compute isolate): burn edits into a new PDF.
// Top-level + plain maps only, so it can run off the UI thread.
// ---------------------------------------------------------------------------


/// Background job: insert ONE blank/photo page into the existing PDF.
/// No whole-document rebuild, so this stays fast on big scans.

/// Background isolate: extract words for speed reading / stats.
List<String> _extractWordsJob((Uint8List, int, int) args) {
  final doc = PdfDocument(inputBytes: args.$1);
  try {
    final start = args.$2.clamp(0, doc.pages.count - 1);
    final end = args.$3.clamp(start, doc.pages.count - 1);
    final text = PdfTextExtractor(doc)
        .extractText(startPageIndex: start, endPageIndex: end);
    return cleanExtractedText(text)
        .split(RegExp(r'\s+'))
        .where((w) => w.trim().isNotEmpty)
        .take(60000)
        .toList();
  } finally {
    doc.dispose();
  }
}

Future<Uint8List> _insertPageJob(Map<String, dynamic> job) async {
  final src = job['src'] as Uint8List;
  final index = (job['index'] as num).toInt();
  final w = (job['w'] as num).toDouble();
  final h = (job['h'] as num).toDouble();
  final photo = job['photo'] as Uint8List?;
  final doc = PdfDocument(inputBytes: src);
  try {
    doc.pageSettings.size = Size(w, h);
    doc.pageSettings.margins.all = 0;
    doc.pages.insert(index.clamp(0, doc.pages.count));
    if (photo != null) {
      final page = doc.pages[index.clamp(0, doc.pages.count - 1)];
      final cs = page.size;
      var bytes = photo;
      var pw = cs.width, ph = cs.height;
      final decoded = img.decodeImage(photo);
      if (decoded != null && decoded.width > 0 && decoded.height > 0) {
        final scale =
            math.min(cs.width / decoded.width, cs.height / decoded.height);
        pw = decoded.width * scale;
        ph = decoded.height * scale;
        // PdfBitmap only takes JPEG/PNG: normalise everything to JPEG.
        bytes = Uint8List.fromList(img.encodeJpg(decoded, quality: 90));
      }
      page.graphics.drawRectangle(
          brush: PdfSolidBrush(PdfColor(255, 255, 255)),
          bounds: Rect.fromLTWH(0, 0, cs.width, cs.height));
      page.graphics.drawImage(PdfBitmap(bytes),
          Rect.fromLTWH((cs.width - pw) / 2, (cs.height - ph) / 2, pw, ph));
    }
    return Uint8List.fromList(await doc.save());
  } finally {
    doc.dispose();
  }
}

Future<Uint8List> _buildEditedJob(Map<String, dynamic> job) async {
  final srcBytes = job['src'] as Uint8List?;
  final src = srcBytes == null ? null : PdfDocument(inputBytes: srcBytes);
  final out = PdfDocument();
  final pages = (job['pages'] as List).cast<Map<String, dynamic>>();
  final strokes = (job['strokes'] as List).cast<Map<String, dynamic>>();
  final notes = (job['notes'] as List).cast<Map<String, dynamic>>();
  final images = (job['images'] as List).cast<Map<String, dynamic>>();

  PdfColor colorOf(int argb) => PdfColor(
        (argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);

  for (var i = 0; i < pages.length; i++) {
    final r = pages[i];
    final size = Size((r['w'] as num).toDouble(), (r['h'] as num).toDouble());
    final crop = (r['crop'] as List).cast<num>();
    final cL = crop[0].toDouble(), cT = crop[1].toDouble();
    final cR = crop[2].toDouble(), cB = crop[3].toDouble();
    final cs = Size(size.width * (1 - cL - cR), size.height * (1 - cT - cB));
    Offset toOut(double x, double y) => Offset(
          (x - cL) / (1 - cL - cR) * cs.width,
          (y - cT) / (1 - cT - cB) * cs.height,
        );
    final section = out.sections!.add();
    section.pageSettings.size = cs;
    section.pageSettings.margins.all = 0;
    final page = section.pages.add();
    final g = page.graphics;
    final orig = r['orig'] as int?;
    final photo = r['photo'] as Uint8List?;
    if (orig != null && src != null) {
      g.drawPdfTemplate(src.pages[orig].createTemplate(),
          Offset(-cL * size.width, -cT * size.height), size);
    } else if (photo != null) {
      g.drawRectangle(
          brush: PdfSolidBrush(PdfColor(255, 255, 255)),
          bounds: Rect.fromLTWH(0, 0, cs.width, cs.height));
      final decoded = img.decodeImage(photo);
      var w = cs.width, h = cs.height;
      if (decoded != null && decoded.width > 0 && decoded.height > 0) {
        final scale =
            math.min(cs.width / decoded.width, cs.height / decoded.height);
        w = decoded.width * scale;
        h = decoded.height * scale;
      }
      g.drawImage(PdfBitmap(photo),
          Rect.fromLTWH((cs.width - w) / 2, (cs.height - h) / 2, w, h));
    }
    for (final im in images.where((e) => e['page'] == i)) {
      var bytes = im['bytes'] as Uint8List;
      try {
        var decoded = img.decodeImage(bytes);
        final ic = (im['crop'] as List).cast<num>();
        if (decoded != null &&
            ic.fold<double>(0, (a, b) => a + b.toDouble()) > 0.001) {
          decoded = img.copyCrop(decoded,
              x: (ic[0] * decoded.width).round(),
              y: (ic[1] * decoded.height).round(),
              width: ((1 - ic[0] - ic[2]) * decoded.width).round(),
              height: ((1 - ic[1] - ic[3]) * decoded.height).round());
        }
        final rot = (im['rotation'] as num).toInt() % 360;
        if (decoded != null && rot != 0) {
          decoded = img.copyRotate(decoded, angle: rot);
        }
        if (decoded != null) {
          bytes = Uint8List.fromList(img.encodeJpg(decoded, quality: 88));
        }
      } catch (_) {}
      final x = (im['x'] as num).toDouble(), y = (im['y'] as num).toDouble();
      final tl = toOut(x, y);
      final br = toOut(x + (im['w'] as num).toDouble(),
          y + (im['h'] as num).toDouble());
      g.drawImage(PdfBitmap(bytes),
          Rect.fromLTWH(tl.dx, tl.dy, br.dx - tl.dx, br.dy - tl.dy));
    }
    for (final s in strokes.where((e) => e['p'] == i)) {
      final pts = ((s['pts'] as List))
          .map((e) => toOut((e[0] as num).toDouble(), (e[1] as num).toDouble()))
          .toList();
      if (pts.length < 2) continue;
      final tool = '${s['t']}';
      final widthPt =
          math.max(0.6, (s['w'] as num).toDouble() * cs.width);
      final translucent = tool == 'highlighter' || tool == 'highlight';
      if (translucent) g.setTransparency(0.38);
      try {
        final pen =
            PdfPen(colorOf((s['c'] as num).toInt()), width: widthPt);
        switch (tool) {
          case 'pen':
          case 'highlighter':
            for (var k = 1; k < pts.length; k++) {
              g.drawLine(pen, pts[k - 1], pts[k]);
            }
            break;
          case 'line':
          case 'underline':
          case 'strikethrough':
            g.drawLine(pen, pts[0], pts[1]);
            break;
          case 'arrow':
            g.drawLine(pen, pts[0], pts[1]);
            final angle =
                math.atan2(pts[1].dy - pts[0].dy, pts[1].dx - pts[0].dx);
            for (final spread in [2.65, -2.65]) {
              g.drawLine(
                  pen,
                  pts[1],
                  Offset(pts[1].dx + 12 * math.cos(angle + spread),
                      pts[1].dy + 12 * math.sin(angle + spread)));
            }
            break;
          case 'rect':
            g.drawRectangle(pen: pen, bounds: Rect.fromPoints(pts[0], pts[1]));
            break;
          case 'highlight':
            g.drawRectangle(
                brush: PdfSolidBrush(colorOf((s['c'] as num).toInt())),
                bounds: Rect.fromPoints(pts[0], pts[1]));
            break;
          case 'circle':
            g.drawEllipse(Rect.fromPoints(pts[0], pts[1]), pen: pen);
            break;
        }
      } finally {
        if (translucent) g.setTransparency(1);
      }
    }
    for (final n in notes.where((e) => e['p'] == i)) {
      final at = toOut(
          (n['x'] as num).toDouble(), (n['y'] as num).toDouble());
      final boxW = math.min(180.0, cs.width - at.dx - 6);
      if (boxW < 60) continue;
      g.drawRectangle(
          brush: PdfSolidBrush(PdfColor(255, 241, 168)),
          pen: PdfPen(PdfColor(214, 178, 0), width: 0.8),
          bounds: Rect.fromLTWH(at.dx, at.dy, boxW, 54));
      g.drawString('${n['t']}',
          PdfStandardFont(PdfFontFamily.helvetica, 9),
          brush: PdfSolidBrush(PdfColor(80, 64, 0)),
          bounds: Rect.fromLTWH(at.dx + 5, at.dy + 4, boxW - 10, 46));
    }
    page.rotation = switch ((r['rotation'] as num).toInt() % 360) {
      90 => PdfPageRotateAngle.rotateAngle90,
      180 => PdfPageRotateAngle.rotateAngle180,
      270 => PdfPageRotateAngle.rotateAngle270,
      _ => PdfPageRotateAngle.rotateAngle0,
    };
  }
  if (job['watermark'] == true) {
    for (var i = 0; i < out.pages.count; i++) {
      final page = out.pages[i];
      final g = page.graphics;
      final size = page.getClientSize();
      g.save();
      g.translateTransform(size.width / 2, size.height / 2);
      g.rotateTransform(-35);
      g.setTransparency(0.12);
      g.drawString(job['watermarkText'] as String? ?? 'SHUBHAM KUMAWAT',
          PdfStandardFont(PdfFontFamily.helvetica, 42,
              style: PdfFontStyle.bold),
          brush: PdfSolidBrush(PdfColor(128, 128, 128)),
          bounds: Rect.fromLTWH(-size.width / 2, -30, size.width, 60),
          format: PdfStringFormat(alignment: PdfTextAlignment.center));
      g.restore();
    }
  }
  final bytes = Uint8List.fromList(await out.save());
  out.dispose();
  src?.dispose();
  return bytes;
}

// ---------------------------------------------------------------------------
// Stroke painter (screen overlay; same shapes are burned in on save)
// ---------------------------------------------------------------------------


// ---------------------------------------------------------------------------
// Zoomable page + sharp re-render
// ---------------------------------------------------------------------------

/// Page image that keeps showing the previous (lower-DPI) render while a
/// sharper one loads, then swaps — no white flash / spinner on zoom.
class _RasterImage extends StatefulWidget {
  final Future<Uint8List?> future;
  final Future<Uint8List?>? placeholderFuture;
  final int decodeWidth;
  const _RasterImage(
      {required this.future, this.placeholderFuture, this.decodeWidth = 1200});
  @override
  State<_RasterImage> createState() => _RasterImageState();
}

class _RasterImageState extends State<_RasterImage> {
  Uint8List? _png;
  Uint8List? _placeholder;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _listen(widget.future);
    final ph = widget.placeholderFuture;
    if (ph != null) {
      ph.catchError((_) => null).then((png) {
        if (mounted && png != null && _png == null) {
          setState(() => _placeholder = png);
        }
      });
    }
  }

  @override
  void didUpdateWidget(_RasterImage old) {
    super.didUpdateWidget(old);
    if (old.future != widget.future) _listen(widget.future);
  }

  void _listen(Future<Uint8List?> f) {
    f.catchError((_) => null).then((png) {
      if (!mounted || f != widget.future) return;
      setState(() {
        if (png != null) {
          _png = png;
          _failed = false;
        } else if (_png == null) {
          _failed = true;
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_png != null) {
      return Image.memory(_png!,
          fit: BoxFit.fill,
          gaplessPlayback: true,
          cacheWidth: widget.decodeWidth);
    }
    if (_placeholder != null) {
      // Instant low-res page; sharp render swaps in when ready.
      return Image.memory(_placeholder!,
          fit: BoxFit.fill, gaplessPlayback: true, cacheWidth: 360);
    }
    return Container(
      color: Colors.white,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: _failed
          ? const Text('Could not render this page',
              textAlign: TextAlign.center, style: TextStyle(color: kMuted))
          : const SizedBox.shrink(),
    );
  }
}

/// Pinch zoom + double-tap zoom + pan-when-zoomed for one PDF page.
///
/// - At scale 1, panning is OFF so PageView swipe / list scroll work.
/// - Zoomed in, panning is ON and the parent locks page-turning.
/// - While a pen/tool is active ([locked]) zoom and pan are both OFF:
///   the page stays still and only the ink moves.
/// - Zooming raises the render DPI in tiers (140 -> 180 -> 220 -> 240),
///   so the page is re-rendered sharp instead of a blurry upscale. The
///   old render stays on screen until the sharp one is ready.
class _ZoomablePage extends StatefulWidget {
  final double aspect; // width / height as displayed
  final bool fit; // fit whole page in viewport vs natural height
  final bool locked; // drawing tool active
  final ValueChanged<bool>? onZoomChanged;
  final VoidCallback? onTap; // scroll list: tap page -> single-page mode
  final Widget Function(double dpi) builder;
  const _ZoomablePage({
    super.key,
    required this.aspect,
    required this.fit,
    required this.locked,
    required this.builder,
    this.onZoomChanged,
    this.onTap,
  });
  @override
  State<_ZoomablePage> createState() => _ZoomablePageState();
}

class _ZoomablePageState extends State<_ZoomablePage>
    with SingleTickerProviderStateMixin {
  final _ctrl = TransformationController();
  late final AnimationController _anim;
  Animation<Matrix4>? _animMatrix;
  double _scale = 1;
  double _dpi = 110;
  Offset _doubleTapPos = Offset.zero;
  // Raw-pointer pinch/pan. InteractiveViewer got stuck zoomed because
  // panEnabled toggled mid-gesture and its scale recognizer lost the
  // arena to the parent scroll/page view on pinch-out. A Listener
  // never competes: 2 fingers always pinch (in AND out), 1 finger
  // pans only while zoomed, otherwise parent scroll/swipe wins.
  final Map<int, Offset> _pointers = {};
  double _pinchStartDist = 0;
  Matrix4 _pinchStartMatrix = Matrix4.identity();
  Offset _pinchStartFocal = Offset.zero;
  Offset? _panLast;
  Size _box = Size.zero;

  static double _dpiFor(double scale) {
    if (scale > 3.0) return 220;
    if (scale > 2.0) return 190;
    if (scale > 1.3) return 150;
    return 110;
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 260))
      ..addListener(() {
        final m = _animMatrix?.value;
        if (m != null) _ctrl.value = m;
      });
    _ctrl.addListener(_onTransform);
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTransform);
    _ctrl.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _onTransform() {
    final scale = _ctrl.value.getMaxScaleOnAxis();
    final zoomed = scale > 1.05;
    final wasZoomed = _scale > 1.05;
    // Ask for a sharper render as soon as a tier is crossed (the old
    // image stays visible until it arrives), and drop back at scale 1.
    final wantDpi = _dpiFor(scale);
    if (mounted &&
        wantDpi != _dpi &&
        (wantDpi > _dpi || scale <= 1.05)) {
      setState(() => _dpi = wantDpi);
    }
    _scale = scale;
    if (zoomed != wasZoomed) widget.onZoomChanged?.call(zoomed);
  }

  Matrix4 _clamped(Matrix4 m) {
    final s = m.getMaxScaleOnAxis();
    var tx = m.getTranslation().x;
    var ty = m.getTranslation().y;
    if (s <= 1) {
      tx = _box.width * (1 - s) / 2;
      ty = _box.height * (1 - s) / 2;
    } else {
      tx = tx.clamp(_box.width * (1 - s), 0.0);
      ty = ty.clamp(_box.height * (1 - s), 0.0);
    }
    return Matrix4.identity()
      ..setEntry(0, 0, s)
      ..setEntry(1, 1, s)
      ..setEntry(0, 3, tx)
      ..setEntry(1, 3, ty);
  }

  void _animateTo(Matrix4 target) {
    // CRASH FIX: this used to call itself -> infinite recursion ->
    // StackOverflow on every normal touch release (scale ~1), which
    // killed the app as soon as the user scrolled to page 2.
    if (!mounted) return;
    // Already at the target (normal scroll touch): do nothing.
    if ((_ctrl.value.getMaxScaleOnAxis() -
                target.getMaxScaleOnAxis())
            .abs() <
        0.001) {
      _ctrl.value = target;
      return;
    }
    _animMatrix = Matrix4Tween(begin: _ctrl.value, end: target)
        .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOut));
    _anim.forward(from: 0);
  }

  void _pointerDown(PointerDownEvent e) {
    if (widget.locked) return;
    _anim.stop();
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStartDist = (pts[0] - pts[1]).distance;
      _pinchStartFocal = (pts[0] + pts[1]) / 2;
      _pinchStartMatrix = _ctrl.value.clone();
      _panLast = null;
    } else if (_pointers.length == 1 && _scale > 1.02) {
      _panLast = e.localPosition;
    }
  }

  void _pointerMove(PointerMoveEvent e) {
    if (widget.locked || !_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length >= 2 && _pinchStartDist > 0) {
      final pts = _pointers.values.take(2).toList();
      final dist = (pts[0] - pts[1]).distance;
      final focal = (pts[0] + pts[1]) / 2;
      final startScale = _pinchStartMatrix.getMaxScaleOnAxis();
      // Allow pinching below 1 (to 0.85) so zoom-out always responds;
      // it snaps back to fit on release.
      final want = (startScale * dist / _pinchStartDist).clamp(0.85, 5.0);
      final ratio = want / startScale;
      final m = Matrix4.identity()
        ..translate(focal.dx, focal.dy)
        ..scale(ratio)
        ..translate(-_pinchStartFocal.dx, -_pinchStartFocal.dy)
        ..multiply(_pinchStartMatrix);
      _ctrl.value = _clamped(m);
    } else if (_pointers.length == 1 && _panLast != null) {
      // Normal one-finger pan in any direction (zoom lock removed).
      final delta = e.localPosition - _panLast!;
      _panLast = e.localPosition;
      final m = _ctrl.value.clone()
        ..setEntry(0, 3, _ctrl.value.getTranslation().x + delta.dx)
        ..setEntry(1, 3, _ctrl.value.getTranslation().y + delta.dy);
      _ctrl.value = _clamped(m);
    }
  }

  void _pointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length == 1 && _scale > 1.02) {
      _panLast = _pointers.values.first;
    } else {
      _panLast = null;
    }
    // Snap back to fit only if actually off-fit (pinched below 1 or
    // barely zoomed). A plain scroll/swipe touch ends at scale 1 and
    // must not trigger anything.
    if (_pointers.isEmpty && _scale < 1.08 && (_scale - 1).abs() > 0.001) {
      _animateTo(Matrix4.identity());
    }
  }

  void _doubleTap(Size viewport) {
    if (widget.locked) return;
    final Matrix4 target;
    if (_scale > 1.05) {
      target = Matrix4.identity();
    } else {
      const s = 2.5;
      // Keep the tapped point under the finger: t = (1 - s) * p,
      // clamped so the page cannot be thrown off-screen.
      final tx = ((1 - s) * _doubleTapPos.dx)
          .clamp(viewport.width * (1 - s), 0.0);
      final ty = ((1 - s) * _doubleTapPos.dy)
          .clamp(viewport.height * (1 - s), 0.0);
      target = Matrix4.identity()
        ..setEntry(0, 0, s)
        ..setEntry(1, 1, s)
        ..setEntry(0, 3, tx)
        ..setEntry(1, 3, ty);
    }
    _animMatrix = Matrix4Tween(begin: _ctrl.value, end: target)
        .animate(CurvedAnimation(parent: _anim, curve: Curves.easeOut));
    _anim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (ctx, cons) {
        final vw = cons.maxWidth;
        final double pageW;
        final double pageH;
        final double boxH;
        if (widget.fit) {
          boxH = cons.maxHeight.isFinite ? cons.maxHeight : vw / widget.aspect;
          pageW = math.min(vw, boxH * widget.aspect);
          pageH = pageW / widget.aspect;
        } else {
          pageW = vw;
          pageH = vw / widget.aspect;
          boxH = pageH;
        }
        _box = Size(vw, boxH);
        return SizedBox(
          width: vw,
          height: boxH,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            // Single tap (scroll list only). It waits out the double-tap
            // window, so double-tap zoom still wins; a tap while zoomed
            // in or while writing does nothing.
            onTap: widget.onTap == null || widget.locked
                ? null
                : () {
                    if (_scale <= 1.05) widget.onTap!();
                  },
            onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
            onDoubleTap: () => _doubleTap(Size(vw, boxH)),
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _pointerDown,
              onPointerMove: _pointerMove,
              onPointerUp: _pointerUp,
              onPointerCancel: _pointerUp,
              child: ClipRect(
                child: ValueListenableBuilder<Matrix4>(
                  valueListenable: _ctrl,
                  builder: (_, matrix, child) =>
                      Transform(transform: matrix, child: child),
                  child: SizedBox(
                    width: vw,
                    height: boxH,
                    child: Center(
                      child: SizedBox(
                        width: pageW,
                        height: pageH,
                        child: widget.builder(_dpi),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}


class _CropGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.55)
      ..strokeWidth = 1;
    for (final f in [1 / 3, 2 / 3]) {
      canvas.drawLine(Offset(size.width * f, 0),
          Offset(size.width * f, size.height), paint);
      canvas.drawLine(Offset(0, size.height * f),
          Offset(size.width, size.height * f), paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _StrokePainter extends CustomPainter {
  final List<_Stroke> strokes;
  final int livePage;
  final ValueNotifier<_Stroke?> liveListenable;
  final ValueNotifier<int> liveTick;
  _StrokePainter({
    required this.strokes,
    required this.livePage,
    required this.liveListenable,
    required this.liveTick,
  }) : super(repaint: Listenable.merge([liveListenable, liveTick]));

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      _draw(canvas, size, s);
    }
    final live = liveListenable.value;
    if (live != null && live.page == livePage) _draw(canvas, size, live);
  }

  void _draw(Canvas canvas, Size size, _Stroke s) {
    if (s.pts.length < 2) return;
    final pts = s.pts
        .map((p) => Offset(p.dx * size.width, p.dy * size.height))
        .toList();
    final color = Color(s.color);
    final paint = Paint()
      ..color = (s.tool == _Tool.highlighter || s.tool == _Tool.highlight)
          ? color.withValues(alpha: 0.38)
          : color
      ..strokeWidth = math.max(1.2, s.width * size.width)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    switch (s.tool) {
      case _Tool.pen:
      case _Tool.highlighter:
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (final p in pts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, paint);
        break;
      case _Tool.line:
      case _Tool.underline:
      case _Tool.strikethrough:
        canvas.drawLine(pts[0], pts[1], paint);
        break;
      case _Tool.arrow:
        canvas.drawLine(pts[0], pts[1], paint);
        final angle = math.atan2(pts[1].dy - pts[0].dy, pts[1].dx - pts[0].dx);
        const head = 14.0;
        for (final spread in [2.65, -2.65]) {
          canvas.drawLine(
            pts[1],
            Offset(pts[1].dx + head * math.cos(angle + spread),
                pts[1].dy + head * math.sin(angle + spread)),
            paint,
          );
        }
        break;
      case _Tool.rect:
        canvas.drawRect(Rect.fromPoints(pts[0], pts[1]), paint);
        break;
      case _Tool.highlight:
        canvas.drawRect(Rect.fromPoints(pts[0], pts[1]),
            paint..style = PaintingStyle.fill);
        break;
      case _Tool.circle:
        canvas.drawOval(Rect.fromPoints(pts[0], pts[1]), paint);
        break;
      case _Tool.none:
      case _Tool.eraser:
      case _Tool.sticky:
        break;
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) =>
      old.strokes.length != strokes.length || old.livePage != livePage;
}

// ---------------------------------------------------------------------------
// Built-in offline English -> Hindi dictionary (common study words).
// Value: (Hindi meaning, simple English definition).
// ---------------------------------------------------------------------------

const Map<String, (String, String)> _dictionary = {
  'ability': ('योग्यता', 'the power or skill to do something'),
  'about': ('के बारे में', 'on the subject of; approximately'),
  'above': ('ऊपर', 'higher than something'),
  'accept': ('स्वीकार करना', 'to agree to take or receive'),
  'according': ('के अनुसार', 'as stated by someone or something'),
  'account': ('खाता / विवरण', 'a record of money; a description'),
  'achieve': ('प्राप्त करना', 'to succeed in doing something'),
  'across': ('आर-पार', 'from one side to the other'),
  'action': ('कार्रवाई', 'something that is done'),
  'activity': ('गतिविधि', 'something a person does'),
  'actually': ('वास्तव में', 'in fact; really'),
  'add': ('जोड़ना', 'to put together; to increase'),
  'address': ('पता', 'where someone lives; to speak to'),
  'administration': ('प्रशासन', 'management of an organisation'),
  'admit': ('मानना', 'to agree that something is true'),
  'advance': ('आगे बढ़ना', 'to move forward; progress'),
  'advantage': ('लाभ', 'a good or useful quality'),
  'affect': ('प्रभाव डालना', 'to influence or change'),
  'afraid': ('डरा हुआ', 'feeling fear'),
  'again': ('फिर से', 'once more'),
  'against': ('के विरुद्ध', 'in opposition to'),
  'age': ('उम्र', 'how old someone or something is'),
  'agent': ('प्रतिनिधि', 'a person who acts for another'),
  'agree': ('सहमत होना', 'to have the same opinion'),
  'agreement': ('समझौता', 'an arrangement between people'),
  'agriculture': ('कृषि', 'farming'),
  'allow': ('अनुमति देना', 'to permit'),
  'almost': ('लगभग', 'very nearly'),
  'alone': ('अकेला', 'without other people'),
  'along': ('के साथ-साथ', 'moving beside or with'),
  'already': ('पहले से', 'before now'),
  'also': ('भी', 'in addition'),
  'although': ('हालाँकि', 'in spite of the fact that'),
  'always': ('हमेशा', 'at all times'),
  'among': ('के बीच', 'in the middle of a group'),
  'amount': ('राशि / मात्रा', 'a quantity of something'),
  'analysis': ('विश्लेषण', 'detailed examination of something'),
  'ancient': ('प्राचीन', 'very old; from long ago'),
  'angle': ('कोण', 'space between two lines meeting at a point'),
  'animal': ('जानवर', 'a living creature that is not a plant'),
  'answer': ('उत्तर', 'a reply to a question'),
  'appear': ('दिखाई देना', 'to become visible'),
  'apply': ('लागू करना / आवेदन करना', 'to put to use; to request formally'),
  'approach': ('दृष्टिकोण / पहुँचना', 'a way of dealing with; to come near'),
  'area': ('क्षेत्र', 'a region or surface space'),
  'argument': ('तर्क', 'a reason given for or against'),
  'army': ('सेना', 'military force of a country'),
  'around': ('आस-पास', 'on all sides; approximately'),
  'arrive': ('पहुँचना', 'to reach a place'),
  'article': ('लेख / वस्तु', 'a piece of writing; an object'),
  'artist': ('कलाकार', 'a person who makes art'),
  'ask': ('पूछना', 'to put a question'),
  'atom': ('परमाणु', 'the smallest unit of an element'),
  'attempt': ('प्रयास', 'an effort to do something'),
  'attention': ('ध्यान', 'careful watching or listening'),
  'author': ('लेखक', 'a writer of a book'),
  'available': ('उपलब्ध', 'able to be used or obtained'),
  'average': ('औसत', 'typical; mean value'),
  'avoid': ('बचना', 'to keep away from'),
  'aware': ('जानकार', 'knowing about something'),
  'balance': ('संतुलन', 'equal weight on both sides'),
  'basic': ('मूलभूत', 'forming the base; simple'),
  'basis': ('आधार', 'the foundation of something'),
  'battle': ('लड़ाई', 'a fight between armies'),
  'beautiful': ('सुंदर', 'pleasing to look at'),
  'because': ('क्योंकि', 'for the reason that'),
  'become': ('बनना', 'to start to be'),
  'before': ('पहले', 'earlier than'),
  'begin': ('शुरू करना', 'to start'),
  'behaviour': ('व्यवहार', 'the way someone acts'),
  'believe': ('विश्वास करना', 'to think something is true'),
  'belong': ('संबंधित होना', 'to be the property or part of'),
  'below': ('नीचे', 'lower than'),
  'benefit': ('फ़ायदा', 'an advantage or profit'),
  'besides': ('के अलावा', 'in addition to'),
  'between': ('के बीच', 'in the space separating two things'),
  'beyond': ('से परे', 'further than'),
  'biology': ('जीव विज्ञान', 'the study of living things'),
  'border': ('सीमा', 'the edge or boundary'),
  'borrow': ('उधार लेना', 'to take and return later'),
  'bottom': ('तल / नीचे', 'the lowest part'),
  'branch': ('शाखा', 'part of a tree; a division'),
  'brave': ('बहादुर', 'not afraid'),
  'bridge': ('पुल', 'structure over a river or road'),
  'bright': ('चमकदार', 'giving much light; intelligent'),
  'bring': ('लाना', 'to carry to a place'),
  'broad': ('चौड़ा', 'wide'),
  'brother': ('भाई', 'a male sibling'),
  'build': ('बनाना', 'to construct'),
  'business': ('व्यवसाय', 'trade or commerce'),
  'calculate': ('गणना करना', 'to work out a number'),
  'capital': ('राजधानी / पूँजी', 'main city; money for business'),
  'careful': ('सावधान', 'taking care to avoid mistakes'),
  'carry': ('ले जाना', 'to hold and move something'),
  'cause': ('कारण', 'reason something happens'),
  'cell': ('कोशिका', 'smallest unit of living things'),
  'century': ('शताब्दी', 'a period of 100 years'),
  'certain': ('निश्चित', 'sure; particular'),
  'challenge': ('चुनौती', 'a difficult task or problem'),
  'chance': ('मौका', 'an opportunity; possibility'),
  'change': ('बदलाव', 'to become different'),
  'chapter': ('अध्याय', 'a section of a book'),
  'character': ('चरित्र / पात्र', 'personality; a person in a story'),
  'charge': ('शुल्क / आरोप', 'a price; an accusation'),
  'chemical': ('रसायन', 'a substance used in chemistry'),
  'chemistry': ('रसायन विज्ञान', 'study of substances and reactions'),
  'choice': ('पसंद / चुनाव', 'an act of choosing'),
  'choose': ('चुनना', 'to pick from options'),
  'circle': ('वृत्त', 'a round shape'),
  'citizen': ('नागरिक', 'a member of a country'),
  'civilization': ('सभ्यता', 'an advanced society and culture'),
  'claim': ('दावा', 'to say something is true or yours'),
  'class': ('कक्षा / वर्ग', 'a group of students; a category'),
  'clear': ('स्पष्ट', 'easy to see or understand'),
  'climate': ('जलवायु', 'weather pattern of a region'),
  'close': ('बंद करना / निकट', 'to shut; near'),
  'collect': ('इकट्ठा करना', 'to gather together'),
  'college': ('महाविद्यालय', 'an institution for higher study'),
  'colour': ('रंग', 'red, blue, green etc.'),
  'combine': ('मिलाना', 'to join together'),
  'common': ('सामान्य', 'usual; shared by many'),
  'community': ('समुदाय', 'people living in one area'),
  'company': ('कंपनी / साथ', 'a business; being with others'),
  'compare': ('तुलना करना', 'to examine similarities and differences'),
  'complete': ('पूर्ण', 'whole; finished'),
  'complex': ('जटिल', 'made of many parts; complicated'),
  'compose': ('रचना करना', 'to write or create'),
  'compound': ('यौगिक', 'a substance made of elements'),
  'computer': ('कंप्यूटर', 'an electronic machine for data'),
  'concentration': ('एकाग्रता / सांद्रता', 'focused attention; amount in a solution'),
  'concept': ('अवधारणा', 'an idea'),
  'conclude': ('निष्कर्ष निकालना', 'to finish; to decide after thought'),
  'condition': ('स्थिति / शर्त', 'state of something; a requirement'),
  'conduct': ('संचालन करना', 'to organise and carry out'),
  'conference': ('सम्मेलन', 'a formal meeting'),
  'conflict': ('संघर्ष', 'a serious disagreement or fight'),
  'connect': ('जोड़ना', 'to join together'),
  'conscious': ('चेतन / जागरूक', 'awake and aware'),
  'consider': ('विचार करना', 'to think carefully about'),
  'consist': ('से मिलकर बनना', 'to be made up of'),
  'constant': ('स्थिर / निरंतर', 'not changing; continuous'),
  'constitution': ('संविधान', 'the basic laws of a country'),
  'construct': ('निर्माण करना', 'to build'),
  'contain': ('शामिल होना', 'to have inside'),
  'continue': ('जारी रखना', 'to keep doing'),
  'control': ('नियंत्रण', 'power to direct or manage'),
  'convert': ('बदलना', 'to change form'),
  'correct': ('सही', 'free from error'),
  'cost': ('लागत', 'price of something'),
  'council': ('परिषद', 'a group that manages or advises'),
  'country': ('देश', 'a nation and its land'),
  'course': ('पाठ्यक्रम / मार्ग', 'a set of lessons; a path'),
  'create': ('बनाना / सृजन करना', 'to make something new'),
  'culture': ('संस्कृति', 'customs and arts of a society'),
  'current': ('वर्तमान / धारा', 'present time; flow of water or electricity'),
  'curve': ('वक्र', 'a bent line'),
  'custom': ('रीति-रिवाज', 'a traditional practice'),
  'damage': ('नुकसान', 'harm to something'),
  'danger': ('खतरा', 'possibility of harm'),
  'data': ('आँकड़े', 'facts and information'),
  'decide': ('निर्णय लेना', 'to make a choice'),
  'decision': ('निर्णय', 'a choice made'),
  'declare': ('घोषणा करना', 'to announce officially'),
  'decrease': ('घटना / कमी', 'to become smaller'),
  'define': ('परिभाषित करना', 'to explain the meaning'),
  'definition': ('परिभाषा', 'statement of meaning'),
  'degree': ('डिग्री / मात्रा', 'unit of angle or temperature; a level'),
  'demand': ('माँग', 'a strong request; need for goods'),
  'democracy': ('लोकतंत्र', 'government by the people'),
  'density': ('घनत्व', 'mass per unit volume'),
  'depend': ('निर्भर होना', 'to rely on'),
  'describe': ('वर्णन करना', 'to say what something is like'),
  'desert': ('रेगिस्तान', 'a dry sandy region'),
  'design': ('रूपरेखा / डिज़ाइन', 'a plan or drawing'),
  'detail': ('विवरण', 'a small part or fact'),
  'determine': ('निर्धारित करना', 'to find out exactly; to decide'),
  'develop': ('विकसित करना', 'to grow or improve'),
  'development': ('विकास', 'growth and progress'),
  'device': ('उपकरण', 'a tool or machine'),
  'diagram': ('आरेख', 'a drawing explaining something'),
  'difference': ('अंतर', 'way things are not the same'),
  'difficult': ('कठिन', 'hard to do or understand'),
  'direction': ('दिशा', 'the way something points or moves'),
  'discover': ('खोजना', 'to find something new'),
  'discuss': ('चर्चा करना', 'to talk about in detail'),
  'disease': ('बीमारी', 'an illness'),
  'distance': ('दूरी', 'space between two points'),
  'divide': ('बाँटना', 'to split into parts'),
  'document': ('दस्तावेज़', 'a written record'),
  'during': ('के दौरान', 'throughout a period'),
  'earth': ('पृथ्वी', 'our planet; soil'),
  'economy': ('अर्थव्यवस्था', 'system of money and trade'),
  'education': ('शिक्षा', 'teaching and learning'),
  'effect': ('प्रभाव', 'a result or change caused'),
  'effort': ('प्रयास', 'energy used to do something'),
  'either': ('या तो / कोई भी', 'one or the other'),
  'election': ('चुनाव', 'choosing leaders by voting'),
  'electric': ('विद्युत', 'powered by electricity'),
  'element': ('तत्व', 'a basic substance; a part'),
  'energy': ('ऊर्जा', 'power to do work'),
  'engine': ('इंजन', 'machine that produces power'),
  'environment': ('पर्यावरण', 'natural surroundings'),
  'equal': ('बराबर', 'the same in amount or value'),
  'equation': ('समीकरण', 'mathematical statement of equality'),
  'especially': ('विशेष रूप से', 'particularly'),
  'essential': ('आवश्यक', 'absolutely necessary'),
  'establish': ('स्थापित करना', 'to set up firmly'),
  'estimate': ('अनुमान', 'an approximate calculation'),
  'event': ('घटना', 'something that happens'),
  'evidence': ('प्रमाण', 'facts that prove something'),
  'exact': ('सटीक', 'precise and correct'),
  'example': ('उदाहरण', 'a thing that shows a rule'),
  'except': ('के सिवाय', 'not including'),
  'exchange': ('आदान-प्रदान', 'giving and receiving in return'),
  'exercise': ('अभ्यास / व्यायाम', 'practice; physical activity'),
  'exist': ('अस्तित्व होना', 'to be real or present'),
  'expect': ('उम्मीद करना', 'to think something will happen'),
  'experience': ('अनुभव', 'knowledge gained by doing'),
  'experiment': ('प्रयोग', 'a scientific test'),
  'explain': ('समझाना', 'to make clear'),
  'express': ('व्यक्त करना', 'to show thoughts or feelings'),
  'factor': ('कारक', 'something that influences a result'),
  'factory': ('कारखाना', 'a building where goods are made'),
  'fail': ('असफल होना', 'to not succeed'),
  'famous': ('प्रसिद्ध', 'known by many people'),
  'feature': ('विशेषता', 'an important part or quality'),
  'figure': ('आकृति / अंक', 'a shape; a number'),
  'final': ('अंतिम', 'last'),
  'finance': ('वित्त', 'management of money'),
  'force': ('बल', 'strength or power; push or pull'),
  'foreign': ('विदेशी', 'from another country'),
  'forest': ('जंगल', 'a large area of trees'),
  'form': ('रूप / प्रपत्र', 'shape; a document to fill'),
  'formula': ('सूत्र', 'a mathematical or chemical rule'),
  'fraction': ('भिन्न', 'a part of a whole number'),
  'freedom': ('स्वतंत्रता', 'being free'),
  'frequency': ('आवृत्ति', 'how often something happens'),
  'function': ('कार्य', 'purpose or job of something'),
  'future': ('भविष्य', 'time yet to come'),
  'general': ('सामान्य', 'common; not specific'),
  'generate': ('उत्पन्न करना', 'to produce'),
  'geometry': ('ज्यामिति', 'mathematics of shapes and space'),
  'government': ('सरकार', 'people who rule a country'),
  'gravity': ('गुरुत्वाकर्षण', 'force pulling objects to earth'),
  'growth': ('वृद्धि', 'increase in size or number'),
  'habit': ('आदत', 'something done regularly'),
  'health': ('स्वास्थ्य', 'condition of the body'),
  'history': ('इतिहास', 'study of past events'),
  'however': ('हालाँकि / परंतु', 'but; nevertheless'),
  'human': ('मानव', 'a person; relating to people'),
  'identify': ('पहचानना', 'to recognise who or what'),
  'imagine': ('कल्पना करना', 'to form a picture in mind'),
  'important': ('महत्वपूर्ण', 'of great value or effect'),
  'improve': ('सुधारना', 'to make better'),
  'include': ('शामिल करना', 'to have as part of whole'),
  'increase': ('वृद्धि', 'to become larger'),
  'independent': ('स्वतंत्र', 'free from control of others'),
  'indicate': ('संकेत देना', 'to point out or show'),
  'industry': ('उद्योग', 'making goods in factories'),
  'influence': ('प्रभाव', 'power to affect others'),
  'information': ('जानकारी', 'facts and knowledge'),
  'instead': ('के बजाय', 'in place of'),
  'instrument': ('यंत्र', 'a tool for a purpose'),
  'interest': ('रुचि / ब्याज', 'curiosity; money paid on a loan'),
  'introduce': ('परिचय कराना', 'to present for first time'),
  'invention': ('आविष्कार', 'something newly created'),
  'knowledge': ('ज्ञान', 'information and understanding'),
  'language': ('भाषा', 'words used to communicate'),
  'law': ('कानून', 'a rule made by government'),
  'level': ('स्तर', 'a position on a scale'),
  'library': ('पुस्तकालय', 'a place with books to read'),
  'liquid': ('द्रव', 'a substance that flows like water'),
  'literature': ('साहित्य', 'books and written works'),
  'machine': ('मशीन', 'a device that does work'),
  'major': ('मुख्य / बड़ा', 'important or large'),
  'manage': ('प्रबंधन करना', 'to control or organise'),
  'material': ('सामग्री / पदार्थ', 'substance things are made of'),
  'matter': ('पदार्थ / मामला', 'physical substance; a subject'),
  'measure': ('मापना', 'to find size or amount'),
  'method': ('विधि', 'a way of doing something'),
  'mixture': ('मिश्रण', 'things mixed together'),
  'modern': ('आधुनिक', 'of present time'),
  'molecule': ('अणु', 'smallest unit of a compound'),
  'motion': ('गति', 'movement'),
  'movement': ('आंदोलन / गति', 'act of moving; a campaign'),
  'natural': ('प्राकृतिक', 'from nature, not artificial'),
  'necessary': ('आवश्यक', 'needed'),
  'notice': ('सूचना / ध्यान देना', 'an announcement; to observe'),
  'number': ('संख्या', 'a count or amount'),
  'observe': ('निरीक्षण करना', 'to watch carefully'),
  'obtain': ('प्राप्त करना', 'to get'),
  'occur': ('घटित होना', 'to happen'),
  'opinion': ('राय', 'a personal view'),
  'opportunity': ('अवसर', 'a good chance'),
  'organise': ('संगठित करना', 'to arrange in order'),
  'origin': ('उत्पत्ति', 'the beginning or source'),
  'particular': ('विशेष', 'specific; special'),
  'pattern': ('प्रतिरूप', 'a repeated design or order'),
  'percent': ('प्रतिशत', 'parts out of a hundred'),
  'period': ('अवधि / काल', 'a length of time'),
  'permanent': ('स्थायी', 'lasting forever'),
  'permit': ('अनुमति', 'official permission'),
  'physical': ('भौतिक / शारीरिक', 'relating to body or matter'),
  'physics': ('भौतिक विज्ञान', 'study of matter and energy'),
  'planet': ('ग्रह', 'a large body orbiting a star'),
  'plant': ('पौधा / संयंत्र', 'living green organism; a factory'),
  'policy': ('नीति', 'a plan of action by government'),
  'political': ('राजनीतिक', 'relating to government and politics'),
  'pollution': ('प्रदूषण', 'making air or water dirty'),
  'population': ('जनसंख्या', 'number of people in a place'),
  'position': ('स्थिति / पद', 'place; a job or rank'),
  'possible': ('संभव', 'able to happen'),
  'power': ('शक्ति', 'ability to do work or control'),
  'practice': ('अभ्यास', 'doing repeatedly to improve'),
  'prepare': ('तैयार करना', 'to make ready'),
  'present': ('वर्तमान / प्रस्तुत करना', 'now; to show or give'),
  'pressure': ('दबाव', 'force applied on a surface'),
  'prevent': ('रोकना', 'to stop from happening'),
  'primary': ('प्राथमिक', 'first or most important'),
  'principle': ('सिद्धांत', 'a basic rule or law'),
  'problem': ('समस्या', 'a difficulty to solve'),
  'process': ('प्रक्रिया', 'series of steps to a result'),
  'produce': ('उत्पादन करना', 'to make or create'),
  'product': ('उत्पाद', 'something made to sell'),
  'progress': ('प्रगति', 'forward movement or improvement'),
  'property': ('संपत्ति / गुण', 'things owned; a quality'),
  'protect': ('रक्षा करना', 'to keep safe'),
  'prove': ('सिद्ध करना', 'to show something is true'),
  'provide': ('प्रदान करना', 'to give or supply'),
  'public': ('सार्वजनिक', 'for all people'),
  'purpose': ('उद्देश्य', 'reason for doing something'),
  'quality': ('गुणवत्ता', 'how good something is'),
  'quantity': ('मात्रा', 'an amount'),
  'question': ('प्रश्न', 'something asked'),
  'quickly': ('जल्दी से', 'fast'),
  'ratio': ('अनुपात', 'relation between two amounts'),
  'reaction': ('प्रतिक्रिया / अभिक्रिया', 'response; chemical change'),
  'reason': ('कारण', 'why something happens'),
  'receive': ('प्राप्त करना', 'to get something given'),
  'recent': ('हाल का', 'happening not long ago'),
  'recognise': ('पहचानना', 'to know again'),
  'record': ('अभिलेख', 'written information kept'),
  'reduce': ('कम करना', 'to make smaller'),
  'reference': ('संदर्भ', 'mention of a source'),
  'region': ('क्षेत्र', 'an area of land'),
  'regular': ('नियमित', 'happening at fixed times'),
  'relation': ('संबंध', 'connection between things'),
  'religion': ('धर्म', 'belief and worship'),
  'remain': ('बचे रहना', 'to stay; to be left'),
  'remember': ('याद रखना', 'to keep in mind'),
  'remove': ('हटाना', 'to take away'),
  'represent': ('प्रतिनिधित्व करना', 'to stand for'),
  'require': ('आवश्यकता होना', 'to need'),
  'research': ('शोध', 'careful study to find facts'),
  'resource': ('संसाधन', 'a useful supply'),
  'respect': ('सम्मान', 'admiration and polite regard'),
  'responsible': ('जिम्मेदार', 'having duty for something'),
  'result': ('परिणाम', 'outcome of something'),
  'revolution': ('क्रांति', 'great change in society'),
  'river': ('नदी', 'a large natural stream'),
  'rule': ('नियम', 'an instruction to follow'),
  'science': ('विज्ञान', 'study of the natural world'),
  'scientist': ('वैज्ञानिक', 'a person who studies science'),
  'section': ('भाग', 'a part of something'),
  'select': ('चयन करना', 'to choose carefully'),
  'sentence': ('वाक्य', 'a group of words expressing a thought'),
  'separate': ('अलग', 'not together'),
  'series': ('श्रृंखला', 'things in a row or order'),
  'several': ('कई', 'more than two but not many'),
  'shape': ('आकार', 'form of an object'),
  'share': ('साझा करना', 'to give part to others'),
  'similar': ('समान', 'almost the same'),
  'simple': ('सरल', 'easy; not complex'),
  'situation': ('परिस्थिति', 'conditions at a time'),
  'society': ('समाज', 'people living together in a community'),
  'soil': ('मिट्टी', 'top layer of earth for plants'),
  'solution': ('समाधान / विलयन', 'answer to a problem; liquid mixture'),
  'source': ('स्रोत', 'where something comes from'),
  'space': ('अंतरिक्ष / स्थान', 'empty area; outer space'),
  'special': ('विशेष', 'different from usual'),
  'species': ('प्रजाति', 'a group of similar living things'),
  'specific': ('विशिष्ट', 'clearly defined; particular'),
  'speed': ('गति', 'how fast something moves'),
  'square': ('वर्ग', 'shape with four equal sides'),
  'standard': ('मानक', 'a level of quality'),
  'statement': ('कथन', 'something said or written'),
  'structure': ('संरचना', 'way parts are arranged'),
  'student': ('विद्यार्थी', 'a person who studies'),
  'subject': ('विषय', 'a topic of study'),
  'substance': ('पदार्थ', 'a material with properties'),
  'success': ('सफलता', 'achieving a goal'),
  'suggest': ('सुझाव देना', 'to put forward an idea'),
  'supply': ('आपूर्ति', 'amount available to use'),
  'support': ('समर्थन', 'help or backing'),
  'surface': ('सतह', 'outer side of something'),
  'symbol': ('प्रतीक', 'a sign representing something'),
  'system': ('प्रणाली', 'set of connected parts'),
  'teacher': ('शिक्षक', 'a person who teaches'),
  'technology': ('प्रौद्योगिकी', 'applied science and machines'),
  'temperature': ('तापमान', 'how hot or cold something is'),
  'theory': ('सिद्धांत', 'an explanation based on evidence'),
  'therefore': ('इसलिए', 'for that reason'),
  'through': ('के माध्यम से', 'from one end to the other'),
  'together': ('एक साथ', 'with each other'),
  'tradition': ('परंपरा', 'custom passed through generations'),
  'triangle': ('त्रिभुज', 'shape with three sides'),
  'understand': ('समझना', 'to know the meaning'),
  'unit': ('इकाई', 'a single standard amount'),
  'universe': ('ब्रह्मांड', 'all space and everything in it'),
  'university': ('विश्वविद्यालय', 'institution for higher education'),
  'useful': ('उपयोगी', 'helpful for a purpose'),
  'value': ('मूल्य', 'worth of something'),
  'various': ('विभिन्न', 'of many different kinds'),
  'velocity': ('वेग', 'speed in a direction'),
  'village': ('गाँव', 'a small community in countryside'),
  'volume': ('आयतन', 'space occupied by something'),
  'water': ('पानी', 'liquid essential for life'),
  'weight': ('वजन', 'how heavy something is'),
  'whether': ('चाहे / क्या', 'expressing a choice or doubt'),
  'whole': ('पूरा', 'complete; entire'),
  'within': ('के भीतर', 'inside'),
  'without': ('के बिना', 'not having'),
  'wonder': ('आश्चर्य', 'feeling of amazement'),
  'writer': ('लेखक', 'a person who writes'),
};
