import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'feedback.dart';
import 'large_file.dart';
import 'part5.dart' show pickPdf, pdfPickerCard, err;
import 'theme.dart';
import 'utils.dart';

// ---------- Library (Recent / Favorite / Folder / Recycle / Import) ----------
class LibEntry {
  String name;
  String path;
  bool favorite;
  String folder;
  bool deleted;
  int date;
  String uri; // Persistable content:// URI for a phone file outside the app.
  int size;
  LibEntry(this.name, this.path,
      {this.favorite = false,
      this.folder = '',
      this.deleted = false,
      this.date = 0,
      this.uri = '',
      this.size = 0});
  bool get isExternal => uri.startsWith('content://');
  String get key => isExternal ? uri : path;
  Map<String, dynamic> toJson() => {
        'name': name, 'path': path, 'favorite': favorite,
        'folder': folder, 'deleted': deleted, 'date': date,
        'uri': uri, 'size': size
      };
  factory LibEntry.fromJson(Map<String, dynamic> j) => LibEntry(
        j['name'] ?? '', j['path'] ?? '',
        favorite: j['favorite'] == true,
        folder: j['folder'] ?? '',
        deleted: j['deleted'] == true,
        date: (j['date'] ?? 0) as int,
        uri: j['uri'] ?? '',
        size: (j['size'] ?? 0) as int,
      );
}

class Library {
  static Future<Directory> dir() async {
    final d = await getApplicationDocumentsDirectory();
    final lib = Directory('${d.path}/library');
    if (!await lib.exists()) await lib.create(recursive: true);
    return lib;
  }

  static Future<File> _meta() async =>
      File('${(await dir()).path}/metadata.json');

  static Future<List<LibEntry>> load() async {
    final entries = <String, LibEntry>{};
    try {
      final f = await _meta();
      if (await f.exists()) {
        for (final j in jsonDecode(await f.readAsString()) as List) {
          final e = LibEntry.fromJson(Map<String, dynamic>.from(j));
          entries[e.key] = e;
        }
      }
    } catch (_) {}
    // App docs + library me padi saari PDF recent me dikhao.
    final docs = await getApplicationDocumentsDirectory();
    for (final base in [docs, await dir()]) {
      if (!await base.exists()) continue;
      await for (final e in base.list()) {
        if (e is File && e.path.toLowerCase().endsWith('.pdf') && !e.path.contains('/recent_cache/')) {
          entries.putIfAbsent(
              e.path,
              () => LibEntry(e.path.split('/').last, e.path,
                  date: e.statSync().modified.millisecondsSinceEpoch));
        }
      }
    }
    final list = entries.values
        .where((e) => e.isExternal || File(e.path).existsSync())
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  /// Remember a phone document: persistable URI (original location,
  /// reopened first) PLUS a private cached copy, so Recent still opens
  /// if the URI grant is lost / file moved. Cache path lives in `path`.
  static Future<void> rememberExternal(
      String name, String uri, int size,
      {Uint8List? bytes, String? cachePath}) async {
    if (!uri.startsWith('content://')) return;
    final list = await load();
    final old = list.where((e) => e.uri == uri).firstOrNull;
    var storedCachePath = cachePath ?? old?.path ?? '';
    // Large files: metadata/URI only. Never write another full
    // byte copy into Recent cache.
    if (bytes != null &&
        bytes.isNotEmpty &&
        !isLargeDocumentSize(size) &&
        !isLargeDocumentSize(bytes.length)) {
      try {
        final d = Directory('${(await dir()).path}/recent_cache');
        await d.create(recursive: true);
        final ext = name.contains('.') ? name.split('.').last : 'pdf';
        final f = File('${d.path}/${uri.hashCode.abs()}.$ext');
        if (!await f.exists() || await f.length() != bytes.length) {
          await f.writeAsBytes(bytes, flush: true);
        }
        storedCachePath = f.path;
      } catch (_) {}
    }
    list.removeWhere((e) => e.uri == uri);
    list.insert(
        0,
        LibEntry(name, storedCachePath,
            favorite: old?.favorite ?? false,
            folder: old?.folder ?? '',
            date: DateTime.now().millisecondsSinceEpoch,
            uri: uri,
            size: size));
    await save(list);
  }

  /// Cached file for a Recent entry, or null. Callers must check
  /// its size before deciding whether bytes are safe to load.
  static Future<File?> cachedFile(LibEntry e) async {
    if (e.path.isEmpty) return null;
    try {
      final f = File(e.path);
      if (await f.exists() && await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  /// Cached-copy bytes for a small Recent entry, or null. Large
  /// cached files deliberately return null here so no caller can
  /// accidentally load them whole into memory.
  static Future<Uint8List?> cachedBytes(LibEntry e) async {
    final f = await cachedFile(e);
    if (f == null) return null;
    if (isLargeDocumentSize(await f.length())) return null;
    return f.readAsBytes();
  }

  /// Home delete: app-owned files are deleted; a phone file is only
  /// forgotten (its original in phone storage is never touched).
  static Future<void> deleteFromHome(LibEntry entry) async {
    if (entry.path.contains('/recent_cache/')) {
      try { await File(entry.path).delete(); } catch (_) {}
    }
    if (!entry.isExternal && entry.path.isNotEmpty) {
      final docs = await getApplicationDocumentsDirectory();
      final file = File(entry.path);
      // Only delete files the app itself owns.
      if (entry.path.startsWith('${docs.path}/') && await file.exists()) {
        await file.delete();
      }
    }
    final list = await load();
    list.removeWhere((e) => e.key == entry.key);
    await save(list);
  }

  static Future<void> save(List<LibEntry> list) async {
    final f = await _meta();
    await f.writeAsString(jsonEncode(list.map((e) => e.toJson()).toList()));
  }

  static Future<LibEntry?> importPdf() async {
    final picked = await pickPdf();
    if (picked == null) return null;
    final size = await picked.length();
    final d = await dir();
    final f = File('${d.path}/${safeName(picked.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''))}.pdf');
    if (picked.path.isNotEmpty) {
      // Stream-copy in chunks; importing a >110 MB PDF must not
      // load it whole into Dart memory.
      final sink = f.openWrite();
      try {
        await sink.addStream(File(picked.path).openRead());
        await sink.flush();
      } finally {
        await sink.close();
      }
    } else if (!isLargeDocumentSize(size)) {
      await f.writeAsBytes(await picked.readAsBytes(), flush: true);
    } else {
      throw 'This large PDF could not be imported safely from this picker. Open it from the Reader instead.';
    }
    final list = await load();
    final e = LibEntry(f.path.split('/').last, f.path,
        date: DateTime.now().millisecondsSinceEpoch,
        size: await f.length());
    list.removeWhere((x) => x.path == e.path);
    list.insert(0, e);
    await save(list);
    return e;
  }
}

enum LibraryMode { recent, favorite, folder, recycle, importFile }

class LibraryTool extends StatefulWidget {
  final LibraryMode mode;
  const LibraryTool({super.key, required this.mode});
  @override
  State<LibraryTool> createState() => _LibraryToolState();
}

class _LibraryToolState extends State<LibraryTool> {
  List<LibEntry> all = [];
  String folderFilter = '';
  bool loading = true;

  String get title => switch (widget.mode) {
        LibraryMode.recent => 'Recent',
        LibraryMode.favorite => 'Favorite',
        LibraryMode.folder => 'Folder',
        LibraryMode.recycle => 'Recycle bin',
        LibraryMode.importFile => 'Import',
      };

  List<LibEntry> get shown => switch (widget.mode) {
        LibraryMode.recent => all.where((e) => !e.deleted).toList(),
        LibraryMode.favorite =>
          all.where((e) => e.favorite && !e.deleted).toList(),
        LibraryMode.folder => all
            .where((e) =>
                !e.deleted &&
                (folderFilter.isEmpty || e.folder == folderFilter))
            .toList(),
        LibraryMode.recycle => all.where((e) => e.deleted).toList(),
        LibraryMode.importFile => all.where((e) => !e.deleted).toList(),
      };

  Future<void> refresh() async {
    final l = await Library.load();
    if (mounted) {
      setState(() {
        all = l;
        loading = false;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> persist(FeedbackKind kind, [String? msg]) async {
    await Library.save(all);
    if (mounted) showActionFeedback(context, kind, message: msg);
    setState(() {});
  }

  Future<void> doImport() async {
    final e = await Library.importPdf();
    if (e != null) {
      await refresh();
      if (mounted) {
        showActionFeedback(context, FeedbackKind.importFile,
            message: 'Imported');
      }
    }
  }

  Future<void> moveToFolder(LibEntry e) async {
    final ctrl = TextEditingController(text: e.folder);
    final folders = all.map((x) => x.folder).where((f) => f.isNotEmpty).toSet();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Folder name'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: ctrl, decoration: const InputDecoration(hintText: 'e.g. Study, Work')),
          if (folders.isNotEmpty)
            Wrap(spacing: 6, children: [
              for (final f in folders)
                ActionChip(label: Text(f), onPressed: () => ctrl.text = f)
            ]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) {
      e.folder = ctrl.text.trim();
      await persist(FeedbackKind.folder, 'Moved to folder');
    }
  }

  @override
  Widget build(BuildContext context) {
    final folders = all.map((e) => e.folder).where((f) => f.isNotEmpty).toSet().toList();
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: doImport,
        icon: const Icon(Icons.file_download),
        label: const Text('Import PDF'),
      ),
      body: PastelBackground(
        child: loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.all(16), children: [
                if (widget.mode == LibraryMode.folder)
                  Wrap(spacing: 8, children: [
                    ChoiceChip(
                        label: const Text('All files'),
                        selected: folderFilter.isEmpty,
                        onSelected: (_) => setState(() => folderFilter = '')),
                    for (final f in folders)
                      ChoiceChip(
                          label: Text('📁 $f'),
                          selected: folderFilter == f,
                          onSelected: (_) => setState(() => folderFilter = f)),
                  ]),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 60),
                    child: Center(
                        child: Text(
                            widget.mode == LibraryMode.recycle
                                ? 'Recycle bin is empty'
                                : 'No files yet.\nImport a PDF below.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: kMuted, fontSize: 16))),
                  ),
                for (final e in shown)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.picture_as_pdf, color: Colors.red, size: 32),
                      title: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(e.isExternal ? 'Phone file' : (e.folder.isEmpty ? 'PDF file' : '📁 ${e.folder}')),
                      onTap: () async {
                        if (e.isExternal) return;
                        showActionFeedback(context, FeedbackKind.open, big: false);
                        await Share.shareXFiles([XFile(e.path)]);
                      },
                      trailing: PopupMenuButton<String>(
                        onSelected: (v) async {
                          switch (v) {
                            case 'fav':
                              e.favorite = !e.favorite;
                              await persist(FeedbackKind.star,
                                  e.favorite ? 'Added to favourites' : 'Removed from favourites');
                            case 'folder':
                              await moveToFolder(e);
                            case 'delete':
                              e.deleted = true;
                              await persist(FeedbackKind.delete, 'Moved to recycle bin');
                            case 'restore':
                              e.deleted = false;
                              await persist(FeedbackKind.recycle, 'Restored');
                            case 'permanent':
                              try { await File(e.path).delete(); } catch (_) {}
                              all.remove(e);
                              await persist(FeedbackKind.delete, 'Delete forever');
                            case 'share':
                              await Share.shareXFiles([XFile(e.path)]);
                          }
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'share', child: Text('Share / open')),
                          PopupMenuItem(value: 'fav', child: Text(e.favorite ? 'Remove from favourites' : 'Add to favourites ⭐')),
                          const PopupMenuItem(value: 'folder', child: Text('Move to folder')),
                          if (!e.deleted)
                            const PopupMenuItem(value: 'delete', child: Text('Move to recycle bin')),
                          if (e.deleted) ...[
                            const PopupMenuItem(value: 'restore', child: Text('Restore')),
                            const PopupMenuItem(value: 'permanent', child: Text('Delete forever')),
                          ],
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 80),
              ]),
      ),
    );
  }
}

// ---------- Print ----------
class PrintTool extends StatefulWidget {
  const PrintTool({super.key});
  @override
  State<PrintTool> createState() => _PrintToolState();
}

class _PrintToolState extends State<PrintTool> {
  Uint8List? bytes;
  String? name;
  int total = 0;

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    final b = await f.readAsBytes();
    final doc = PdfDocument(inputBytes: b);
    setState(() { bytes = b; name = f.name; total = doc.pages.count; });
    doc.dispose();
    if (mounted) showActionFeedback(context, FeedbackKind.add, message: '$total pages');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Print')),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            pdfPickerCard(name, total, pick),
            const SizedBox(height: 16),
            const Text('You can choose a printer or "Save as PDF".', style: TextStyle(color: kMuted)),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: bytes == null
                  ? null
                  : () async {
                      showActionFeedback(context, FeedbackKind.print, message: 'Opening print');
                      await Printing.layoutPdf(onLayout: (_) async => bytes!, name: name ?? 'document');
                    },
              icon: const Icon(Icons.print),
              label: const Text('Print'),
            ),
          ]),
        ),
      );
}

// ---------- Add text / Annotate / Sign / Edit text ----------
enum DrawMode { addText, annotate, sign, editText }

class DrawTool extends StatefulWidget {
  final DrawMode mode;
  const DrawTool({super.key, required this.mode});
  @override
  State<DrawTool> createState() => _DrawToolState();
}

class _DrawToolState extends State<DrawTool> {
  Uint8List? bytes;
  String? name;
  int total = 0;
  int pageIndex = 0;
  Uint8List? thumb;
  bool busy = false;
  final textCtrl = TextEditingController();
  double fontSize = 16;
  Color color = Colors.blue;
  Offset? tapPos; // normalized 0..1
  final List<List<Offset>> strokes = [];
  List<Offset>? current;

  String get title => switch (widget.mode) {
        DrawMode.addText => 'Add text',
        DrawMode.annotate => 'Annotate',
        DrawMode.sign => 'Sign',
        DrawMode.editText => 'Edit text',
      };
  bool get isDraw => widget.mode == DrawMode.annotate || widget.mode == DrawMode.sign;

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    try {
      final b = await f.readAsBytes();
      final doc = PdfDocument(inputBytes: b);
      setState(() {
        bytes = b; name = f.name; total = doc.pages.count;
        pageIndex = 0; strokes.clear(); tapPos = null;
      });
      doc.dispose();
      await loadThumb();
      if (mounted) showActionFeedback(context, FeedbackKind.add, message: '$total pages');
    } catch (e) {
      if (mounted) err(context, e);
    }
  }

  Future<void> loadThumb() async {
    if (bytes == null) return;
    setState(() => thumb = null);
    await for (final p in Printing.raster(bytes!, pages: [pageIndex], dpi: 110)) {
      final png = await p.toPng();
      if (mounted) setState(() => thumb = png);
    }
  }

  Future<void> save() async {
    if (bytes == null) return;
    if (!isDraw && (tapPos == null || textCtrl.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Write the text first, then tap where it should go on the page')));
      return;
    }
    if (isDraw && strokes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Draw on the page with your finger first')));
      return;
    }
    setState(() => busy = true);
    try {
      final src = PdfDocument(inputBytes: bytes!);
      final out = PdfDocument();
      copyPages(src, out, List.generate(src.pages.count, (i) => i));
      src.dispose();
      final page = out.pages[pageIndex];
      final size = page.getClientSize();
      final pdfColor = PdfColor((color.r * 255).round(),
          (color.g * 255).round(), (color.b * 255).round());
      if (isDraw) {
        final pen = PdfPen(pdfColor, width: widget.mode == DrawMode.sign ? 2.2 : 2.6);
        for (final stroke in strokes) {
          for (var i = 1; i < stroke.length; i++) {
            page.graphics.drawLine(
              pen,
              Offset(stroke[i - 1].dx * size.width, stroke[i - 1].dy * size.height),
              Offset(stroke[i].dx * size.width, stroke[i].dy * size.height),
            );
          }
        }
      } else {
        final x = tapPos!.dx * size.width;
        final y = tapPos!.dy * size.height;
        if (widget.mode == DrawMode.editText) {
          // Purane text par safed dabba, upar naya text.
          page.graphics.drawRectangle(
            brush: PdfSolidBrush(PdfColor(255, 255, 255)),
            bounds: Rect.fromLTWH(x - 4, y - 4, size.width - x, fontSize + 12),
          );
        }
        page.graphics.drawString(
          textCtrl.text.trim(),
          PdfStandardFont(PdfFontFamily.helvetica, fontSize,
              style: PdfFontStyle.bold),
          brush: PdfSolidBrush(pdfColor),
          bounds: Rect.fromLTWH(x, y, size.width - x, fontSize + 10),
        );
      }
      if (!mounted) return;
      showActionFeedback(
          context,
          switch (widget.mode) {
            DrawMode.sign => FeedbackKind.sign,
            DrawMode.annotate => FeedbackKind.annotate,
            DrawMode.editText => FeedbackKind.edit,
            DrawMode.addText => FeedbackKind.text,
          },
          message: 'Done');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final base = (name ?? 'pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      if (mounted) await savePdf(context, out, '$base-${title.toLowerCase().replaceAll(' ', '-')}');
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) err(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            pdfPickerCard(name, total, pick),
            if (widget.mode == DrawMode.editText)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('A white box covers the old text and the new text is written over it (English works best).',
                    style: TextStyle(color: kMuted)),
              ),
            if (!isDraw) ...[
              const SizedBox(height: 12),
              TextField(
                  controller: textCtrl,
                  decoration: InputDecoration(
                      labelText: widget.mode == DrawMode.editText
                          ? 'Write the new text'
                          : 'Write the text to add')),
              Row(children: [
                const Text('Size: '),
                Expanded(
                    child: Slider(
                        value: fontSize, min: 10, max: 36,
                        onChanged: (v) => setState(() => fontSize = v))),
                Text('${fontSize.round()}'),
              ]),
            ],
            Row(children: [
              const Text('Colour: ', style: TextStyle(fontWeight: FontWeight.w700)),
              for (final c in [Colors.blue, Colors.red, Colors.black, Colors.purple, Colors.teal])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: () => setState(() => color = c),
                    child: CircleAvatar(
                        radius: 16, backgroundColor: c,
                        child: color == c
                            ? const Icon(Icons.check, color: Colors.white, size: 16)
                            : null),
                  ),
                ),
              const Spacer(),
              if (isDraw)
                TextButton.icon(
                    onPressed: () {
                      setState(() => strokes.clear());
                      showActionFeedback(context, FeedbackKind.delete, big: false);
                    },
                    icon: const Icon(Icons.clear),
                    label: const Text('Clear')),
            ]),
            if (total > 1)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: pageIndex == 0
                        ? null
                        : () { setState(() { pageIndex--; strokes.clear(); tapPos = null; }); loadThumb(); }),
                Text('Page ${pageIndex + 1} / $total',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                IconButton(
                    icon: const Icon(Icons.chevron_right),
                    onPressed: pageIndex >= total - 1
                        ? null
                        : () { setState(() { pageIndex++; strokes.clear(); tapPos = null; }); loadThumb(); }),
              ]),
            const SizedBox(height: 8),
            if (bytes == null)
              const Padding(
                padding: EdgeInsets.only(top: 40),
                child: Center(child: Text('Pick a PDF first', style: TextStyle(color: kMuted, fontSize: 16))),
              )
            else
              Card(
                clipBehavior: Clip.antiAlias,
                child: AspectRatio(
                  aspectRatio: 0.72,
                  child: LayoutBuilder(builder: (ctx, cons) {
                    Offset norm(Offset local) => Offset(
                          (local.dx / cons.maxWidth).clamp(0.0, 1.0),
                          (local.dy / cons.maxHeight).clamp(0.0, 1.0),
                        );
                    return GestureDetector(
                      onTapDown: isDraw
                          ? null
                          : (d) {
                              setState(() => tapPos = norm(d.localPosition));
                              showActionFeedback(context, FeedbackKind.select, big: false);
                            },
                      onPanStart: isDraw
                          ? (d) => setState(() {
                                current = [norm(d.localPosition)];
                                strokes.add(current!);
                              })
                          : null,
                      onPanUpdate: isDraw
                          ? (d) => setState(() => current?.add(norm(d.localPosition)))
                          : null,
                      onPanEnd: isDraw
                          ? (_) => showActionFeedback(context,
                              widget.mode == DrawMode.sign ? FeedbackKind.sign : FeedbackKind.annotate,
                              big: false)
                          : null,
                      child: Stack(fit: StackFit.expand, children: [
                        if (thumb != null)
                          Image.memory(thumb!, fit: BoxFit.fill)
                        else
                          const Center(child: CircularProgressIndicator()),
                        CustomPaint(
                            painter: _StrokePainter(strokes, color, tapPos,
                                isDraw ? '' : textCtrl.text)),
                      ]),
                    );
                  }),
                ),
              ),
            const SizedBox(height: 8),
            Text(
                isDraw
                    ? 'Draw on the page with your finger to ${widget.mode == DrawMode.sign ? 'sign' : 'write / mark'}'
                    : 'Tap on the page where the text should go',
                style: const TextStyle(color: kMuted)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: busy || bytes == null ? null : save,
              icon: const Icon(Icons.save),
              label: Text(busy ? 'Working…' : 'Apply & Save'),
            ),
          ]),
        ),
      );
}

class _StrokePainter extends CustomPainter {
  final List<List<Offset>> strokes;
  final Color color;
  final Offset? tapPos;
  final String text;
  _StrokePainter(this.strokes, this.color, this.tapPos, this.text);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (final s in strokes) {
      for (var i = 1; i < s.length; i++) {
        canvas.drawLine(
            Offset(s[i - 1].dx * size.width, s[i - 1].dy * size.height),
            Offset(s[i].dx * size.width, s[i].dy * size.height),
            paint);
      }
    }
    if (tapPos != null) {
      final p = Offset(tapPos!.dx * size.width, tapPos!.dy * size.height);
      canvas.drawCircle(p, 7, Paint()..color = color);
      if (text.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
              text: text,
              style: TextStyle(color: color, fontSize: 16, fontWeight: FontWeight.bold)),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: size.width - p.dx);
        tp.paint(canvas, p + const Offset(10, -8));
      }
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) => true;
}
