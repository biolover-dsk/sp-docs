import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:printing/printing.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'feedback.dart';
import 'part5.dart' show pickPdf;
import 'permissions.dart';
import 'smart_save.dart'
    show
        showSmartSaveSheet,
        compressPdfBytes,
        estimateCompressedSize,
        formatFileSize;
import 'text_clean.dart';
import 'theme.dart';
import 'utils.dart' show copyPagesRotatedChunked, safeName, watermarkText;

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

void _celebrate(BuildContext context, FeedbackKind kind,
    {String? message, bool big = true}) {
  if (context.mounted) {
    showActionFeedback(context, kind, message: message, big: big);
  }
}

const _palette = <Color>[
  Color(0xFF2D2440),
  Color(0xFF066CFF),
  Color(0xFFE63946),
  Color(0xFF00B4A2),
  Color(0xFF9B5DE5),
  Color(0xFFFF8A3D),
  Color(0xFFF15BB5),
  Colors.white,
];

PdfColor _pdfColor(Color c) =>
    PdfColor((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());

PdfFontFamily _family(String name) => switch (name) {
      'Times' => PdfFontFamily.timesRoman,
      'Courier' => PdfFontFamily.courier,
      _ => PdfFontFamily.helvetica,
    };

/// Syncfusion standard fonts take a single style flag, so bold wins over
/// italic; underline is drawn as a line by callers that need it.
PdfStandardFont _font(String family, double size,
        {bool bold = false, bool italic = false}) =>
    PdfStandardFont(_family(family), size,
        style: bold
            ? PdfFontStyle.bold
            : italic
                ? PdfFontStyle.italic
                : PdfFontStyle.regular);

String _baseOf(String? name, String fallback) => safeName(
    (name ?? fallback).replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''));

Widget _colorRow(Color selected, ValueChanged<Color> onPick) => Wrap(
      spacing: 10,
      children: [
        for (final c in _palette)
          GestureDetector(
            onTap: () => onPick(c),
            child: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: c,
                shape: BoxShape.circle,
                border: Border.all(
                    color: selected == c ? kPrimary : const Color(0xFFD8D0EA),
                    width: selected == c ? 3 : 1),
              ),
              child: selected == c
                  ? Icon(Icons.check,
                      size: 18,
                      color: c == Colors.white ? kInk : Colors.white)
                  : null,
            ),
          ),
      ],
    );

Widget _sliderRow(String label, double value, double min, double max,
        ValueChanged<double> onChanged,
        {String? display, VoidCallback? onStart, VoidCallback? onEnd}) =>
    Row(children: [
      SizedBox(
          width: 92,
          child: Text(label,
              style: const TextStyle(fontWeight: FontWeight.w700))),
      Expanded(
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChangeStart: onStart == null ? null : (_) => onStart(),
          onChangeEnd: onEnd == null ? null : (_) => onEnd(),
          onChanged: onChanged,
        ),
      ),
      SizedBox(
          width: 52,
          child: Text(display ?? value.round().toString(),
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w800))),
    ]);

Widget _label(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(text,
          style: const TextStyle(
              fontWeight: FontWeight.w800, color: kInk, fontSize: 15)),
    );

/// Base state for editors that work on an existing PDF: picking, page
/// preview rendering (Printing.raster), undo/redo snapshots and saving
/// through the Smart Save sheet.
abstract class _ProPdfState<T extends StatefulWidget> extends State<T> {
  Uint8List? bytes;
  String? name;
  String? originalPath;
  int total = 0;
  int pageIndex = 0;
  List<Size> pageSizes = [];
  final Map<int, Uint8List> _thumbs = {};
  bool busy = false;
  bool _controlsOpen = true; // collapsible bottom sheet
  bool _fullScreen = false; // big full-screen editable preview

  String get title;
  String get fallbackBase;
  bool get initialWatermark => true;
  bool get supportsHistory => false;
  String encodeState() => '';
  void decodeState(String s) {}
  void onPicked() {}

  final List<String> _undoStack = [];
  final List<String> _redoStack = [];

  /// Call BEFORE mutating state.
  void pushHistory() {
    if (!supportsHistory) return;
    _undoStack.add(encodeState());
    if (_undoStack.length > 60) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(encodeState());
    decodeState(_undoStack.removeLast());
    _celebrate(context, FeedbackKind.tap, big: false);
    setState(() {});
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(encodeState());
    decodeState(_redoStack.removeLast());
    _celebrate(context, FeedbackKind.tap, big: false);
    setState(() {});
  }

  Size get pagePtSize =>
      pageSizes.isEmpty ? PdfPageSize.a4 : pageSizes[pageIndex];

  void initSource(Uint8List? b, String? n, String? path) {
    if (b == null) return;
    try {
      final doc = PdfDocument(inputBytes: b);
      bytes = b;
      name = n;
      originalPath = path;
      total = doc.pages.count;
      pageSizes = [for (var i = 0; i < total; i++) doc.pages[i].size];
      doc.dispose();
      loadThumb();
    } catch (_) {
      bytes = null;
    }
  }

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    try {
      final b = await f.readAsBytes();
      final doc = PdfDocument(inputBytes: b);
      final count = doc.pages.count;
      final sizes = [for (var i = 0; i < count; i++) doc.pages[i].size];
      doc.dispose();
      if (count == 0) throw 'This PDF has no pages. Try another file.';
      setState(() {
        bytes = b;
        name = f.name;
        originalPath = f.path.isNotEmpty && File(f.path).existsSync()
            ? f.path
            : null;
        total = count;
        pageSizes = sizes;
        pageIndex = 0;
        _thumbs.clear();
        _undoStack.clear();
        _redoStack.clear();
      });
      onPicked();
      await loadThumb();
      if (mounted) {
        _celebrate(context, FeedbackKind.add, message: '$total pages ready');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  Future<void> loadThumb() async {
    if (bytes == null) return;
    final page = pageIndex;
    if (_thumbs.containsKey(page)) return;
    try {
      await for (final raster
          in Printing.raster(bytes!, pages: [page], dpi: 175)) {
        final png = await raster.toPng();
        if (mounted) setState(() => _thumbs[page] = png);
      }
    } catch (_) {
      // Preview failure should not block editing.
    }
  }

  void goToPage(int i) {
    if (i < 0 || i >= total || i == pageIndex) return;
    _celebrate(context, FeedbackKind.page, big: false);
    setState(() => pageIndex = i);
    loadThumb();
  }

  Widget pickerCard() => Card(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: ListTile(
          leading:
              const Icon(Icons.picture_as_pdf, color: Colors.red, size: 32),
          title: Text(name ?? 'Choose a PDF',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
              name == null ? 'Tap to pick a file' : '$total pages'),
          trailing: const Icon(Icons.folder_open),
          onTap: busy ? null : pick,
        ),
      );

  Widget pageNav() {
    if (total <= 1) return const SizedBox.shrink();
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      IconButton(
          icon: const Icon(Icons.chevron_left),
          onPressed: pageIndex == 0 ? null : () => goToPage(pageIndex - 1)),
      Text('Page ${pageIndex + 1} / $total',
          style: const TextStyle(fontWeight: FontWeight.w800)),
      IconButton(
          icon: const Icon(Icons.chevron_right),
          onPressed:
              pageIndex >= total - 1 ? null : () => goToPage(pageIndex + 1)),
    ]);
  }

  /// Live page preview. [overlay] receives the preview size and the
  /// points-to-pixels scale; gesture callbacks receive normalised
  /// 0..1 page coordinates.
  Widget pagePreview({
    Widget Function(Size preview, double scale)? overlay,
    void Function(Offset norm)? onTap,
    void Function(Offset norm)? onPanStart,
    void Function(Offset norm)? onPanUpdate,
    VoidCallback? onPanEnd,
  }) {
    if (bytes == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Choose a PDF to start editing.\nYour changes preview live here.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, fontSize: 16)),
        ),
      );
    }
    final thumb = _thumbs[pageIndex];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Center(
        child: AspectRatio(
          aspectRatio: pagePtSize.width / pagePtSize.height,
          child: Card(
            clipBehavior: Clip.antiAlias,
            margin: EdgeInsets.zero,
            child: LayoutBuilder(builder: (ctx, cons) {
              final size = Size(cons.maxWidth, cons.maxHeight);
              Offset norm(Offset local) => Offset(
                    (local.dx / size.width).clamp(0.0, 1.0),
                    (local.dy / size.height).clamp(0.0, 1.0),
                  );
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown:
                    onTap == null ? null : (d) => onTap(norm(d.localPosition)),
                onPanStart: onPanStart == null
                    ? null
                    : (d) => onPanStart(norm(d.localPosition)),
                onPanUpdate: onPanUpdate == null
                    ? null
                    : (d) => onPanUpdate(norm(d.localPosition)),
                onPanEnd: onPanEnd == null ? null : (_) => onPanEnd(),
                child: Stack(fit: StackFit.expand, children: [
                  if (thumb != null)
                    Image.memory(thumb, fit: BoxFit.fill)
                  else
                    const Center(child: CircularProgressIndicator()),
                  if (overlay != null)
                    overlay(size, size.width / pagePtSize.width),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.white.withValues(alpha: 0.92),
                      shape: const CircleBorder(),
                      elevation: 2,
                      child: IconButton(
                        tooltip: _fullScreen
                            ? 'Exit full screen'
                            : 'Full-screen editor',
                        icon: Icon(_fullScreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen),
                        onPressed: () =>
                            setState(() => _fullScreen = !_fullScreen),
                      ),
                    ),
                  ),
                ]),
              );
            }),
          ),
        ),
      ),
    );
  }

  /// Copies every page, lets [apply] draw on the result, then opens the
  /// Smart Save sheet. Returns true when the user saved/shared.
  Future<bool> saveWith(void Function(PdfDocument out) apply,
      {required String suffix}) async {
    if (bytes == null || busy) return false;
    final source = bytes!;
    setState(() => busy = true);
    try {
      // Sheet first; page copy runs behind it in chunks.
      return await showSmartSaveSheet(
        context,
        prepareBytes: () async {
          final src = PdfDocument(inputBytes: source);
          final out = PdfDocument();
          try {
            await copyPagesRotatedChunked(
              src,
              out,
              List.generate(src.pages.count, (i) => i),
              const {},
            );
            apply(out);
            return Uint8List.fromList(await out.save());
          } finally {
            src.dispose();
            out.dispose();
          }
        },
        sourceSize: source.length,
        defaultName: '${_baseOf(name, fallbackBase)}-$suffix',
        originalPath: originalPath,
        initialWatermark: initialWatermark,
      );
    } catch (e) {
      if (mounted) await showError(context, e);
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget editorScaffold({
    required Widget preview,
    required List<Widget> controls,
    required String saveLabel,
    required VoidCallback? onSave,
    IconData saveIcon = Icons.save,
  }) {
    // Collapsible bottom sheet: preview stays BIG, controls fold away.
    Widget controlsSheet() => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 12)],
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            InkWell(
              onTap: () => setState(() => _controlsOpen = !_controlsOpen),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
                child: Row(children: [
                  Container(
                    width: 42,
                    height: 5,
                    decoration: BoxDecoration(
                      color: const Color(0xFFD8D0EA),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Text('Controls',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                  const Spacer(),
                  Icon(_controlsOpen
                      ? Icons.keyboard_arrow_down
                      : Icons.keyboard_arrow_up),
                ]),
              ),
            ),
            if (_controlsOpen)
              ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height *
                        (_fullScreen ? 0.38 : 0.30)),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  children: controls,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: FilledButton.icon(
                onPressed: busy || bytes == null ? null : onSave,
                icon: Icon(saveIcon),
                label: Text(busy ? 'Working…' : saveLabel),
              ),
            ),
          ]),
        );

    if (_fullScreen) {
      // Full-screen editor: page fills the screen, drag elements right
      // there, controls in the collapsible sheet at the bottom.
      return Scaffold(
        body: PastelBackground(
          child: SafeArea(
            child: Stack(children: [
              Positioned.fill(child: preview),
              Positioned(
                top: 2,
                left: 6,
                child: Material(
                  color: Colors.white.withValues(alpha: 0.92),
                  shape: const CircleBorder(),
                  elevation: 2,
                  child: IconButton(
                    tooltip: 'Exit full screen',
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _fullScreen = false),
                  ),
                ),
              ),
              Positioned(left: 0, right: 0, bottom: 0, child: controlsSheet()),
            ]),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        if (supportsHistory) ...[
          IconButton(
              icon: const Icon(Icons.undo),
              tooltip: 'Undo',
              onPressed: _undoStack.isEmpty ? null : undo),
          IconButton(
              icon: const Icon(Icons.redo),
              tooltip: 'Redo',
              onPressed: _redoStack.isEmpty ? null : redo),
        ],
      ]),
      body: PastelBackground(
        child: Column(children: [
          pickerCard(),
          pageNav(),
          Expanded(child: preview), // BIG preview
          controlsSheet(),
        ]),
      ),
    );
  }

}

// ---------------------------------------------------------------------------
// Pro Add Text
// ---------------------------------------------------------------------------

class _TextItem {
  String text;
  double x, y; // normalised
  int page;
  double size;
  Color color;
  bool bold;
  bool italic;
  String family;
  bool highlight;
  double opacity;
  bool allPages;
  _TextItem({
    this.text = 'New text',
    this.x = 0.1,
    this.y = 0.1,
    this.page = 0,
    this.size = 18,
    this.color = const Color(0xFF066CFF),
    this.bold = true,
    this.italic = false,
    this.family = 'Helvetica',
    this.highlight = false,
    this.opacity = 1,
    this.allPages = false,
  });
  Map<String, dynamic> toJson() => {
        't': text, 'x': x, 'y': y, 'p': page, 's': size,
        'c': color.toARGB32(), 'b': bold, 'i': italic, 'f': family,
        'h': highlight, 'o': opacity, 'a': allPages,
      };
  factory _TextItem.fromJson(Map<String, dynamic> j) => _TextItem(
        text: j['t'] ?? '',
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        page: j['p'] ?? 0,
        size: (j['s'] as num).toDouble(),
        color: Color(j['c'] as int),
        bold: j['b'] == true,
        italic: j['i'] == true,
        family: j['f'] ?? 'Helvetica',
        highlight: j['h'] == true,
        opacity: (j['o'] as num).toDouble(),
        allPages: j['a'] == true,
      );
}

class ProAddText extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProAddText(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProAddText> createState() => _ProAddTextState();
}

class _ProAddTextState extends _ProPdfState<ProAddText> {
  final List<_TextItem> items = [];
  int selected = -1;
  final _textCtrl = TextEditingController();
  _TextItem? _dragging;

  @override
  String get title => 'Add Text (Pro)';
  @override
  String get fallbackBase => 'document';
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() =>
      jsonEncode({'items': items.map((e) => e.toJson()).toList(), 'sel': selected});
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    items
      ..clear()
      ..addAll((j['items'] as List)
          .map((e) => _TextItem.fromJson(Map<String, dynamic>.from(e as Map))));
    selected = (j['sel'] as int).clamp(-1, items.length - 1);
    _syncCtrl();
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  @override
  void onPicked() => setState(() {
        items.clear();
        selected = -1;
      });

  void _syncCtrl() {
    _textCtrl.text =
        selected >= 0 && selected < items.length ? items[selected].text : '';
  }

  _TextItem? get _sel =>
      selected >= 0 && selected < items.length ? items[selected] : null;

  void _addAt(Offset norm) {
    pushHistory();
    final item = _TextItem(x: norm.dx, y: norm.dy, page: pageIndex);
    setState(() {
      items.add(item);
      selected = items.length - 1;
      _syncCtrl();
    });
    _celebrate(context, FeedbackKind.text, big: false);
  }

  _TextItem? _hit(Offset norm) {
    for (var i = items.length - 1; i >= 0; i--) {
      final it = items[i];
      if (it.page != pageIndex && !it.allPages) continue;
      if ((norm.dx - it.x).abs() < 0.22 && (norm.dy - it.y).abs() < 0.05) {
        selected = i;
        return it;
      }
    }
    return null;
  }

  Future<void> _save() async {
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Tap on the page to add text first.')));
      return;
    }
    await saveWith((out) {
      for (final it in items) {
        final pages = it.allPages
            ? List.generate(out.pages.count, (i) => i)
            : [it.page.clamp(0, out.pages.count - 1)];
        for (final p in pages) {
          final page = out.pages[p];
          final size = page.getClientSize();
          final g = page.graphics;
          final x = it.x * size.width;
          final y = it.y * size.height;
          g.save();
          g.setTransparency(it.opacity.clamp(0.05, 1.0));
          final font = _font(it.family, it.size, bold: it.bold, italic: it.italic);
          final textSize = font.measureString(it.text);
          if (it.highlight) {
            g.drawRectangle(
              brush: PdfSolidBrush(PdfColor(255, 240, 150)),
              bounds: Rect.fromLTWH(
                  x - 3, y - 2, textSize.width + 6, it.size + 8),
            );
          }
          g.drawString(it.text, font,
              brush: PdfSolidBrush(_pdfColor(it.color)),
              bounds: Rect.fromLTWH(x, y, size.width - x, it.size + 10));
          g.restore();
        }
      }
    }, suffix: 'text');
  }

  @override
  Widget build(BuildContext context) {
    final sel = _sel;
    return editorScaffold(
      saveLabel: 'Add Text & Save',
      saveIcon: Icons.text_fields,
      onSave: _save,
      preview: pagePreview(
        onTap: (norm) {
          final hit = _hit(norm);
          if (hit != null) {
            setState(_syncCtrl);
            _celebrate(context, FeedbackKind.select, big: false);
          } else {
            _addAt(norm);
          }
        },
        onPanStart: (norm) {
          _dragging = _hit(norm);
          if (_dragging != null) {
            pushHistory();
            setState(_syncCtrl);
          }
        },
        onPanUpdate: (norm) {
          if (_dragging == null) return;
          setState(() {
            _dragging!.x = norm.dx;
            _dragging!.y = norm.dy;
          });
        },
        onPanEnd: () => _dragging = null,
        overlay: (preview, scale) => Stack(children: [
          for (var i = 0; i < items.length; i++)
            if (items[i].page == pageIndex || items[i].allPages)
              Positioned(
                left: items[i].x * preview.width,
                top: items[i].y * preview.height,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: items[i].highlight
                        ? const Color(0xFFFFF096)
                            .withValues(alpha: items[i].opacity)
                        : Colors.transparent,
                    border: i == selected
                        ? Border.all(color: kPrimary, width: 1.5)
                        : null,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    items[i].text.isEmpty ? '…' : items[i].text,
                    style: TextStyle(
                      color: items[i].color.withValues(alpha: items[i].opacity),
                      fontSize: items[i].size * scale,
                      fontWeight:
                          items[i].bold ? FontWeight.bold : FontWeight.normal,
                      fontFamily: items[i].family == 'Courier'
                          ? 'monospace'
                          : items[i].family == 'Times'
                              ? 'serif'
                              : null,
                    ),
                  ),
                ),
              ),
        ]),
      ),
      controls: [
        const Text('Tap the page to add text. Drag text to move it.',
            style: TextStyle(color: kMuted)),
        if (sel != null) ...[
          _label('Selected text'),
          TextField(
            controller: _textCtrl,
            decoration: const InputDecoration(labelText: 'Text'),
            onChanged: (v) => setState(() => sel.text = v),
          ),
          _sliderRow('Size', sel.size, 8, 72,
              (v) => setState(() => sel.size = v),
              onStart: pushHistory),
          _sliderRow('Opacity', sel.opacity * 100, 10, 100,
              (v) => setState(() => sel.opacity = v / 100),
              display: '${(sel.opacity * 100).round()}%',
              onStart: pushHistory),
          _label('Colour'),
          _colorRow(sel.color, (c) {
            pushHistory();
            setState(() => sel.color = c);
          }),
          _label('Font'),
          Wrap(spacing: 8, children: [
            for (final f in ['Helvetica', 'Times', 'Courier'])
              ChoiceChip(
                label: Text(f),
                selected: sel.family == f,
                onSelected: (_) {
                  pushHistory();
                  setState(() => sel.family = f);
                },
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Bold'),
            value: sel.bold,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.bold = v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Italic'),
            value: sel.italic,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.italic = v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Highlight background'),
            value: sel.highlight,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.highlight = v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show on all pages'),
            value: sel.allPages,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.allPages = v);
            },
          ),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.copy),
                label: const Text('Duplicate'),
                onPressed: () {
                  pushHistory();
                  setState(() {
                    items.add(_TextItem.fromJson(sel.toJson())
                      ..x = (sel.x + 0.03).clamp(0.0, 0.95)
                      ..y = (sel.y + 0.03).clamp(0.0, 0.95));
                    selected = items.length - 1;
                    _syncCtrl();
                  });
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete'),
                onPressed: () {
                  pushHistory();
                  setState(() {
                    items.removeAt(selected);
                    selected = -1;
                    _syncCtrl();
                  });
                  _celebrate(context, FeedbackKind.delete, big: false);
                },
              ),
            ),
          ]),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Sign
// ---------------------------------------------------------------------------

class ProSign extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProSign(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProSign> createState() => _ProSignState();
}

class _ProSignState extends _ProPdfState<ProSign> {
  String mode = 'Draw'; // Draw | Type | Image
  final List<List<Offset>> strokes = [];
  final List<List<Offset>> _redoStrokes = [];
  List<Offset>? _current;
  Color color = const Color(0xFF2D2440);
  double penWidth = 2.4;
  bool allPages = false;
  final _typed = TextEditingController();
  Offset typedPos = const Offset(0.55, 0.82);
  double typedSize = 30;
  Uint8List? signImage;
  Offset imagePos = const Offset(0.55, 0.78);
  double imageWidth = 0.32; // fraction of page width

  @override
  String get title => 'Sign PDF (Pro)';
  @override
  String get fallbackBase => 'document';
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() => jsonEncode({
        'strokes': strokes
            .map((s) => s.map((p) => [p.dx, p.dy]).toList())
            .toList(),
        'typedPos': [typedPos.dx, typedPos.dy],
        'imagePos': [imagePos.dx, imagePos.dy],
      });
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    strokes
      ..clear()
      ..addAll((j['strokes'] as List).map((st) => (st as List)
          .map((p) => Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()))
          .toList()));
    typedPos = Offset((j['typedPos'][0] as num).toDouble(),
        (j['typedPos'][1] as num).toDouble());
    imagePos = Offset((j['imagePos'][0] as num).toDouble(),
        (j['imagePos'][1] as num).toDouble());
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  void onPicked() => setState(() {
        strokes.clear();
        _redoStrokes.clear();
      });

  Future<void> _pickSignImage() async {
    final x = await pickImageWithPermission(context,
        source: ImageSource.gallery);
    if (x == null) return;
    final b = await x.readAsBytes();
    setState(() => signImage = b);
    if (mounted) _celebrate(context, FeedbackKind.image, big: false);
  }

  bool get _hasSignature => switch (mode) {
        'Draw' => strokes.isNotEmpty,
        'Type' => _typed.text.trim().isNotEmpty,
        _ => signImage != null,
      };

  Future<void> _save() async {
    if (!_hasSignature) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Create your signature first.')));
      return;
    }
    final signPage = pageIndex;
    await saveWith((out) {
      final pages = allPages
          ? List.generate(out.pages.count, (i) => i)
          : [signPage.clamp(0, out.pages.count - 1)];
      for (final p in pages) {
        final page = out.pages[p];
        final size = page.getClientSize();
        if (mode == 'Draw') {
          final pen = PdfPen(_pdfColor(color), width: penWidth);
          for (final stroke in strokes) {
            for (var i = 1; i < stroke.length; i++) {
              page.graphics.drawLine(
                pen,
                Offset(stroke[i - 1].dx * size.width,
                    stroke[i - 1].dy * size.height),
                Offset(
                    stroke[i].dx * size.width, stroke[i].dy * size.height),
              );
            }
          }
        } else if (mode == 'Type') {
          page.graphics.drawString(
            _typed.text.trim(),
            _font('Times', typedSize, italic: true),
            brush: PdfSolidBrush(_pdfColor(color)),
            bounds: Rect.fromLTWH(typedPos.dx * size.width,
                typedPos.dy * size.height, size.width * 0.45, typedSize + 12),
          );
        } else if (signImage != null) {
          final decoded = img.decodeImage(signImage!);
          final aspect = decoded == null || decoded.width == 0
              ? 0.4
              : decoded.height / decoded.width;
          final w = imageWidth * size.width;
          page.graphics.drawImage(
            PdfBitmap(signImage!),
            Rect.fromLTWH(imagePos.dx * size.width,
                imagePos.dy * size.height, w, w * aspect),
          );
        }
      }
    }, suffix: 'signed');
  }

  @override
  Widget build(BuildContext context) {
    return editorScaffold(
      saveLabel: 'Sign & Save',
      saveIcon: Icons.gesture,
      onSave: _save,
      preview: pagePreview(
        onTap: mode == 'Draw'
            ? null
            : (norm) => setState(() {
                  if (mode == 'Type') {
                    typedPos = norm;
                  } else {
                    imagePos = norm;
                  }
                }),
        onPanStart: (norm) {
          pushHistory();
          if (mode == 'Draw') {
            _current = [norm];
            setState(() => strokes.add(_current!));
          }
        },
        onPanUpdate: (norm) => setState(() {
          if (mode == 'Draw') {
            _current?.add(norm);
          } else if (mode == 'Type') {
            typedPos = norm;
          } else {
            imagePos = norm;
          }
        }),
        onPanEnd: () {
          _current = null;
          _redoStrokes.clear();
          _celebrate(context, FeedbackKind.sign, big: false);
        },
        overlay: (preview, scale) => Stack(children: [
          Positioned.fill(
            child: CustomPaint(
                painter: _StrokePainter(strokes, color, penWidth * scale)),
          ),
          if (mode == 'Type' && _typed.text.trim().isNotEmpty)
            Positioned(
              left: typedPos.dx * preview.width,
              top: typedPos.dy * preview.height,
              child: Text(_typed.text.trim(),
                  style: TextStyle(
                      fontFamily: 'serif',
                      fontStyle: FontStyle.italic,
                      fontSize: typedSize * scale,
                      color: color)),
            ),
          if (mode == 'Image' && signImage != null)
            Positioned(
              left: imagePos.dx * preview.width,
              top: imagePos.dy * preview.height,
              width: imageWidth * preview.width,
              child: Image.memory(signImage!, fit: BoxFit.contain),
            ),
        ]),
      ),
      controls: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(
                value: 'Draw', icon: Icon(Icons.draw), label: Text('Draw')),
            ButtonSegment(
                value: 'Type',
                icon: Icon(Icons.text_fields),
                label: Text('Type')),
            ButtonSegment(
                value: 'Image', icon: Icon(Icons.image), label: Text('Image')),
          ],
          selected: {mode},
          onSelectionChanged: (s) {
            _celebrate(context, FeedbackKind.select, big: false);
            setState(() => mode = s.first);
          },
        ),
        const SizedBox(height: 8),
        Text(
          mode == 'Draw'
              ? 'Draw your signature on the page with your finger.'
              : 'Tap or drag on the page to place the signature.',
          style: const TextStyle(color: kMuted),
        ),
        if (mode == 'Draw') ...[
          _sliderRow('Pen width', penWidth, 1, 6,
              (v) => setState(() => penWidth = v),
              display: penWidth.toStringAsFixed(1)),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.undo),
                label: const Text('Undo stroke'),
                onPressed: strokes.isEmpty
                    ? null
                    : () => setState(
                        () => _redoStrokes.add(strokes.removeLast())),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.redo),
                label: const Text('Redo stroke'),
                onPressed: _redoStrokes.isEmpty
                    ? null
                    : () => setState(
                        () => strokes.add(_redoStrokes.removeLast())),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.clear),
                label: const Text('Clear'),
                onPressed: strokes.isEmpty
                    ? null
                    : () {
                        pushHistory();
                        setState(strokes.clear);
                      },
              ),
            ),
          ]),
        ],
        if (mode == 'Type') ...[
          const SizedBox(height: 8),
          TextField(
            controller: _typed,
            decoration: const InputDecoration(labelText: 'Your name'),
            onChanged: (_) => setState(() {}),
          ),
          _sliderRow('Size', typedSize, 16, 56,
              (v) => setState(() => typedSize = v)),
        ],
        if (mode == 'Image') ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.photo_library),
            label: Text(signImage == null
                ? 'Choose signature image'
                : 'Change signature image'),
            onPressed: _pickSignImage,
          ),
          _sliderRow('Width', imageWidth * 100, 12, 70,
              (v) => setState(() => imageWidth = v / 100),
              display: '${(imageWidth * 100).round()}%'),
        ],
        if (mode != 'Image') ...[
          _label('Ink colour'),
          _colorRow(color, (c) => setState(() => color = c)),
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Sign every page'),
          subtitle: const Text('Otherwise only the page shown is signed.'),
          value: allPages,
          onChanged: (v) => setState(() => allPages = v),
        ),
      ],
    );
  }
}

class _StrokePainter extends CustomPainter {
  final List<List<Offset>> strokes;
  final Color color;
  final double width;
  _StrokePainter(this.strokes, this.color, this.width);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = math.max(1.2, width)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final s in strokes) {
      for (var i = 1; i < s.length; i++) {
        canvas.drawLine(
          Offset(s[i - 1].dx * size.width, s[i - 1].dy * size.height),
          Offset(s[i].dx * size.width, s[i].dy * size.height),
          paint,
        );
      }
      if (s.length == 1) {
        canvas.drawCircle(
            Offset(s.first.dx * size.width, s.first.dy * size.height),
            paint.strokeWidth / 2,
            paint);
      }
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) => true;
}

// ---------------------------------------------------------------------------
// Pro Watermark
// ---------------------------------------------------------------------------

class ProWatermark extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProWatermark(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProWatermark> createState() => _ProWatermarkState();
}

class _ProWatermarkState extends _ProPdfState<ProWatermark> {
  final _text = TextEditingController(text: watermarkText);
  double opacity = 0.16;
  double size = 44;
  double rotation = -35;
  Color color = const Color(0xFF7A7390);
  String position = 'Centre diagonal';
  bool tiled = false;
  double tileGap = 190;

  @override
  String get title => 'Watermark (Pro)';
  @override
  String get fallbackBase => 'document';
  // This editor adds the watermark itself; Smart Save must not add another.
  @override
  bool get initialWatermark => false;
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() => jsonEncode({
        't': _text.text, 'o': opacity, 's': size, 'r': rotation,
        'c': color.toARGB32(), 'p': position, 'tile': tiled, 'gap': tileGap,
      });
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    _text.text = j['t'] ?? watermarkText;
    opacity = (j['o'] as num).toDouble();
    size = (j['s'] as num).toDouble();
    rotation = (j['r'] as num).toDouble();
    color = Color(j['c'] as int);
    position = j['p'] ?? 'Centre diagonal';
    tiled = j['tile'] == true;
    tileGap = (j['gap'] as num).toDouble();
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _wmLabel =>
      _text.text.trim().isEmpty ? watermarkText : _text.text.trim();

  Offset _anchor(Size page) => switch (position) {
        'Top centre' => Offset(page.width / 2, 52),
        'Bottom centre' => Offset(page.width / 2, page.height - 52),
        _ => Offset(page.width / 2, page.height / 2),
      };

  Future<void> _save() async {
    await saveWith((out) {
      for (var i = 0; i < out.pages.count; i++) {
        final page = out.pages[i];
        final pageSize = page.getClientSize();
        final g = page.graphics;
        final font = _font('Helvetica', size, bold: true);
        void drawAt(Offset centre) {
          g.save();
          g.setTransparency(opacity.clamp(0.03, 1.0));
          g.translateTransform(centre.dx, centre.dy);
          g.rotateTransform(rotation);
          g.drawString(_wmLabel, font,
              brush: PdfSolidBrush(_pdfColor(color)),
              bounds: Rect.fromLTWH(
                  -pageSize.width / 2, -size / 2, pageSize.width, size + 16),
              format: PdfStringFormat(alignment: PdfTextAlignment.center));
          g.restore();
        }

        if (tiled) {
          for (var y = tileGap / 2; y < pageSize.height + tileGap; y += tileGap) {
            for (var x = tileGap / 2; x < pageSize.width + tileGap; x += tileGap) {
              drawAt(Offset(x, y));
            }
          }
        } else {
          drawAt(_anchor(pageSize));
        }
      }
    }, suffix: 'watermark');
  }

  @override
  Widget build(BuildContext context) {
    return editorScaffold(
      saveLabel: 'Apply Watermark & Save',
      saveIcon: Icons.water_drop,
      onSave: _save,
      preview: pagePreview(
        overlay: (preview, scale) {
          Widget mark() => Transform.rotate(
                angle: rotation * math.pi / 180,
                child: Text(_wmLabel,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: size * scale,
                      fontWeight: FontWeight.bold,
                      color: color.withValues(alpha: opacity),
                    )),
              );
          if (tiled) {
            final gapPx = tileGap * scale;
            return Stack(children: [
              for (var y = gapPx / 2; y < preview.height + gapPx; y += gapPx)
                for (var x = gapPx / 2; x < preview.width + gapPx; x += gapPx)
                  Positioned(
                    left: x - preview.width / 2,
                    top: y - size * scale / 2,
                    width: preview.width,
                    child: mark(),
                  ),
            ]);
          }
          final anchor = _anchor(pagePtSize);
          return Stack(children: [
            Positioned(
              left: 0,
              right: 0,
              top: anchor.dy * scale - size * scale / 2,
              child: mark(),
            ),
          ]);
        },
      ),
      controls: [
        TextField(
          controller: _text,
          decoration: const InputDecoration(labelText: 'Watermark text'),
          onChanged: (_) => setState(() {}),
        ),
        _sliderRow('Opacity', opacity * 100, 3, 80,
            (v) => setState(() => opacity = v / 100),
            display: '${(opacity * 100).round()}%', onStart: pushHistory),
        _sliderRow('Size', size, 16, 90, (v) => setState(() => size = v),
            onStart: pushHistory),
        _sliderRow('Rotation', rotation, -70, 70,
            (v) => setState(() => rotation = v),
            display: '${rotation.round()}°', onStart: pushHistory),
        _label('Colour'),
        _colorRow(color, (c) {
          pushHistory();
          setState(() => color = c);
        }),
        _label('Position'),
        Wrap(spacing: 8, children: [
          for (final p in ['Centre diagonal', 'Centre', 'Top centre', 'Bottom centre'])
            ChoiceChip(
              label: Text(p),
              selected: position == p && !tiled,
              onSelected: (_) {
                pushHistory();
                setState(() {
                  position = p;
                  tiled = false;
                  if (p == 'Centre') rotation = 0;
                  if (p == 'Centre diagonal') rotation = -35;
                });
              },
            ),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Tiled across the page'),
          value: tiled,
          onChanged: (v) {
            pushHistory();
            setState(() => tiled = v);
          },
        ),
        if (tiled)
          _sliderRow('Tile spacing', tileGap, 110, 320,
              (v) => setState(() => tileGap = v),
              onStart: pushHistory),
        const Text('Applied to every page. Preview shows the first chosen page.',
            style: TextStyle(color: kMuted)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Page Numbers
// ---------------------------------------------------------------------------

class ProPageNumbers extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProPageNumbers(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProPageNumbers> createState() => _ProPageNumbersState();
}

class _ProPageNumbersState extends _ProPdfState<ProPageNumbers> {
  String format = '1 / N';
  String position = 'Bottom centre';
  int startAt = 1;
  bool skipFirst = false;
  double size = 12;
  Color color = const Color(0xFF5A5078);
  bool bold = false;

  @override
  String get title => 'Page Numbers (Pro)';
  @override
  String get fallbackBase => 'document';
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() => jsonEncode({
        'f': format, 'p': position, 'start': startAt, 'skip': skipFirst,
        's': size, 'c': color.toARGB32(), 'b': bold,
      });
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    format = j['f'] ?? '1 / N';
    position = j['p'] ?? 'Bottom centre';
    startAt = j['start'] ?? 1;
    skipFirst = j['skip'] == true;
    size = (j['s'] as num).toDouble();
    color = Color(j['c'] as int);
    bold = j['b'] == true;
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
  }

  String _labelFor(int page, int count) {
    final n = startAt + page - (skipFirst ? 1 : 0);
    final last = startAt + count - 1 - (skipFirst ? 1 : 0);
    return switch (format) {
      'Page 1' => 'Page $n',
      'Page 1 of N' => 'Page $n of $last',
      '- 1 -' => '- $n -',
      '1' => '$n',
      _ => '$n / $last',
    };
  }

  PdfTextAlignment get _align => position.contains('right')
      ? PdfTextAlignment.right
      : position.contains('left')
          ? PdfTextAlignment.left
          : PdfTextAlignment.center;

  Future<void> _save() async {
    await saveWith((out) {
      for (var i = 0; i < out.pages.count; i++) {
        if (skipFirst && i == 0) continue;
        final page = out.pages[i];
        final pageSize = page.getClientSize();
        final y = position.startsWith('Top')
            ? 20.0
            : pageSize.height - 20 - size - 6;
        page.graphics.drawString(
          _labelFor(i, out.pages.count),
          _font('Helvetica', size, bold: bold),
          brush: PdfSolidBrush(_pdfColor(color)),
          bounds: Rect.fromLTWH(30, y, pageSize.width - 60, size + 8),
          format: PdfStringFormat(alignment: _align),
        );
      }
    }, suffix: 'numbered');
  }

  @override
  Widget build(BuildContext context) {
    final showLabel = !(skipFirst && pageIndex == 0);
    return editorScaffold(
      saveLabel: 'Add Numbers & Save',
      saveIcon: Icons.pin,
      onSave: _save,
      preview: pagePreview(
        overlay: (preview, scale) {
          if (!showLabel || total == 0) return const SizedBox.shrink();
          final top = position.startsWith('Top');
          return Stack(children: [
            Positioned(
              left: 30 * scale,
              right: 30 * scale,
              top: top ? 20 * scale : null,
              bottom: top ? null : 20 * scale,
              child: Text(
                _labelFor(pageIndex, total),
                textAlign: switch (_align) {
                  PdfTextAlignment.right => TextAlign.right,
                  PdfTextAlignment.left => TextAlign.left,
                  _ => TextAlign.center,
                },
                style: TextStyle(
                  fontSize: size * scale,
                  color: color,
                  fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ]);
        },
      ),
      controls: [
        _label('Style'),
        Wrap(spacing: 8, children: [
          for (final f in ['1 / N', 'Page 1 of N', 'Page 1', '1', '- 1 -'])
            ChoiceChip(
              label: Text(f),
              selected: format == f,
              onSelected: (_) {
                pushHistory();
                setState(() => format = f);
              },
            ),
        ]),
        _label('Position'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in [
            'Bottom centre',
            'Bottom right',
            'Bottom left',
            'Top centre',
            'Top right',
            'Top left',
          ])
            ChoiceChip(
              label: Text(p),
              selected: position == p,
              onSelected: (_) {
                pushHistory();
                setState(() => position = p);
              },
            ),
        ]),
        Row(children: [
          const Text('First number: ',
              style: TextStyle(fontWeight: FontWeight.w700)),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: () {
              pushHistory();
              setState(() => startAt = math.max(0, startAt - 1));
            },
          ),
          Text('$startAt',
              style:
                  const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            onPressed: () {
              pushHistory();
              setState(() => startAt++);
            },
          ),
        ]),
        _sliderRow('Font size', size, 8, 26, (v) => setState(() => size = v),
            onStart: pushHistory),
        _label('Colour'),
        _colorRow(color, (c) {
          pushHistory();
          setState(() => color = c);
        }),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Bold'),
          value: bold,
          onChanged: (v) {
            pushHistory();
            setState(() => bold = v);
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Skip first page (cover)'),
          subtitle: const Text('Numbering starts from the second page.'),
          value: skipFirst,
          onChanged: (v) {
            pushHistory();
            setState(() => skipFirst = v);
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Edit Text
// ---------------------------------------------------------------------------

class _EditItem {
  int page;
  Rect rect; // points, on the page
  String original;
  String replacement;
  double size;
  Color color;
  bool bold;
  bool italic;
  String family;
  String detectedFont;
  _EditItem({
    required this.page,
    required this.rect,
    this.original = '',
    this.replacement = '',
    this.size = 12,
    this.color = const Color(0xFF2D2440),
    this.bold = false,
    this.italic = false,
    this.family = 'Helvetica',
    this.detectedFont = '',
  });
  Map<String, dynamic> toJson() => {
        'p': page,
        'r': [rect.left, rect.top, rect.width, rect.height],
        'o': original,
        't': replacement,
        's': size,
        'c': color.toARGB32(),
        'b': bold,
        'i': italic,
        'f': family,
        'df': detectedFont,
      };
  factory _EditItem.fromJson(Map<String, dynamic> j) => _EditItem(
        page: j['p'] ?? 0,
        rect: Rect.fromLTWH(
          (j['r'][0] as num).toDouble(),
          (j['r'][1] as num).toDouble(),
          (j['r'][2] as num).toDouble(),
          (j['r'][3] as num).toDouble(),
        ),
        original: cleanExtractedText('${j['o'] ?? ''}'),
        replacement: cleanExtractedText('${j['t'] ?? ''}'),
        size: (j['s'] as num).toDouble(),
        color: Color(j['c'] as int),
        bold: j['b'] == true,
        italic: j['i'] == true,
        family: j['f'] ?? 'Helvetica',
        detectedFont: j['df'] ?? '',
      );
}

class ProEditText extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProEditText(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProEditText> createState() => _ProEditTextState();
}

class _ProEditTextState extends _ProPdfState<ProEditText> {
  final List<_EditItem> edits = [];
  int selected = -1;
  final _ctrl = TextEditingController();
  List<({String text, Rect bounds, double fontSize, String family, String detected, bool bold, bool italic})> _lines = [];
  bool _linesLoadedFor = false;
  int _linesPage = -1;
  Color coverColor = Colors.white;

  @override
  String get title => 'Edit Text (Pro)';
  @override
  String get fallbackBase => 'document';
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() => jsonEncode(
      {'edits': edits.map((e) => e.toJson()).toList(), 'sel': selected});
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    edits
      ..clear()
      ..addAll((j['edits'] as List)
          .map((e) => _EditItem.fromJson(Map<String, dynamic>.from(e as Map))));
    selected = (j['sel'] as int).clamp(-1, edits.length - 1);
    _syncCtrl();
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
    _loadLines();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  void onPicked() {
    setState(() {
      edits.clear();
      selected = -1;
      _linesPage = -1;
    });
    _loadLines();
  }

  @override
  void goToPage(int i) {
    super.goToPage(i);
    _loadLines();
  }

  void _loadLines() {
    if (bytes == null || _linesPage == pageIndex) return;
    _linesPage = pageIndex;
    try {
      final doc = PdfDocument(inputBytes: bytes!);
      final lines =
          PdfTextExtractor(doc).extractTextLines(startPageIndex: pageIndex);
      _lines = [
        for (final l in lines)
          if (cleanExtractedText(l.text).trim().isNotEmpty)
            () {
              // Original font detect karo (naam/style), jo mile wahi
              // replacement me lagega; user baad me badal sakta hai.
              var detected = '';
              var bold = false, italic = false;
              try {
                final dynamic d = l;
                detected = '${d.fontName ?? ''}';
                final style = '${d.fontStyle ?? ''}'.toLowerCase();
                bold = style.contains('bold') ||
                    detected.toLowerCase().contains('bold');
                italic = style.contains('italic') ||
                    detected.toLowerCase().contains('italic') ||
                    detected.toLowerCase().contains('oblique');
              } catch (_) {}
              final low = detected.toLowerCase();
              final family = (low.contains('times') ||
                      low.contains('serif') ||
                      low.contains('roman') ||
                      low.contains('georgia'))
                  ? 'Times'
                  : (low.contains('courier') || low.contains('mono'))
                      ? 'Courier'
                      : 'Helvetica';
              return (
                text: cleanExtractedText(l.text),
                bounds: l.bounds,
                fontSize: l.fontSize,
                family: family,
                detected: detected,
                bold: bold,
                italic: italic,
              );
            }(),
      ];
      doc.dispose();
    } catch (_) {
      _lines = [];
    }
    _linesLoadedFor = true;
    if (mounted) setState(() {});
  }

  _EditItem? get _sel =>
      selected >= 0 && selected < edits.length ? edits[selected] : null;

  void _syncCtrl() =>
      _ctrl.text = _sel?.replacement ?? '';

  void _tapPage(Offset norm) {
    final pt = Offset(norm.dx * pagePtSize.width, norm.dy * pagePtSize.height);
    // Existing edit?
    for (var i = edits.length - 1; i >= 0; i--) {
      if (edits[i].page == pageIndex && edits[i].rect.contains(pt)) {
        setState(() {
          selected = i;
          _syncCtrl();
        });
        return;
      }
    }
    // Nearest extracted line?
    ({String text, Rect bounds, double fontSize, String family, String detected, bool bold, bool italic})? best;
    var bestDist = double.infinity;
    for (final l in _lines) {
      final inflated = l.bounds.inflate(6);
      if (inflated.contains(pt)) {
        final d = (l.bounds.center - pt).distance;
        if (d < bestDist) {
          bestDist = d;
          best = l;
        }
      }
    }
    if (best == null && _lines.isNotEmpty) {
      // Har text editable: paas wali line pakdo, chahe tap thoda door ho.
      var bd = 60.0;
      for (final l in _lines) {
        final d = (l.bounds.center - pt).distance;
        if (d < bd) { bd = d; best = l; }
      }
    }
    pushHistory();
    final item = best != null
        ? _EditItem(
            page: pageIndex,
            rect: best.bounds.inflate(2),
            original: best.text,
            replacement: best.text,
            size: best.fontSize > 0 ? best.fontSize : 12,
            bold: best.bold,
            italic: best.italic,
            family: best.family,
            detectedFont: best.detected,
          )
        : _EditItem(
            page: pageIndex,
            rect: Rect.fromLTWH(pt.dx, pt.dy, pagePtSize.width * 0.45, 18),
            size: 12,
          );
    setState(() {
      edits.add(item);
      selected = edits.length - 1;
      _syncCtrl();
    });
    _celebrate(context, FeedbackKind.edit, big: false);
  }

  Future<PdfFont> _editFont(_EditItem e) async {
    final hasHindi = e.replacement.runes.any((r) => r >= 0x0900 && r <= 0x097F);
    if (hasHindi) {
      try {
        final data =
            await rootBundle.load('assets/fonts/NotoSansDevanagari.ttf');
        return PdfTrueTypeFont(data.buffer.asUint8List(), e.size,
            style: e.bold
                ? PdfFontStyle.bold
                : e.italic
                    ? PdfFontStyle.italic
                    : PdfFontStyle.regular);
      } catch (_) {}
    }
    return _font(e.family, e.size, bold: e.bold, italic: e.italic);
  }

  Future<void> _save() async {
    if (edits.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Tap a line of text on the page to edit it.')));
      return;
    }
    final fonts = <_EditItem, PdfFont>{};
    for (final e in edits) {
      fonts[e] = await _editFont(e);
    }
    await saveWith((out) {
      for (final e in edits) {
        final page = out.pages[e.page.clamp(0, out.pages.count - 1)];
        final g = page.graphics;
        // Cover the old text, then write the replacement on top.
        g.drawRectangle(
            brush: PdfSolidBrush(_pdfColor(coverColor)),
            bounds: e.rect.inflate(1.5));
        if (e.replacement.trim().isNotEmpty) {
          g.drawString(
            cleanExtractedText(e.replacement),
            fonts[e] ?? _font(e.family, e.size, bold: e.bold, italic: e.italic),
            brush: PdfSolidBrush(_pdfColor(e.color)),
            bounds: Rect.fromLTWH(e.rect.left, e.rect.top,
                page.getClientSize().width - e.rect.left, e.size + 8),
          );
        }
      }
    }, suffix: 'edited');
  }

  @override
  Widget build(BuildContext context) {
    final sel = _sel;
    return editorScaffold(
      saveLabel: 'Apply Edits & Save',
      saveIcon: Icons.edit,
      onSave: _save,
      preview: pagePreview(
        onTap: _tapPage,
        onPanStart: (norm) {
          final pt =
              Offset(norm.dx * pagePtSize.width, norm.dy * pagePtSize.height);
          for (var i = edits.length - 1; i >= 0; i--) {
            if (edits[i].page == pageIndex && edits[i].rect.contains(pt)) {
              pushHistory();
              setState(() {
                selected = i;
                _syncCtrl();
              });
              break;
            }
          }
        },
        onPanUpdate: (norm) {
          final s = _sel;
          if (s == null || s.page != pageIndex) return;
          setState(() {
            s.rect = Rect.fromLTWH(
              (norm.dx * pagePtSize.width).clamp(0, pagePtSize.width - 20),
              (norm.dy * pagePtSize.height).clamp(0, pagePtSize.height - 10),
              s.rect.width,
              s.rect.height,
            );
          });
        },
        overlay: (preview, scale) => Stack(children: [
          for (var i = 0; i < edits.length; i++)
            if (edits[i].page == pageIndex)
              Positioned(
                left: edits[i].rect.left * scale,
                top: edits[i].rect.top * scale,
                width: edits[i].rect.width * scale,
                height: math.max(edits[i].rect.height * scale, 14),
                child: Container(
                  decoration: BoxDecoration(
                    color: coverColor,
                    border: i == selected
                        ? Border.all(color: kPrimary, width: 1.5)
                        : null,
                  ),
                  alignment: Alignment.centerLeft,
                  child: Text(
                    edits[i].replacement,
                    maxLines: 1,
                    overflow: TextOverflow.visible,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: edits[i].size * scale,
                      color: edits[i].color,
                      letterSpacing: 0,
                      fontFamilyFallback: kFontFallback,
                      fontFamily: edits[i].family == 'Times'
                          ? 'serif'
                          : edits[i].family == 'Courier'
                              ? 'monospace'
                              : null,
                      fontStyle: edits[i].italic
                          ? FontStyle.italic
                          : FontStyle.normal,
                      fontWeight:
                          edits[i].bold ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ),
              ),
        ]),
      ),
      controls: [
        Text(
          _linesLoadedFor && _lines.isEmpty && bytes != null
              ? 'No selectable text found on this page (it may be a scan). Tap anywhere to cover and type manually.'
              : 'Tap a line to edit it. The old text is covered and your new text is written in its place. Drag to move an edit.',
          style: const TextStyle(color: kMuted),
        ),
        if (_lines.isNotEmpty) ...[
          _label('Text lines on this page'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final l in _lines)
              ActionChip(
                label: Text(
                  l.text.runes.length > 28
                      ? '${String.fromCharCodes(l.text.runes.take(28))}…'
                      : l.text,
                  style: const TextStyle(
                      letterSpacing: 0, fontFamilyFallback: kFontFallback),
                ),
                onPressed: () => _tapPage(Offset(
                    l.bounds.center.dx / pagePtSize.width,
                    l.bounds.center.dy / pagePtSize.height)),
              ),
          ]),
        ],
        if (sel != null) ...[
          _label('Replacement text'),
          if (sel.original.isNotEmpty)
            Text('Original: ${cleanExtractedText(sel.original)}',
                style: const TextStyle(
                    color: kMuted,
                    fontSize: 13,
                    letterSpacing: 0,
                    fontFamilyFallback: kFontFallback)),
          if (sel.detectedFont.isNotEmpty)
            Text(
                'Detected font: ${sel.detectedFont} · ${sel.size.toStringAsFixed(1)}pt'
                '${sel.bold ? ' · Bold' : ''}${sel.italic ? ' · Italic' : ''}',
                style: const TextStyle(color: kMuted, fontSize: 12.5)),
          TextField(
            controller: _ctrl,
            style: const TextStyle(
                letterSpacing: 0, fontFamilyFallback: kFontFallback),
            decoration: const InputDecoration(labelText: 'New text'),
            onChanged: (v) =>
                setState(() => sel.replacement = cleanExtractedText(v)),
          ),
          _label('Font style'),
          Wrap(spacing: 6, children: [
            for (final f in const ['Helvetica', 'Times', 'Courier'])
              ChoiceChip(
                label: Text(f),
                selected: sel.family == f,
                onSelected: (_) {
                  pushHistory();
                  setState(() => sel.family = f);
                },
              ),
          ]),
          _sliderRow('Font size', sel.size, 7, 40,
              (v) => setState(() => sel.size = v),
              display: sel.size.toStringAsFixed(1), onStart: pushHistory),
          _sliderRow('Cover width', sel.rect.width, 40, pagePtSize.width,
              (v) => setState(() => sel.rect = Rect.fromLTWH(
                  sel.rect.left, sel.rect.top, v, sel.rect.height)),
              onStart: pushHistory),
          _label('Text colour'),
          _colorRow(sel.color, (c) {
            pushHistory();
            setState(() => sel.color = c);
          }),
          _label('Cover colour (match the page background)'),
          _colorRow(coverColor, (c) => setState(() => coverColor = c)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Bold'),
            value: sel.bold,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.bold = v);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Italic'),
            value: sel.italic,
            onChanged: (v) {
              pushHistory();
              setState(() => sel.italic = v);
            },
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.delete_outline),
            label: const Text('Remove this edit'),
            onPressed: () {
              pushHistory();
              setState(() {
                edits.removeAt(selected);
                selected = -1;
                _syncCtrl();
              });
            },
          ),
        ],
        if (edits.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('${edits.length} edit(s) ready',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Image / Scan to PDF (shared editor)
// ---------------------------------------------------------------------------

class _ImgItem {
  final int id;
  Uint8List bytes;
  int rotation; // 0/90/180/270
  String filter; // None | Grey | B&W | Contrast | Warm | Cool
  double cropL, cropT, cropR, cropB; // fractions trimmed from each edge
  _ImgItem(this.id, this.bytes,
      {this.rotation = 0,
      this.filter = 'None',
      this.cropL = 0,
      this.cropT = 0,
      this.cropR = 0,
      this.cropB = 0});
  Map<String, dynamic> settingsJson() => {
        'id': id, 'rot': rotation, 'f': filter,
        'cl': cropL, 'ct': cropT, 'cr': cropR, 'cb': cropB,
      };
  void applySettings(Map<String, dynamic> j) {
    rotation = j['rot'] ?? 0;
    filter = j['f'] ?? 'None';
    cropL = (j['cl'] as num).toDouble();
    cropT = (j['ct'] as num).toDouble();
    cropR = (j['cr'] as num).toDouble();
    cropB = (j['cb'] as num).toDouble();
  }
}

/// Runs in an isolate: crop -> rotate -> filter -> resize -> JPEG.
Map<String, dynamic> _processImageJob(Map<String, dynamic> job) {
  final decoded = img.decodeImage(job['bytes'] as Uint8List);
  if (decoded == null) return {'ok': false};
  var image = img.bakeOrientation(decoded);
  final cl = (job['cl'] as num).toDouble();
  final ct = (job['ct'] as num).toDouble();
  final cr = (job['cr'] as num).toDouble();
  final cb = (job['cb'] as num).toDouble();
  if (cl + cr > 0 || ct + cb > 0) {
    final x = (image.width * cl).round();
    final y = (image.height * ct).round();
    final w = math.max(10, image.width - x - (image.width * cr).round());
    final h = math.max(10, image.height - y - (image.height * cb).round());
    image = img.copyCrop(image, x: x, y: y, width: w, height: h);
  }
  final rotation = job['rot'] as int;
  if (rotation != 0) image = img.copyRotate(image, angle: rotation);
  switch (job['filter'] as String) {
    case 'Grey':
      image = img.grayscale(image);
      break;
    case 'B&W':
      image = img.adjustColor(img.grayscale(image),
          contrast: 2.2, brightness: 0.08);
      break;
    case 'Contrast':
      image = img.adjustColor(image, contrast: 1.35, saturation: 1.15);
      break;
    case 'Warm':
      image = img.adjustColor(image, saturation: 1.2, brightness: 0.03);
      break;
    case 'Cool':
      image = img.adjustColor(image, saturation: 0.85, brightness: 0.02);
      break;
  }
  final maxDim = job['maxDim'] as int;
  if (maxDim > 0 && math.max(image.width, image.height) > maxDim) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxDim)
        : img.copyResize(image, height: maxDim);
  }
  return {
    'ok': true,
    'jpg': img.encodeJpg(image, quality: job['quality'] as int),
    'w': image.width,
    'h': image.height,
  };
}

class ProImageScanPdf extends StatefulWidget {
  final bool scanMode;
  const ProImageScanPdf({super.key, this.scanMode = false});
  @override
  State<ProImageScanPdf> createState() => _ProImageScanPdfState();
}

class _ProImageScanPdfState extends State<ProImageScanPdf> {
  final List<_ImgItem> items = [];
  final Map<int, _ImgItem> _pool = {};
  int _nextId = 0;
  int selected = -1;
  bool busy = false;
  String fit = 'Fit'; // Fit | Fill | Stretch
  String pageSizeName = 'A4'; // Auto | A4 | Letter | Legal | Square
  String orientation = 'Auto'; // Auto | Portrait | Landscape
  double margin = 24;
  double quality = 88;
  double maxDim = 2200;
  bool watermark = true;
  bool applyToAll = false;
  Uint8List? _previewJpg;
  int _previewFor = -1;
  int _previewW = 1000;
  int _previewH = 1400;
  final List<String> _undoStack = [];
  final List<String> _redoStack = [];

  String get title => widget.scanMode ? 'Scan to PDF (Pro)' : 'Image to PDF (Pro)';
  _ImgItem? get _sel =>
      selected >= 0 && selected < items.length ? items[selected] : null;

  String _encode() => jsonEncode({
        'order': items.map((e) => e.settingsJson()).toList(),
        'sel': selected,
        'fit': fit, 'ps': pageSizeName, 'or': orientation,
        'margin': margin, 'q': quality, 'md': maxDim, 'wm': watermark,
      });

  void _decode(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    items.clear();
    for (final e in j['order'] as List) {
      final m = Map<String, dynamic>.from(e as Map);
      final item = _pool[m['id'] as int];
      if (item != null) {
        item.applySettings(m);
        items.add(item);
      }
    }
    selected = (j['sel'] as int).clamp(-1, items.length - 1);
    fit = j['fit'] ?? 'Fit';
    pageSizeName = j['ps'] ?? 'A4';
    orientation = j['or'] ?? 'Auto';
    margin = (j['margin'] as num).toDouble();
    quality = (j['q'] as num).toDouble();
    maxDim = (j['md'] as num).toDouble();
    watermark = j['wm'] == true;
    _refreshPreview();
  }

  void _pushHistory() {
    _undoStack.add(_encode());
    if (_undoStack.length > 60) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  Size _pageSizeFor(_ImgItem item, int imgW, int imgH) {
    Size base = switch (pageSizeName) {
      'Letter' => PdfPageSize.letter,
      'Legal' => PdfPageSize.legal,
      'Square' => const Size(595, 595),
      'Auto' => Size(
          595, (595 * imgH / math.max(1, imgW)).clamp(200, 1600).toDouble()),
      _ => PdfPageSize.a4,
    };
    final landscape = orientation == 'Landscape' ||
        (orientation == 'Auto' && imgW > imgH && pageSizeName != 'Auto');
    if (landscape && base.width < base.height) {
      base = Size(base.height, base.width);
    }
    if (orientation == 'Portrait' && base.width > base.height) {
      base = Size(base.height, base.width);
    }
    return base;
  }

  Future<void> _addImages(List<Uint8List> list) async {
    if (list.isEmpty) return;
    _pushHistory();
    setState(() {
      for (final b in list) {
        final item = _ImgItem(_nextId++, b);
        _pool[item.id] = item;
        items.add(item);
      }
      selected = items.length - 1;
    });
    _refreshPreview();
    if (mounted) {
      _celebrate(context, widget.scanMode ? FeedbackKind.scan : FeedbackKind.image,
          message: '${list.length} page(s) added');
    }
  }

  Future<void> _addCamera() async {
    final x = await pickImageWithPermission(context,
        source: ImageSource.camera, imageQuality: 95);
    if (x != null) await _addImages([await x.readAsBytes()]);
  }

  Future<void> _addGallery() async {
    final xs =
        await pickMultiImageWithPermission(context, imageQuality: 95);
    final list = <Uint8List>[];
    for (final x in xs) {
      list.add(await x.readAsBytes());
    }
    await _addImages(list);
  }

  Future<void> _refreshPreview() async {
    final sel = _sel;
    if (sel == null) {
      setState(() => _previewJpg = null);
      return;
    }
    final token = ++_previewFor;
    final result = await compute(_processImageJob, {
      'bytes': sel.bytes,
      'rot': sel.rotation,
      'filter': sel.filter,
      'cl': sel.cropL, 'ct': sel.cropT, 'cr': sel.cropR, 'cb': sel.cropB,
      'maxDim': 900,
      'quality': 82,
    });
    if (!mounted || token != _previewFor) return;
    setState(() {
      _previewJpg = result['ok'] == true ? result['jpg'] as Uint8List : null;
      if (result['ok'] == true) {
        _previewW = result['w'] as int;
        _previewH = result['h'] as int;
      }
    });
  }

  void _mutateSelected(void Function(_ImgItem) change,
      {bool history = true, bool refresh = true}) {
    final sel = _sel;
    if (sel == null) return;
    if (history) _pushHistory();
    setState(() {
      if (applyToAll) {
        for (final it in items) {
          change(it);
        }
      } else {
        change(sel);
      }
    });
    if (refresh) _refreshPreview();
  }

  Future<void> _save() async {
    if (items.isEmpty || busy) return;
    setState(() => busy = true);
    try {
      final doc = PdfDocument();
      for (final item in items) {
        final result = await compute(_processImageJob, {
          'bytes': item.bytes,
          'rot': item.rotation,
          'filter': item.filter,
          'cl': item.cropL, 'ct': item.cropT,
          'cr': item.cropR, 'cb': item.cropB,
          'maxDim': maxDim.round(),
          'quality': quality.round(),
        });
        if (result['ok'] != true) continue;
        final jpg = result['jpg'] as Uint8List;
        final iw = result['w'] as int;
        final ih = result['h'] as int;
        final pageSize = _pageSizeFor(item, iw, ih);
        final section = doc.sections!.add();
        section.pageSettings.size = pageSize;
        section.pageSettings.margins.all = 0;
        final page = section.pages.add();
        final availW = pageSize.width - margin * 2;
        final availH = pageSize.height - margin * 2;
        Rect rect;
        if (fit == 'Stretch') {
          rect = Rect.fromLTWH(margin, margin, availW, availH);
        } else {
          final scale = fit == 'Fill'
              ? math.max(availW / iw, availH / ih)
              : math.min(availW / iw, availH / ih);
          final w = iw * scale;
          final h = ih * scale;
          rect = Rect.fromLTWH(
              (pageSize.width - w) / 2, (pageSize.height - h) / 2, w, h);
          if (fit == 'Fill') {
            // Clip overflow to the margin box.
            page.graphics.save();
            page.graphics
                .setClip(bounds: Rect.fromLTWH(margin, margin, availW, availH));
            page.graphics.drawImage(PdfBitmap(jpg), rect);
            page.graphics.restore();
            continue;
          }
        }
        page.graphics.drawImage(PdfBitmap(jpg), rect);
      }
      if (doc.pages.count == 0) throw 'No image could be read.';
      final bytes = Uint8List.fromList(await doc.save());
      doc.dispose();
      if (!mounted) return;
      await showSmartSaveSheet(
        context,
        pdfBytes: bytes,
        defaultName: widget.scanMode ? 'scan' : 'images',
        initialWatermark: watermark,
      );
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sel = _sel;
    final previewPage = sel == null
        ? PdfPageSize.a4
        : _pageSizeFor(sel, _previewW, _previewH);
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        IconButton(
            icon: const Icon(Icons.undo),
            onPressed: _undoStack.isEmpty
                ? null
                : () => setState(() {
                      _redoStack.add(_encode());
                      _decode(_undoStack.removeLast());
                    })),
        IconButton(
            icon: const Icon(Icons.redo),
            onPressed: _redoStack.isEmpty
                ? null
                : () => setState(() {
                      _undoStack.add(_encode());
                      _decode(_redoStack.removeLast());
                    })),
      ]),
      body: PastelBackground(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : _addCamera,
                  icon: const Icon(Icons.photo_camera),
                  label: const Text('Camera'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : _addGallery,
                  icon: const Icon(Icons.photo_library),
                  label: const Text('Gallery'),
                ),
              ),
            ]),
          ),
          Expanded(
            child: items.isEmpty
                ? const Center(
                    child: Text(
                        'Add photos or scans.\nEach image becomes one PDF page.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: kMuted, fontSize: 16)))
                : Padding(
                    padding: const EdgeInsets.all(6),
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: previewPage.width / previewPage.height,
                        child: Card(
                          clipBehavior: Clip.antiAlias,
                          margin: EdgeInsets.zero,
                          color: Colors.white,
                          child: Stack(fit: StackFit.expand, children: [
                            if (_previewJpg != null)
                              Padding(
                                padding: EdgeInsets.all(
                                    margin * 0.55), // preview approximation
                                child: Image.memory(_previewJpg!,
                                    fit: fit == 'Fill'
                                        ? BoxFit.cover
                                        : fit == 'Stretch'
                                            ? BoxFit.fill
                                            : BoxFit.contain),
                              )
                            else
                              const Center(
                                  child: CircularProgressIndicator()),
                            if (watermark)
                              Center(
                                child: Transform.rotate(
                                  angle: -35 * math.pi / 180,
                                  child: Text(watermarkText,
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 22,
                                          color: Colors.grey
                                              .withValues(alpha: 0.35))),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    ),
                  ),
          ),
          if (items.isNotEmpty)
            SizedBox(
              height: 86,
              child: ReorderableListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: items.length,
                onReorder: (o, n) {
                  _pushHistory();
                  setState(() {
                    if (n > o) n--;
                    items.insert(n, items.removeAt(o));
                    selected = n;
                  });
                  _refreshPreview();
                },
                itemBuilder: (ctx, i) => GestureDetector(
                  key: ValueKey(items[i].id),
                  onTap: () {
                    setState(() => selected = i);
                    _refreshPreview();
                  },
                  child: Container(
                    width: 62,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: i == selected ? kPrimary : Colors.transparent,
                          width: 3),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Stack(fit: StackFit.expand, children: [
                        Image.memory(items[i].bytes, fit: BoxFit.cover),
                        Positioned(
                          left: 2,
                          bottom: 2,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(6)),
                            child: Text('${i + 1}',
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 11)),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          Container(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.34),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              children: [
                if (sel != null) ...[
                  Row(children: [
                    Expanded(
                        child: Text('Page ${selected + 1} of ${items.length}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w800))),
                    IconButton(
                      icon: const Icon(Icons.rotate_right),
                      tooltip: 'Rotate',
                      onPressed: () => _mutateSelected(
                          (it) => it.rotation = (it.rotation + 90) % 360),
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_back),
                      tooltip: 'Move earlier',
                      onPressed: selected == 0
                          ? null
                          : () {
                              _pushHistory();
                              setState(() {
                                items.insert(
                                    selected - 1, items.removeAt(selected));
                                selected--;
                              });
                            },
                    ),
                    IconButton(
                      icon: const Icon(Icons.arrow_forward),
                      tooltip: 'Move later',
                      onPressed: selected >= items.length - 1
                          ? null
                          : () {
                              _pushHistory();
                              setState(() {
                                items.insert(
                                    selected + 1, items.removeAt(selected));
                                selected++;
                              });
                            },
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Remove',
                      onPressed: () {
                        _pushHistory();
                        setState(() {
                          items.removeAt(selected);
                          selected =
                              items.isEmpty ? -1 : math.min(selected, items.length - 1);
                        });
                        _refreshPreview();
                      },
                    ),
                  ]),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Apply filter/crop/rotate to all pages'),
                    value: applyToAll,
                    onChanged: (v) => setState(() => applyToAll = v),
                  ),
                  _label('Filter'),
                  Wrap(spacing: 8, children: [
                    for (final f in ['None', 'Grey', 'B&W', 'Contrast', 'Warm', 'Cool'])
                      ChoiceChip(
                        label: Text(f),
                        selected: sel.filter == f,
                        onSelected: (_) =>
                            _mutateSelected((it) => it.filter = f),
                      ),
                  ]),
                  _label('Crop (trim edges)'),
                  Wrap(spacing: 8, children: [
                    for (final (label, v) in [
                      ('Full', 0.0),
                      ('Trim 5%', 0.05),
                      ('Trim 10%', 0.10),
                      ('Trim 20%', 0.20),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: sel.cropL == v,
                        onSelected: (_) => _mutateSelected((it) {
                          it.cropL = v;
                          it.cropR = v;
                          it.cropT = v;
                          it.cropB = v;
                        }),
                      ),
                  ]),
                  _sliderRow('Left crop', sel.cropL * 100, 0, 40,
                      (v) => _mutateSelected((it) => it.cropL = v / 100,
                          history: false, refresh: false),
                      onStart: _pushHistory, onEnd: _refreshPreview),
                  _sliderRow('Top crop', sel.cropT * 100, 0, 40,
                      (v) => _mutateSelected((it) => it.cropT = v / 100,
                          history: false, refresh: false),
                      onStart: _pushHistory, onEnd: _refreshPreview),
                ],
                _label('Fit on page'),
                Wrap(spacing: 8, children: [
                  for (final f in ['Fit', 'Fill', 'Stretch'])
                    ChoiceChip(
                      label: Text(f),
                      selected: fit == f,
                      onSelected: (_) {
                        _pushHistory();
                        setState(() => fit = f);
                      },
                    ),
                ]),
                _label('Page size'),
                Wrap(spacing: 8, children: [
                  for (final p in ['Auto', 'A4', 'Letter', 'Legal', 'Square'])
                    ChoiceChip(
                      label: Text(p),
                      selected: pageSizeName == p,
                      onSelected: (_) {
                        _pushHistory();
                        setState(() => pageSizeName = p);
                      },
                    ),
                ]),
                _label('Orientation'),
                Wrap(spacing: 8, children: [
                  for (final o in ['Auto', 'Portrait', 'Landscape'])
                    ChoiceChip(
                      label: Text(o),
                      selected: orientation == o,
                      onSelected: (_) {
                        _pushHistory();
                        setState(() => orientation = o);
                      },
                    ),
                ]),
                _sliderRow('Margin', margin, 0, 72,
                    (v) => setState(() => margin = v),
                    display: '${margin.round()} pt'),
                _sliderRow('JPEG quality', quality, 40, 100,
                    (v) => setState(() => quality = v),
                    display: '${quality.round()}%'),
                _sliderRow('Max dimension', maxDim, 800, 3500,
                    (v) => setState(() => maxDim = v),
                    display: '${maxDim.round()} px'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Watermark: $watermarkText'),
                  value: watermark,
                  onChanged: (v) => setState(() => watermark = v),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: FilledButton.icon(
              onPressed: busy || items.isEmpty ? null : _save,
              icon: const Icon(Icons.picture_as_pdf),
              label: Text(busy
                  ? 'Working…'
                  : 'Make PDF (${items.length} page${items.length == 1 ? '' : 's'}) & Save'),
            ),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Text to PDF
// ---------------------------------------------------------------------------

class _Block {
  String kind; // heading | paragraph | image
  String text;
  bool bold, italic, underline;
  double size;
  Color color;
  Color? highlight;
  String align; // Left | Centre | Right | Justify
  Uint8List? imageBytes;
  double imageWidth; // fraction of text width
  _Block({
    this.kind = 'paragraph',
    this.text = '',
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.size = 14,
    this.color = const Color(0xFF2D2440),
    this.highlight,
    this.align = 'Left',
    this.imageBytes,
    this.imageWidth = 0.8,
  });
}

class ProTextToPdf extends StatefulWidget {
  const ProTextToPdf({super.key});
  @override
  State<ProTextToPdf> createState() => _ProTextToPdfState();
}

class _ProTextToPdfState extends State<ProTextToPdf> {
  final _title = TextEditingController();
  final List<_Block> blocks = [_Block(text: '')];
  int selected = 0;
  String pageSizeName = 'A4'; // A4 | A5 | Letter | Legal | Square
  bool landscape = false;
  double margin = 42;
  double lineSpacing = 1.45;
  bool busy = false;
  final Map<int, TextEditingController> _ctrls = {};
  final List<String> _undoStack = [];
  final List<String> _redoStack = [];

  Size get _pageSize {
    var base = switch (pageSizeName) {
      'A5' => const Size(420, 595),
      'Letter' => PdfPageSize.letter,
      'Legal' => PdfPageSize.legal,
      'Square' => const Size(595, 595),
      _ => PdfPageSize.a4,
    };
    if (landscape) base = Size(base.height, base.width);
    return base;
  }

  _Block? get _sel =>
      selected >= 0 && selected < blocks.length ? blocks[selected] : null;

  TextEditingController _ctrlFor(int i) => _ctrls.putIfAbsent(
      i, () => TextEditingController(text: blocks[i].text));

  String _encode() => jsonEncode({
        'title': _title.text,
        'ps': pageSizeName,
        'land': landscape,
        'margin': margin,
        'ls': lineSpacing,
        'sel': selected,
        'blocks': blocks
            .map((b) => {
                  'k': b.kind, 't': b.text, 'b': b.bold, 'i': b.italic,
                  'u': b.underline, 's': b.size, 'c': b.color.toARGB32(),
                  'h': b.highlight?.toARGB32(), 'a': b.align,
                  'iw': b.imageWidth,
                  'img': b.imageBytes == null
                      ? null
                      : base64Encode(b.imageBytes!),
                })
            .toList(),
      });

  void _decode(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    _title.text = j['title'] ?? '';
    pageSizeName = j['ps'] ?? 'A4';
    landscape = j['land'] == true;
    margin = (j['margin'] as num).toDouble();
    lineSpacing = (j['ls'] as num).toDouble();
    blocks
      ..clear()
      ..addAll((j['blocks'] as List).map((e) {
        final m = Map<String, dynamic>.from(e as Map);
        return _Block(
          kind: m['k'] ?? 'paragraph',
          text: m['t'] ?? '',
          bold: m['b'] == true,
          italic: m['i'] == true,
          underline: m['u'] == true,
          size: (m['s'] as num).toDouble(),
          color: Color(m['c'] as int),
          highlight: m['h'] == null ? null : Color(m['h'] as int),
          align: m['a'] ?? 'Left',
          imageWidth: (m['iw'] as num).toDouble(),
          imageBytes:
              m['img'] == null ? null : base64Decode(m['img'] as String),
        );
      }));
    selected = (j['sel'] as int).clamp(0, blocks.length - 1);
    for (final c in _ctrls.values) {
      c.dispose();
    }
    _ctrls.clear();
  }

  void _pushHistory() {
    _undoStack.add(_encode());
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  @override
  void dispose() {
    _title.dispose();
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _addImageBlock() async {
    final x = await pickImageWithPermission(context,
        source: ImageSource.gallery);
    if (x == null) return;
    final b = await x.readAsBytes();
    _pushHistory();
    setState(() {
      blocks.insert(selected + 1,
          _Block(kind: 'image', imageBytes: b, text: ''));
      selected++;
    });
    if (mounted) _celebrate(context, FeedbackKind.image, big: false);
  }

  PdfTextAlignment _pdfAlign(String a) => switch (a) {
        'Centre' => PdfTextAlignment.center,
        'Right' => PdfTextAlignment.right,
        'Justify' => PdfTextAlignment.justify,
        _ => PdfTextAlignment.left,
      };

  TextAlign _flutterAlign(String a) => switch (a) {
        'Centre' => TextAlign.center,
        'Right' => TextAlign.right,
        'Justify' => TextAlign.justify,
        _ => TextAlign.left,
      };

  /// Word-wraps [text] to [maxWidth] using real font metrics.
  List<String> _wrap(String text, PdfStandardFont font, double maxWidth) {
    final lines = <String>[];
    for (final para in text.split('\n')) {
      if (para.trim().isEmpty) {
        lines.add('');
        continue;
      }
      var line = '';
      for (final word in para.split(RegExp(r'\s+'))) {
        final trial = line.isEmpty ? word : '$line $word';
        if (font.measureString(trial).width <= maxWidth || line.isEmpty) {
          line = trial;
        } else {
          lines.add(line);
          line = word;
        }
      }
      if (line.isNotEmpty) lines.add(line);
    }
    return lines;
  }

  Future<void> _save() async {
    final hasContent = _title.text.trim().isNotEmpty ||
        blocks.any((b) => b.text.trim().isNotEmpty || b.imageBytes != null);
    if (!hasContent || busy) {
      if (!hasContent) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Write something first.')));
      }
      return;
    }
    setState(() => busy = true);
    try {
      final doc = PdfDocument();
      doc.pageSettings.size = _pageSize;
      doc.pageSettings.margins.all = margin;
      var page = doc.pages.add();
      final client = page.getClientSize();
      var y = 0.0;
      void newPage() {
        page = doc.pages.add();
        y = 0;
      }

      if (_title.text.trim().isNotEmpty) {
        page.graphics.drawString(
          _title.text.trim(),
          _font('Helvetica', 24, bold: true),
          brush: PdfSolidBrush(_pdfColor(const Color(0xFF2D2440))),
          bounds: Rect.fromLTWH(0, y, client.width, 34),
          format: PdfStringFormat(alignment: PdfTextAlignment.center),
        );
        y += 48;
      }
      for (final block in blocks) {
        if (block.kind == 'image' && block.imageBytes != null) {
          final decoded = img.decodeImage(block.imageBytes!);
          final aspect = decoded == null || decoded.width == 0
              ? 0.6
              : decoded.height / decoded.width;
          final w = client.width * block.imageWidth.clamp(0.15, 1.0);
          final h = w * aspect;
          if (y + h > client.height) newPage();
          page.graphics.drawImage(PdfBitmap(block.imageBytes!),
              Rect.fromLTWH((client.width - w) / 2, y, w, h));
          y += h + 12;
          continue;
        }
        if (block.text.trim().isEmpty) {
          y += block.size;
          continue;
        }
        final font =
            _font('Helvetica', block.size, bold: block.bold, italic: block.italic);
        final lineH = block.size * lineSpacing;
        for (final line in _wrap(block.text, font, client.width)) {
          if (y + lineH > client.height) newPage();
          if (line.isNotEmpty) {
            final lineW = font.measureString(line).width;
            final x = switch (block.align) {
              'Centre' => (client.width - lineW) / 2,
              'Right' => client.width - lineW,
              _ => 0.0,
            };
            if (block.highlight != null) {
              page.graphics.drawRectangle(
                brush: PdfSolidBrush(_pdfColor(block.highlight!)),
                bounds: Rect.fromLTWH(x - 2, y, lineW + 4, lineH),
              );
            }
            page.graphics.drawString(line, font,
                brush: PdfSolidBrush(_pdfColor(block.color)),
                bounds: Rect.fromLTWH(
                    block.align == 'Justify' ? 0 : x, y, client.width, lineH),
                format: PdfStringFormat(alignment: _pdfAlign(block.align)));
            if (block.underline) {
              page.graphics.drawLine(
                PdfPen(_pdfColor(block.color), width: 1),
                Offset(x, y + block.size + 3),
                Offset(x + lineW, y + block.size + 3),
              );
            }
          }
          y += lineH;
        }
        y += 8; // paragraph gap
      }
      final bytes = Uint8List.fromList(await doc.save());
      doc.dispose();
      if (!mounted) return;
      await showSmartSaveSheet(
        context,
        pdfBytes: bytes,
        defaultName:
            _title.text.trim().isEmpty ? 'text-pdf' : _title.text.trim(),
      );
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _pageShapeChip(String name, Size size) {
    final ratio = size.width / size.height;
    final h = 44.0;
    final w = (h * ratio).clamp(22.0, 52.0);
    final sel = pageSizeName == name;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: GestureDetector(
        onTap: () {
          _pushHistory();
          setState(() => pageSizeName = name);
          _celebrate(context, FeedbackKind.page, big: false);
        },
        child: Column(children: [
          Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: sel ? const Color(0xFFEAF2FF) : Colors.white,
              border: Border.all(
                  color: sel ? kPrimary : const Color(0xFFD8D0EA),
                  width: sel ? 2.5 : 1),
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Icon(Icons.description,
                size: 16, color: Color(0xFFB9AEDD)),
          ),
          const SizedBox(height: 4),
          Text(name,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: sel ? FontWeight.w900 : FontWeight.w600)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sel = _sel;
    final page = _pageSize;
    return Scaffold(
      appBar: AppBar(title: const Text('Text to PDF (Pro)'), actions: [
        IconButton(
            icon: const Icon(Icons.undo),
            onPressed: _undoStack.isEmpty
                ? null
                : () => setState(() {
                      _redoStack.add(_encode());
                      _decode(_undoStack.removeLast());
                    })),
        IconButton(
            icon: const Icon(Icons.redo),
            onPressed: _redoStack.isEmpty
                ? null
                : () => setState(() {
                      _undoStack.add(_encode());
                      _decode(_redoStack.removeLast());
                    })),
      ]),
      body: PastelBackground(
        child: Column(children: [
          // Live page preview
          Expanded(
            flex: 5,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Center(
                child: AspectRatio(
                  aspectRatio: page.width / page.height,
                  child: Card(
                    margin: EdgeInsets.zero,
                    color: Colors.white,
                    clipBehavior: Clip.antiAlias,
                    child: LayoutBuilder(builder: (ctx, cons) {
                      final scale = cons.maxWidth / page.width;
                      return SingleChildScrollView(
                        physics: const NeverScrollableScrollPhysics(),
                        padding: EdgeInsets.all(margin * scale),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_title.text.trim().isNotEmpty)
                              Text(_title.text.trim(),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 24 * scale,
                                      fontWeight: FontWeight.bold)),
                            for (final b in blocks)
                              if (b.kind == 'image' && b.imageBytes != null)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  child: FractionallySizedBox(
                                    widthFactor: b.imageWidth.clamp(0.15, 1.0),
                                    child: Image.memory(b.imageBytes!,
                                        fit: BoxFit.contain),
                                  ),
                                )
                              else if (b.text.trim().isNotEmpty)
                                Text(
                                  b.text,
                                  textAlign: _flutterAlign(b.align),
                                  style: TextStyle(
                                    fontSize: b.size * scale,
                                    height: lineSpacing,
                                    color: b.color,
                                    backgroundColor: b.highlight,
                                    fontWeight: b.bold
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    fontStyle: b.italic
                                        ? FontStyle.italic
                                        : FontStyle.normal,
                                    decoration: b.underline
                                        ? TextDecoration.underline
                                        : null,
                                  ),
                                ),
                          ],
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 4,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              children: [
                TextField(
                  controller: _title,
                  decoration: const InputDecoration(
                      labelText: 'Title (big, at the top)'),
                  onChanged: (_) => setState(() {}),
                ),
                _label('Page size'),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    _pageShapeChip('A4', PdfPageSize.a4),
                    _pageShapeChip('A5', const Size(420, 595)),
                    _pageShapeChip('Letter', PdfPageSize.letter),
                    _pageShapeChip('Legal', PdfPageSize.legal),
                    _pageShapeChip('Square', const Size(595, 595)),
                  ]),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Landscape'),
                  value: landscape,
                  onChanged: (v) {
                    _pushHistory();
                    setState(() => landscape = v);
                  },
                ),
                _sliderRow('Margin', margin, 18, 90,
                    (v) => setState(() => margin = v),
                    display: '${margin.round()} pt'),
                _sliderRow('Line spacing', lineSpacing, 1.1, 2.0,
                    (v) => setState(() => lineSpacing = v),
                    display: lineSpacing.toStringAsFixed(2)),
                const Card(
                  color: Color(0xFFFFF3D6),
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      'Hindi note: you can type Hindi here and it previews correctly, but the built-in PDF font does not include Devanagari glyphs, so Hindi may appear as boxes in the saved PDF. English renders perfectly.',
                      style: TextStyle(fontSize: 13, height: 1.4),
                    ),
                  ),
                ),
                _label('Content blocks (tap one to style it)'),
                for (var i = 0; i < blocks.length; i++) ...[
                  Card(
                    color: i == selected
                        ? const Color(0xFFEAF2FF)
                        : Colors.white,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(children: [
                        Row(children: [
                          Icon(
                              blocks[i].kind == 'image'
                                  ? Icons.image
                                  : blocks[i].kind == 'heading'
                                      ? Icons.title
                                      : Icons.notes,
                              size: 18,
                              color: kPrimary),
                          const SizedBox(width: 6),
                          Expanded(
                              child: Text(
                                  blocks[i].kind == 'image'
                                      ? 'Image block'
                                      : blocks[i].kind == 'heading'
                                          ? 'Heading'
                                          : 'Paragraph',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700))),
                          IconButton(
                            icon: const Icon(Icons.arrow_upward, size: 18),
                            onPressed: i == 0
                                ? null
                                : () {
                                    _pushHistory();
                                    setState(() {
                                      blocks.insert(
                                          i - 1, blocks.removeAt(i));
                                      selected = i - 1;
                                      _ctrls.clear();
                                    });
                                  },
                          ),
                          IconButton(
                            icon: const Icon(Icons.arrow_downward, size: 18),
                            onPressed: i >= blocks.length - 1
                                ? null
                                : () {
                                    _pushHistory();
                                    setState(() {
                                      blocks.insert(
                                          i + 1, blocks.removeAt(i));
                                      selected = i + 1;
                                      _ctrls.clear();
                                    });
                                  },
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: blocks.length == 1
                                ? null
                                : () {
                                    _pushHistory();
                                    setState(() {
                                      blocks.removeAt(i);
                                      selected =
                                          math.min(selected, blocks.length - 1);
                                      _ctrls.clear();
                                    });
                                  },
                          ),
                        ]),
                        if (blocks[i].kind == 'image' &&
                            blocks[i].imageBytes != null)
                          Image.memory(blocks[i].imageBytes!,
                              height: 90, fit: BoxFit.contain)
                        else
                          TextField(
                            controller: _ctrlFor(i),
                            minLines: blocks[i].kind == 'heading' ? 1 : 3,
                            maxLines: 8,
                            decoration: const InputDecoration(
                                hintText: 'Write here…'),
                            onTap: () => setState(() => selected = i),
                            onChanged: (v) =>
                                setState(() => blocks[i].text = v),
                          ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Wrap(spacing: 8, children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.notes),
                    label: const Text('Add paragraph'),
                    onPressed: () {
                      _pushHistory();
                      setState(() {
                        blocks.add(_Block());
                        selected = blocks.length - 1;
                      });
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.title),
                    label: const Text('Add heading'),
                    onPressed: () {
                      _pushHistory();
                      setState(() {
                        blocks.add(_Block(
                            kind: 'heading', size: 20, bold: true));
                        selected = blocks.length - 1;
                      });
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.add_photo_alternate),
                    label: const Text('Add image'),
                    onPressed: _addImageBlock,
                  ),
                ]),
                if (sel != null && sel.kind != 'image') ...[
                  _label('Style for selected block'),
                  Wrap(spacing: 8, children: [
                    FilterChip(
                      label: const Text('Bold'),
                      selected: sel.bold,
                      onSelected: (v) {
                        _pushHistory();
                        setState(() => sel.bold = v);
                      },
                    ),
                    FilterChip(
                      label: const Text('Italic'),
                      selected: sel.italic,
                      onSelected: (v) {
                        _pushHistory();
                        setState(() => sel.italic = v);
                      },
                    ),
                    FilterChip(
                      label: const Text('Underline'),
                      selected: sel.underline,
                      onSelected: (v) {
                        _pushHistory();
                        setState(() => sel.underline = v);
                      },
                    ),
                    for (final a in ['Left', 'Centre', 'Right', 'Justify'])
                      ChoiceChip(
                        label: Text(a),
                        selected: sel.align == a,
                        onSelected: (_) {
                          _pushHistory();
                          setState(() => sel.align = a);
                        },
                      ),
                  ]),
                  _sliderRow('Font size', sel.size, 9, 36,
                      (v) => setState(() => sel.size = v)),
                  _label('Text colour'),
                  _colorRow(sel.color, (c) {
                    _pushHistory();
                    setState(() => sel.color = c);
                  }),
                  _label('Highlight'),
                  Wrap(spacing: 8, children: [
                    ChoiceChip(
                      label: const Text('None'),
                      selected: sel.highlight == null,
                      onSelected: (_) {
                        _pushHistory();
                        setState(() => sel.highlight = null);
                      },
                    ),
                    for (final c in [
                      const Color(0xFFFFF096),
                      const Color(0xFFB8F1CC),
                      const Color(0xFFFFD1E8),
                      const Color(0xFFBDE0FE),
                    ])
                      ChoiceChip(
                        label: const Text('  '),
                        backgroundColor: c,
                        selected: sel.highlight == c,
                        onSelected: (_) {
                          _pushHistory();
                          setState(() => sel.highlight = c);
                        },
                      ),
                  ]),
                ],
                if (sel != null && sel.kind == 'image')
                  _sliderRow('Image width', sel.imageWidth * 100, 20, 100,
                      (v) => setState(() => sel.imageWidth = v / 100),
                      display: '${(sel.imageWidth * 100).round()}%'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: FilledButton.icon(
              onPressed: busy ? null : _save,
              icon: const Icon(Icons.picture_as_pdf),
              label: Text(busy ? 'Working…' : 'Make PDF & Save'),
            ),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Pro Compress
// ---------------------------------------------------------------------------

class ProCompress extends StatefulWidget {
  final Uint8List? initialBytes;
  final String? initialName;
  final String? originalPath;
  const ProCompress(
      {super.key, this.initialBytes, this.initialName, this.originalPath});
  @override
  State<ProCompress> createState() => _ProCompressState();
}

class _ProCompressState extends _ProPdfState<ProCompress> {
  double strength = 50;
  final _strengthCtrl = TextEditingController(text: '50');
  final _targetCtrl = TextEditingController();
  String targetUnit = 'KB';
  bool useTarget = false;
  Uint8List? _result;
  double? _progress;
  String _status = '';
  bool _cancelled = false;
  Uint8List? _qualityPreview;
  int _previewToken = 0;

  @override
  String get title => 'Compress PDF (Pro)';
  @override
  String get fallbackBase => 'document';
  @override
  bool get supportsHistory => true;
  @override
  String encodeState() => jsonEncode(
      {'s': strength, 'useTarget': useTarget, 'unit': targetUnit});
  @override
  void decodeState(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    strength = (j['s'] as num).toDouble();
    _strengthCtrl.text = strength.round().toString();
    useTarget = j['useTarget'] == true;
    targetUnit = j['unit'] ?? 'KB';
    _result = null;
    _refreshQualityPreview();
  }

  @override
  void initState() {
    super.initState();
    initSource(widget.initialBytes, widget.initialName, widget.originalPath);
    _refreshQualityPreview();
  }

  @override
  void dispose() {
    _strengthCtrl.dispose();
    _targetCtrl.dispose();
    super.dispose();
  }

  @override
  void onPicked() {
    setState(() => _result = null);
    _refreshQualityPreview();
  }

  int get _estimated =>
      bytes == null ? 0 : estimateCompressedSize(bytes!.length, strength);

  int? get _targetBytes {
    final v = double.tryParse(_targetCtrl.text.trim());
    if (v == null || v <= 0) return null;
    return (v * (targetUnit == 'MB' ? 1024 * 1024 : 1024)).round();
  }

  void _setStrength(double v, {bool history = false}) {
    if (history) pushHistory();
    setState(() {
      strength = v.clamp(10, 90);
      _strengthCtrl.text = strength.round().toString();
      _result = null;
    });
    _refreshQualityPreview();
  }

  /// Renders page 1 at the compression settings so quality loss is visible.
  Future<void> _refreshQualityPreview() async {
    if (bytes == null) return;
    final token = ++_previewToken;
    final dpi = strength <= 30 ? 120.0 : 220 - (strength - 30) * 2.5;
    final quality = strength <= 30 ? 92 : (92 - (strength - 30) * 0.95).round();
    try {
      await for (final raster
          in Printing.raster(bytes!, pages: [pageIndex], dpi: dpi)) {
        final decoded = img.decodePng(await raster.toPng());
        if (decoded == null) return;
        final jpg = img.encodeJpg(decoded, quality: quality.clamp(10, 100));
        if (mounted && token == _previewToken) {
          setState(() => _qualityPreview = jpg);
        }
      }
    } catch (_) {}
  }

  @override
  void goToPage(int i) {
    super.goToPage(i);
    _refreshQualityPreview();
  }

  Future<Uint8List> _build(double s) => compressPdfBytes(bytes!, s,
      onProgress: (p, status) {
        if (mounted) {
          setState(() {
            _progress = p;
            _status = status;
          });
        }
      },
      isCancelled: () => _cancelled);

  Future<void> _compress() async {
    if (bytes == null || busy) return;
    setState(() {
      busy = true;
      _cancelled = false;
      _progress = null;
      _status = 'Compressing…';
      _result = null;
    });
    try {
      Uint8List result;
      final target = useTarget ? _targetBytes : null;
      if (target != null) {
        // Search strength until the output fits the target (max 4 builds).
        var lo = 10.0, hi = 90.0, guess = strength;
        Uint8List? best;
        for (var attempt = 0; attempt < 4; attempt++) {
          if (_cancelled) throw 'Cancelled';
          if (mounted) {
            setState(() =>
                _status = 'Trying ${guess.round()}% (attempt ${attempt + 1}/4)…');
          }
          final built = await _build(guess);
          if (built.length <= target) {
            best = built;
            hi = guess;
            if (target - built.length < target * 0.08) break;
          } else {
            lo = guess;
            best ??= built;
            if (attempt == 3) best = built;
          }
          final next = (lo + hi) / 2;
          if ((next - guess).abs() < 2) {
            guess = next;
            break;
          }
          guess = next;
        }
        result = best!;
        if (mounted) {
          setState(() {
            strength = guess.clamp(10, 90);
            _strengthCtrl.text = strength.round().toString();
          });
        }
      } else {
        result = await _build(strength);
      }
      if (!mounted) return;
      setState(() => _result = result);
      _celebrate(context, FeedbackKind.compress,
          message:
              '${formatFileSize(bytes!.length)} → ${formatFileSize(result.length)}');
    } catch (e) {
      if (mounted && !e.toString().contains('Cancelled')) {
        await showError(context, e);
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          _progress = null;
          _status = '';
        });
      }
    }
  }

  Future<void> _saveResult() async {
    final result = _result;
    if (result == null) return;
    await showSmartSaveSheet(
      context,
      pdfBytes: result,
      defaultName: '${_baseOf(name, fallbackBase)}-compressed',
      originalPath: originalPath,
    );
  }

  @override
  Widget build(BuildContext context) {
    final before = bytes?.length ?? 0;
    final after = _result?.length ?? _estimated;
    final savedPct =
        before == 0 ? 0 : ((1 - after / before) * 100).clamp(0, 99).round();
    return editorScaffold(
      saveLabel: _result == null ? 'Compress first' : 'Save Compressed PDF',
      saveIcon: Icons.compress,
      onSave: _result == null ? null : _saveResult,
      preview: pagePreview(
        overlay: (preview, scale) => _qualityPreview == null
            ? const SizedBox.shrink()
            : Stack(fit: StackFit.expand, children: [
                Image.memory(_qualityPreview!, fit: BoxFit.fill),
                Positioned(
                  left: 8,
                  bottom: 8,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(8)),
                    child: Text(
                        strength <= 30
                            ? 'Quality preview (text stays selectable)'
                            : 'Quality preview at ${strength.round()}%',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 11)),
                  ),
                ),
              ]),
      ),
      controls: [
        if (bytes != null) ...[
          Row(children: [
            Expanded(
              child: Card(
                color: const Color(0xFFFFE8E8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(children: [
                    const Text('Before',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                    Text(formatFileSize(before),
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 17)),
                  ]),
                ),
              ),
            ),
            const Icon(Icons.arrow_forward, color: kPrimary),
            Expanded(
              child: Card(
                color: const Color(0xFFE6FBF3),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(children: [
                    Text(_result == null ? 'Estimated after' : 'After',
                        style: const TextStyle(color: kMuted, fontSize: 12)),
                    Text(formatFileSize(after),
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 17)),
                  ]),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Chip(
                label: Text('-$savedPct%'),
                backgroundColor: const Color(0xFFE6FBF3)),
          ]),
        ],
        _label('Compression strength'),
        Row(children: [
          const Text('10%'),
          Expanded(
            child: Slider(
              value: strength,
              min: 10,
              max: 90,
              divisions: 80,
              label: '${strength.round()}%',
              onChangeStart: (_) => pushHistory(),
              onChanged: busy ? null : (v) => _setStrength(v),
            ),
          ),
          const Text('90%'),
          const SizedBox(width: 10),
          SizedBox(
            width: 64,
            child: TextField(
              controller: _strengthCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(suffixText: '%'),
              onSubmitted: (v) {
                final parsed = double.tryParse(v);
                if (parsed != null) _setStrength(parsed, history: true);
              },
            ),
          ),
        ]),
        Wrap(spacing: 8, children: [
          for (final (label, value) in [
            ('Light 20%', 20.0),
            ('Balanced 50%', 50.0),
            ('Strong 75%', 75.0),
            ('Maximum 90%', 90.0),
          ])
            ChoiceChip(
              label: Text(label),
              selected: strength == value,
              onSelected: busy ? null : (_) => _setStrength(value, history: true),
            ),
        ]),
        Text(
          strength <= 30
              ? 'Light mode keeps text selectable and only recompresses the file.'
              : 'Pages become images above 30% — text will not be selectable, but the file gets much smaller.',
          style: const TextStyle(color: kMuted, fontSize: 13),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Target file size'),
          subtitle: const Text('We adjust strength until it fits.'),
          value: useTarget,
          onChanged: busy
              ? null
              : (v) {
                  pushHistory();
                  setState(() => useTarget = v);
                },
        ),
        if (useTarget)
          Row(children: [
            Expanded(
              child: TextField(
                controller: _targetCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'Target size', hintText: 'e.g. 500'),
              ),
            ),
            const SizedBox(width: 10),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'KB', label: Text('KB')),
                ButtonSegment(value: 'MB', label: Text('MB')),
              ],
              selected: {targetUnit},
              onSelectionChanged: (s) => setState(() => targetUnit = s.first),
            ),
          ]),
        if (busy) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: _progress, minHeight: 8),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: Text(_status, style: const TextStyle(color: kMuted))),
            TextButton(
              onPressed: () => setState(() => _cancelled = true),
              child: const Text('Cancel'),
            ),
          ]),
        ],
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: busy || bytes == null ? null : _compress,
          icon: const Icon(Icons.compress),
          label: Text(busy ? 'Compressing…' : 'Compress now'),
        ),
      ],
    );
  }
}
