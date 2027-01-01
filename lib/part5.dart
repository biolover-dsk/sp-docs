import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'feedback.dart';
import 'permissions.dart';
import 'theme.dart';
import 'utils.dart';

Future<XFile?> pickPdf() => openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PDF', extensions: ['pdf'])
      ],
    );

Future<List<Uint8List>> renderPages(Uint8List data, double dpi) async {
  final out = <Uint8List>[];
  await for (final page in Printing.raster(data, dpi: dpi)) {
    out.add(await page.toPng());
  }
  return out;
}

Future<File> writeBytes(String name, List<int> bytes) async {
  final dir = await getApplicationDocumentsDirectory();
  final f = File('${dir.path}/${safeName(name)}');
  await f.writeAsBytes(bytes, flush: true);
  return f;
}

void err(BuildContext c, Object e) => showError(c, e);

Widget pdfPickerCard(String? name, int pages, VoidCallback onTap) => Card(
      child: ListTile(
        leading: const Icon(Icons.picture_as_pdf, color: Colors.red, size: 34),
        title: Text(name ?? 'Pick a PDF',
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(name == null ? 'Tap to pick a file' : '$pages pages'),
        trailing: const Icon(Icons.folder_open),
        onTap: onTap,
      ),
    );

// ---------------- Text to PDF ----------------
class TextToPdf extends StatefulWidget {
  const TextToPdf({super.key});
  @override
  State<TextToPdf> createState() => _TextToPdfState();
}

class _TextToPdfState extends State<TextToPdf> {
  final title = TextEditingController();
  final body = TextEditingController();
  double fontSize = 14;
  bool busy = false;

  List<String> wrap(String text, int perLine) {
    final lines = <String>[];
    for (final para in text.split('\n')) {
      if (para.trim().isEmpty) {
        lines.add('');
        continue;
      }
      var line = '';
      for (final w in para.split(RegExp(r'\s+'))) {
        if (line.isEmpty) {
          line = w;
        } else if (line.length + 1 + w.length <= perLine) {
          line = '$line $w';
        } else {
          lines.add(line);
          line = w;
        }
      }
      if (line.isNotEmpty) lines.add(line);
    }
    return lines;
  }

  Future<void> make() async {
    if (body.text.trim().isEmpty && title.text.trim().isEmpty) return;
    setState(() => busy = true);
    try {
      final doc = PdfDocument();
      doc.pageSettings.size = PdfPageSize.a4;
      doc.pageSettings.margins.all = 42;
      var page = doc.pages.add();
      final size = page.getClientSize();
      var y = 0.0;
      if (title.text.trim().isNotEmpty) {
        page.graphics.drawString(
          title.text.trim(),
          PdfStandardFont(PdfFontFamily.helvetica, fontSize + 10,
              style: PdfFontStyle.bold),
          brush: PdfSolidBrush(PdfColor(45, 36, 64)),
          bounds: Rect.fromLTWH(0, y, size.width, fontSize + 22),
          format: PdfStringFormat(alignment: PdfTextAlignment.center),
        );
        y += fontSize + 34;
      }
      final perLine = math.max(20, (size.width / (fontSize * 0.52)).floor());
      final lineH = fontSize * 1.45;
      final font = PdfStandardFont(PdfFontFamily.helvetica, fontSize);
      for (final line in wrap(body.text, perLine)) {
        if (y + lineH > size.height) {
          page = doc.pages.add();
          y = 0;
        }
        if (line.isNotEmpty) {
          page.graphics.drawString(line, font,
              brush: PdfSolidBrush(PdfColor(40, 40, 50)),
              bounds: Rect.fromLTWH(0, y, size.width, lineH));
        }
        y += lineH;
      }
      if (!mounted) return;
      showActionFeedback(context, FeedbackKind.text, message: 'PDF created');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (mounted) {
        await savePdf(context, doc,
            title.text.trim().isEmpty ? 'text-pdf' : title.text.trim());
      }
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) err(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Text to PDF')),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            TextField(
                controller: title,
                decoration: const InputDecoration(
                    labelText: 'Title (shown large at the top)')),
            const SizedBox(height: 12),
            TextField(
              controller: body,
              minLines: 10,
              maxLines: 18,
              decoration: const InputDecoration(
                  labelText: 'Write or paste your text here',
                  alignLabelWithHint: true),
            ),
            const SizedBox(height: 12),
            Text('Font size: ${fontSize.round()}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            Slider(
                value: fontSize,
                min: 10,
                max: 24,
                divisions: 14,
                label: '${fontSize.round()}',
                onChanged: (v) => setState(() => fontSize = v)),
            FilledButton.icon(
              onPressed: busy ? null : make,
              icon: const Icon(Icons.picture_as_pdf),
              label: Text(busy ? 'Creating…' : 'Make PDF & Save'),
            ),
          ]),
        ),
      );
}

// ---------------- Scan to PDF ----------------
class ScanToPdf extends StatefulWidget {
  const ScanToPdf({super.key});
  @override
  State<ScanToPdf> createState() => _ScanToPdfState();
}

class _ScanToPdfState extends State<ScanToPdf> {
  final List<Uint8List> pages = [];
  bool busy = false;

  Future<void> addCamera() async {
    final x = await pickImageWithPermission(context,
        source: ImageSource.camera);
    if (x == null) return;
    final b = await x.readAsBytes();
    setState(() => pages.add(b));
    if (mounted) {
      showActionFeedback(context, FeedbackKind.scan, message: 'Page scanned');
    }
  }

  Future<void> addGallery() async {
    final xs = await pickMultiImageWithPermission(context);
    for (final x in xs) {
      pages.add(await x.readAsBytes());
    }
    if (xs.isNotEmpty) {
      setState(() {});
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '${xs.length} page(s) added');
      }
    }
  }

  void rotatePage(int i) {
    final decoded = img.decodeImage(pages[i]);
    if (decoded == null) return;
    setState(() => pages[i] =
        Uint8List.fromList(img.encodeJpg(img.copyRotate(decoded, angle: 90))));
    showActionFeedback(context, FeedbackKind.rotate, big: false);
  }

  Future<void> make() async {
    if (pages.isEmpty) return;
    setState(() => busy = true);
    try {
      final doc = PdfDocument();
      doc.pageSettings.size = PdfPageSize.a4;
      doc.pageSettings.margins.all = 0;
      for (final b in pages) {
        final page = doc.pages.add();
        final size = page.getClientSize();
        final decoded = img.decodeImage(b);
        double w = size.width, h = size.height;
        if (decoded != null && decoded.width > 0) {
          final scale =
              math.min(size.width / decoded.width, size.height / decoded.height);
          w = decoded.width * scale;
          h = decoded.height * scale;
        }
        page.graphics.drawImage(PdfBitmap(b),
            Rect.fromLTWH((size.width - w) / 2, (size.height - h) / 2, w, h));
      }
      if (!mounted) return;
      showActionFeedback(context, FeedbackKind.scan, message: 'Scanned PDF created');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (mounted) await savePdf(context, doc, 'scan');
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) err(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Scan to PDF')),
        body: PastelBackground(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Expanded(
                    child: FilledButton.icon(
                        onPressed: addCamera,
                        icon: const Icon(Icons.photo_camera),
                        label: const Text('Camera scan'))),
                const SizedBox(width: 10),
                Expanded(
                    child: OutlinedButton.icon(
                        onPressed: addGallery,
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Gallery'))),
              ]),
            ),
            Expanded(
              child: pages.isEmpty
                  ? const Center(
                      child: Text('Take a photo of the page,\nthen make a PDF',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kMuted, fontSize: 16)))
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: pages.length,
                      onReorder: (o, n) => setState(() {
                        if (n > o) n--;
                        pages.insert(n, pages.removeAt(o));
                      }),
                      itemBuilder: (c, i) => Card(
                        key: ObjectKey(pages[i]),
                        child: ListTile(
                          leading: Image.memory(pages[i],
                              width: 44, height: 56, fit: BoxFit.cover),
                          title: Text('Page ${i + 1}'),
                          subtitle: const Text('Drag to reorder'),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                icon: const Icon(Icons.rotate_right),
                                onPressed: () => rotatePage(i)),
                            IconButton(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () {
                                  setState(() => pages.removeAt(i));
                                  showActionFeedback(
                                      context, FeedbackKind.delete);
                                }),
                          ]),
                        ),
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: busy || pages.isEmpty ? null : make,
                icon: const Icon(Icons.picture_as_pdf),
                label: Text(busy ? 'Creating…' : 'Make PDF & Save'),
              ),
            ),
          ]),
        ),
      );
}

// ---------------- PDF to image / Long image / Compress ----------------
enum ConvertMode { toImages, longImage, compress }

class PdfConvertTool extends StatefulWidget {
  final ConvertMode mode;
  const PdfConvertTool({super.key, required this.mode});
  @override
  State<PdfConvertTool> createState() => _PdfConvertToolState();
}

class _PdfConvertToolState extends State<PdfConvertTool> {
  Uint8List? bytes;
  String? name;
  int total = 0;
  bool busy = false;
  double dpi = 150;
  int level = 1; // compress 0 low 1 med 2 high quality
  String? result;

  String get title => switch (widget.mode) {
        ConvertMode.toImages => 'PDF to image',
        ConvertMode.longImage => 'Long image',
        ConvertMode.compress => 'Compress PDF',
      };

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    try {
      final b = await f.readAsBytes();
      final doc = PdfDocument(inputBytes: b);
      setState(() {
        bytes = b;
        name = f.name;
        total = doc.pages.count;
        result = null;
      });
      doc.dispose();
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '$total pages found');
      }
    } catch (e) {
      if (mounted) err(context, e);
    }
  }

  String fmt(int n) => n > 1024 * 1024
      ? '${(n / 1024 / 1024).toStringAsFixed(2)} MB'
      : '${(n / 1024).toStringAsFixed(0)} KB';

  Future<void> run() async {
    if (bytes == null) return;
    setState(() => busy = true);
    try {
      final base = (name ?? 'pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      if (widget.mode == ConvertMode.toImages) {
        final pages = await renderPages(bytes!, dpi);
        final files = <XFile>[];
        for (var i = 0; i < pages.length; i++) {
          files.add(XFile(
              (await writeBytes('$base-page-${i + 1}.png', pages[i])).path));
        }
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.image,
            message: '${pages.length} images created');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        for (final f in files) {
          if (!mounted) break;
          await saveFileFlow(context, File(f.path));
        }
        if (mounted) showActionFeedback(context, FeedbackKind.save);
      } else if (widget.mode == ConvertMode.longImage) {
        final pages = await renderPages(bytes!, 120);
        final decoded = pages.map(img.decodePng).whereType<img.Image>().toList();
        if (decoded.isEmpty) throw 'Could not create the page image';
        final w = decoded.map((e) => e.width).reduce(math.max);
        final h = decoded.fold<int>(0, (s, e) => s + e.height);
        final canvas = img.Image(width: w, height: h);
        img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
        var y = 0;
        for (final p in decoded) {
          img.compositeImage(canvas, p, dstX: (w - p.width) ~/ 2, dstY: y);
          y += p.height;
        }
        final jpg = img.encodeJpg(canvas, quality: 88);
        final f = await writeBytes('$base-long.jpg', jpg);
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.image,
            message: 'Long image created');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (mounted) await saveFileFlow(context, f);
        if (mounted) showActionFeedback(context, FeedbackKind.save);
      } else {
        // Compress
        final src = PdfDocument(inputBytes: bytes!);
        final sizes = [
          for (var i = 0; i < src.pages.count; i++) src.pages[i].size
        ];
        src.dispose();
        final renderDpi = [72.0, 110.0, 150.0][level];
        final quality = [40, 60, 85][level];
        final pages = await renderPages(bytes!, renderDpi);
        final out = PdfDocument();
        for (var i = 0; i < pages.length; i++) {
          final decoded = img.decodePng(pages[i]);
          if (decoded == null) continue;
          final jpg = img.encodeJpg(decoded, quality: quality);
          final section = out.sections!.add();
          section.pageSettings.size =
              i < sizes.length ? sizes[i] : PdfPageSize.a4;
          section.pageSettings.margins.all = 0;
          final page = section.pages.add();
          page.graphics.drawImage(
              PdfBitmap(jpg), Rect.fromLTWH(0, 0, page.size.width, page.size.height));
        }
        final file = await writePdf(out, '$base-compressed');
        final after = await file.length();
        if (!mounted) return;
        setState(() => result =
            'Before: ${fmt(bytes!.length)}  →  Now: ${fmt(after)}');
        showActionFeedback(context, FeedbackKind.compress,
            message: 'Compressed');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Size: ${fmt(bytes!.length)} → ${fmt(after)}')));
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (mounted) await saveFileFlow(context, file);
        if (mounted) showActionFeedback(context, FeedbackKind.save);
      }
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
            const SizedBox(height: 16),
            if (widget.mode == ConvertMode.toImages) ...[
              const Text('Quality (DPI)',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              Wrap(spacing: 8, children: [
                for (final d in [100.0, 150.0, 300.0])
                  ChoiceChip(
                    label: Text('${d.round()} DPI'),
                    selected: dpi == d,
                    onSelected: (_) {
                      setState(() => dpi = d);
                      showActionFeedback(context, FeedbackKind.select,
                          big: false);
                    },
                  ),
              ]),
              const SizedBox(height: 8),
              const Text('Each page becomes a separate PNG image.',
                  style: TextStyle(color: kMuted)),
            ],
            if (widget.mode == ConvertMode.longImage)
              const Text('All pages join into one long image.',
                  style: TextStyle(color: kMuted)),
            if (widget.mode == ConvertMode.compress) ...[
              const Text('How much compression?',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              Wrap(spacing: 8, children: [
                for (final (i, label) in [
                  (0, 'Smallest size'),
                  (1, 'Balanced'),
                  (2, 'Best quality')
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: level == i,
                    onSelected: (_) {
                      setState(() => level = i);
                      showActionFeedback(context, FeedbackKind.compress,
                          big: false);
                    },
                  ),
              ]),
              const SizedBox(height: 8),
              const Text(
                  'Note: after compression the PDF text will not be selectable; pages become images.',
                  style: TextStyle(color: kMuted)),
              if (result != null) ...[
                const SizedBox(height: 12),
                Card(
                    child: ListTile(
                        leading: const Icon(Icons.compress,
                            color: Colors.orange),
                        title: Text(result!))),
              ],
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: busy || bytes == null ? null : run,
              icon: Icon(widget.mode == ConvertMode.compress
                  ? Icons.compress
                  : Icons.image),
              label: Text(busy ? 'Working…' : '$title & Save'),
            ),
          ]),
        ),
      );
}

// ---------------- Add watermark / Page numbers ----------------
enum StampMode { watermark, pageNumbers }

class StampTool extends StatefulWidget {
  final StampMode mode;
  const StampTool({super.key, required this.mode});
  @override
  State<StampTool> createState() => _StampToolState();
}

class _StampToolState extends State<StampTool> {
  Uint8List? bytes;
  String? name;
  int total = 0;
  bool busy = false;
  final text = TextEditingController(text: watermarkText);
  double opacity = 0.18;
  double wmSize = 42;
  double rotation = -35;
  Color wmColor = const Color(0xFF7A7390);
  // page numbers
  String position = 'Bottom centre';
  String format = '1 / N';
  int startAt = 1;
  double numSize = 12;

  bool get isWm => widget.mode == StampMode.watermark;

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    try {
      final b = await f.readAsBytes();
      final doc = PdfDocument(inputBytes: b);
      setState(() {
        bytes = b;
        name = f.name;
        total = doc.pages.count;
      });
      doc.dispose();
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '$total pages found');
      }
    } catch (e) {
      if (mounted) err(context, e);
    }
  }

  Future<void> run() async {
    if (bytes == null) return;
    setState(() => busy = true);
    try {
      final src = PdfDocument(inputBytes: bytes!);
      final out = PdfDocument();
      copyPages(src, out, List.generate(src.pages.count, (i) => i));
      src.dispose();
      final base =
          (name ?? 'pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      if (isWm) {
        final custom = text.text.trim().isEmpty ? watermarkText : text.text.trim();
        for (var i = 0; i < out.pages.count; i++) {
          final page = out.pages[i];
          final g = page.graphics;
          final size = page.getClientSize();
          g.save();
          g.setTransparency(opacity);
          g.translateTransform(size.width / 2, size.height / 2);
          g.rotateTransform(rotation);
          g.drawString(
            custom,
            PdfStandardFont(PdfFontFamily.helvetica, wmSize,
                style: PdfFontStyle.bold),
            brush: PdfSolidBrush(PdfColor(
                (wmColor.r * 255).round(),
                (wmColor.g * 255).round(),
                (wmColor.b * 255).round())),
            bounds: Rect.fromLTWH(-size.width / 2, -wmSize / 2, size.width, wmSize + 16),
            format: PdfStringFormat(alignment: PdfTextAlignment.center),
          );
          g.restore();
        }
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.watermark,
            message: 'Watermark added');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        // Custom watermark lag chuka; default naam bhi chahiye agar custom alag hai.
        final file = await writePdf(out, '$base-watermark',
            applyWatermark: custom != watermarkText);
        if (mounted) await saveFileFlow(context, file);
      } else {
        for (var i = 0; i < out.pages.count; i++) {
          final page = out.pages[i];
          final size = page.getClientSize();
          final label = switch (format) {
            'Page 1' => 'Page ${startAt + i}',
            '1' => '${startAt + i}',
            _ => '${startAt + i} / ${startAt + out.pages.count - 1}',
          };
          final align = position.contains('right')
              ? PdfTextAlignment.right
              : position.contains('left')
                  ? PdfTextAlignment.left
                  : PdfTextAlignment.center;
          final y = position.startsWith('Top') ? 18.0 : size.height - 18 - numSize - 8;
          page.graphics.drawString(
            label,
            PdfStandardFont(PdfFontFamily.helvetica, numSize),
            brush: PdfSolidBrush(PdfColor(90, 80, 120)),
            bounds: Rect.fromLTWH(28, y, size.width - 56, numSize + 8),
            format: PdfStringFormat(alignment: align),
          );
        }
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.page,
            message: 'Page numbers added');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (mounted) await savePdf(context, out, '$base-numbered');
      }
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) err(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(isWm ? 'Add watermark' : 'Page numbers')),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            pdfPickerCard(name, total, pick),
            const SizedBox(height: 16),
            if (isWm) ...[
              TextField(
                  controller: text,
                  decoration: const InputDecoration(
                      labelText: 'Watermark text')),
              const SizedBox(height: 8),
              Text('Opacity: ${(opacity * 100).round()}%',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Slider(
                  value: opacity,
                  min: 0.05,
                  max: 0.6,
                  onChanged: (v) => setState(() => opacity = v)),
              Text('Size: ${wmSize.round()}',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Slider(
                  value: wmSize,
                  min: 18,
                  max: 72,
                  onChanged: (v) => setState(() => wmSize = v)),
              Text('Rotation: ${rotation.round()}°',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Slider(
                  value: rotation,
                  min: -60,
                  max: 60,
                  onChanged: (v) => setState(() => rotation = v)),
              const Text('Colour',
                  style: TextStyle(fontWeight: FontWeight.w700)),
              Wrap(spacing: 10, children: [
                for (final c in [
                  const Color(0xFF7A7390),
                  Colors.blue,
                  Colors.red,
                  Colors.purple,
                  Colors.teal,
                  Colors.orange,
                ])
                  GestureDetector(
                    onTap: () {
                      setState(() => wmColor = c);
                      showActionFeedback(context, FeedbackKind.select,
                          big: false);
                    },
                    child: CircleAvatar(
                      backgroundColor: c,
                      child: wmColor == c
                          ? const Icon(Icons.check, color: Colors.white)
                          : null,
                    ),
                  ),
              ]),
            ] else ...[
              const Text('Where should the number go?',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              Wrap(spacing: 8, children: [
                for (final p in [
                  'Bottom centre',
                  'Bottom right',
                  'Bottom left',
                  'Top centre',
                  'Top right',
                ])
                  ChoiceChip(
                      label: Text(p),
                      selected: position == p,
                      onSelected: (_) => setState(() => position = p)),
              ]),
              const SizedBox(height: 12),
              const Text('Style',
                  style: TextStyle(fontWeight: FontWeight.w800)),
              Wrap(spacing: 8, children: [
                for (final f in ['1 / N', 'Page 1', '1'])
                  ChoiceChip(
                      label: Text(f),
                      selected: format == f,
                      onSelected: (_) => setState(() => format = f)),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                const Text('First number: ',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () =>
                        setState(() => startAt = math.max(0, startAt - 1))),
                Text('$startAt',
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w800)),
                IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: () => setState(() => startAt++)),
              ]),
              Text('Font size: ${numSize.round()}',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              Slider(
                  value: numSize,
                  min: 8,
                  max: 24,
                  onChanged: (v) => setState(() => numSize = v)),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: busy || bytes == null ? null : run,
              icon: Icon(isWm ? Icons.water_drop : Icons.pin),
              label: Text(busy
                  ? 'Working…'
                  : isWm
                      ? 'Add watermark & Save'
                      : 'Add numbers & Save'),
            ),
          ]),
        ),
      );
}
