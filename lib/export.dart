import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'feedback.dart';
import 'part5.dart' show pickPdf, pdfPickerCard, writeBytes;
import 'settings.dart';
import 'theme.dart';
import 'utils.dart' show safeName;

/// Part 9: PDF to Image + Long image — seedha Gallery me JPG save.
/// PDF to Image: Pictures/PDF Tools/<PDF name>/page-1.jpg ...
/// Long image:   Pictures/PDF Tools/Long Images/<name>-long.jpg
/// Bahut lambi PDF ho to long image hisso (parts) me bant jati hai (OOM se bachne ke liye).
class ExportTool extends StatefulWidget {
  final bool long;
  const ExportTool({super.key, required this.long});
  @override
  State<ExportTool> createState() => _ExportToolState();
}

const _gallery = MethodChannel('pdf_tools_shubh/gallery');

class _ExportToolState extends State<ExportTool> {
  Uint8List? bytes;
  String? name;
  int total = 0;
  bool busy = false;
  double dpi = 150;
  double progress = 0;
  String? status;
  String? savedFolder;
  String? firstUri;
  int savedCount = 0;
  List<File> shareFiles = [];

  String get title => widget.long ? 'Long image' : 'PDF to image';
  String get base =>
      (name ?? 'pdf').replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');

  Future<void> pick() async {
    final f = await pickPdf();
    if (f == null) return;
    try {
      final b = await f.readAsBytes();
      final doc = PdfDocument(inputBytes: b);
      final count = doc.pages.count;
      doc.dispose();
      if (count == 0) throw 'Is PDF me koi page nahi hai. Dusri file try karo.';
      setState(() {
        bytes = b;
        name = f.name;
        total = count;
        savedFolder = null;
        firstUri = null;
        savedCount = 0;
        status = null;
      });
      if (mounted) {
        showActionFeedback(context, FeedbackKind.add,
            message: '$total pages mil gaye');
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Gallery me save; na ho paye to app storage fallback. Return uri/path.
  Future<String> saveToGallery(Uint8List jpg, String fileName, String folder) async {
    try {
      final uri = await _gallery.invokeMethod<String>('saveImage', {
        'bytes': jpg,
        'name': fileName,
        'folder': folder,
      });
      if (uri != null && uri.isNotEmpty) return uri;
      throw 'Gallery save khaali raha';
    } on MissingPluginException {
      final f = await writeBytes(fileName, jpg);
      return f.path;
    } on PlatformException {
      // Purana Android / permission: app ke bahari Pictures folder me rakho
      try {
        final dirs = await getExternalStorageDirectories(type: StorageDirectory.pictures);
        if (dirs != null && dirs.isNotEmpty) {
          final dir = Directory('${dirs.first.path}/PDF Tools/$folder');
          await dir.create(recursive: true);
          final f = File('${dir.path}/$fileName');
          await f.writeAsBytes(jpg, flush: true);
          return f.path;
        }
      } catch (_) {}
      final f = await writeBytes(fileName, jpg);
      return f.path;
    }
  }

  Future<void> openSaved() async {
    if (firstUri == null) return;
    showActionFeedback(context, FeedbackKind.open, big: false);
    try {
      await _gallery.invokeMethod('open', {'uri': firstUri});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppSettings.t(
                'Gallery app khol kar "PDF Tools" folder dekho.',
                'Open Gallery and look in the "PDF Tools" folder.'))));
      }
    }
  }

  Future<void> run() async {
    if (bytes == null) {
      if (mounted) showError(context, 'Pehle PDF chuno, phir aage badho.');
      return;
    }
    setState(() {
      busy = true;
      progress = 0;
      status = null;
      savedFolder = null;
      savedCount = 0;
      shareFiles = [];
    });
    try {
      if (widget.long) {
        await _runLong();
      } else {
        await _runPages();
      }
      if (!mounted) return;
      showActionFeedback(context, FeedbackKind.save,
          message: AppSettings.t('Gallery me save ho gaya', 'Saved to Gallery'));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = 0;
        });
      }
    }
  }

  Future<void> _runPages() async {
    final folder = safeName(base);
    var i = 0;
    await for (final page in Printing.raster(bytes!, dpi: dpi)) {
      i++;
      final png = await page.toPng();
      final decoded = img.decodePng(png);
      if (decoded == null) continue;
      final jpg = img.encodeJpg(decoded, quality: 92);
      final fileName = '${safeName(base)}-page-$i.jpg';
      final uri = await saveToGallery(jpg, fileName, folder);
      firstUri ??= uri;
      shareFiles.add(await writeBytes(fileName, jpg));
      if (mounted) {
        setState(() {
          progress = total == 0 ? 0 : i / total;
          status = '$i / $total pages Gallery me save hue';
        });
      }
    }
    if (i == 0) throw 'Page image nahi bani. Dusri PDF try karo.';
    savedCount = i;
    savedFolder = 'Pictures/PDF Tools/$folder/';
  }

  Future<void> _runLong() async {
    const maxHeight = 10000; // isse zyada lambi image phone/Gallery me atak sakti hai
    final chunk = <img.Image>[];
    var chunkHeight = 0;
    var chunkWidth = 0;
    var part = 0;
    var pageNo = 0;
    final parts = <String>[];

    Future<void> flush() async {
      if (chunk.isEmpty) return;
      part++;
      final canvas = img.Image(width: chunkWidth, height: chunkHeight);
      img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
      var y = 0;
      for (final p in chunk) {
        img.compositeImage(canvas, p, dstX: (chunkWidth - p.width) ~/ 2, dstY: y);
        y += p.height;
      }
      final jpg = img.encodeJpg(canvas, quality: 88);
      // Part number baad me pakka hoga; pehle naam part ke saath rakho,
      // akela part ho to bhi chalega — neeche status me bata dete hain.
      final fileName = '${safeName(base)}-long-$part.jpg';
      final uri = await saveToGallery(jpg, fileName, 'Long Images');
      firstUri ??= uri;
      shareFiles.add(await writeBytes(fileName, jpg));
      parts.add(fileName);
      chunk.clear();
      chunkHeight = 0;
      chunkWidth = 0;
    }

    await for (final page in Printing.raster(bytes!, dpi: 120)) {
      pageNo++;
      final decoded = img.decodePng(await page.toPng());
      if (decoded == null) continue;
      if (chunk.isNotEmpty && chunkHeight + decoded.height > maxHeight) {
        await flush();
      }
      chunk.add(decoded);
      chunkHeight += decoded.height;
      chunkWidth = math.max(chunkWidth, decoded.width);
      if (mounted) {
        setState(() {
          progress = total == 0 ? 0 : pageNo / total;
          status = '$pageNo / $total pages jude';
        });
      }
    }
    await flush();
    if (part == 0) throw 'Long image nahi bani. Dusri PDF try karo.';
    savedCount = part;
    savedFolder = 'Pictures/PDF Tools/Long Images/';
    if (part > 1 && mounted) {
      setState(() => status = AppSettings.t(
          'PDF bahut lambi thi, isliye long image $part hisso me bani hai.',
          'PDF was very long, so the long image was split into $part parts.'));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            pdfPickerCard(name, total, pick),
            const SizedBox(height: 16),
            if (!widget.long) ...[
              Text(AppSettings.t('Quality (DPI)', 'Quality (DPI)'),
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final d in [100.0, 150.0, 300.0])
                  ChoiceChip(
                    label: Text('${d.round()} DPI'),
                    selected: dpi == d,
                    onSelected: (_) {
                      setState(() => dpi = d);
                      showActionFeedback(context, FeedbackKind.select, big: false);
                    },
                  ),
              ]),
              const SizedBox(height: 8),
              Text(
                  AppSettings.t(
                      'Har page ki JPG image seedha Gallery me save hogi: Pictures/PDF Tools/<PDF ka naam>/',
                      'Each page JPG saves straight to Gallery: Pictures/PDF Tools/<PDF name>/'),
                  style: const TextStyle(color: kMuted)),
            ] else
              Text(
                  AppSettings.t(
                      'Saare pages ek lambi JPG me jud kar Gallery me save honge: Pictures/PDF Tools/Long Images/. Bahut lambi PDF ho to image hisso me bant jayegi taaki phone atke nahi.',
                      'All pages join into one long JPG in Gallery: Pictures/PDF Tools/Long Images/. Very long PDFs split into parts so the phone does not freeze.'),
                  style: const TextStyle(color: kMuted)),
            if (busy) ...[
              const SizedBox(height: 20),
              LinearProgressIndicator(value: progress > 0 ? progress : null),
              if (status != null) ...[
                const SizedBox(height: 8),
                Text(status!, style: const TextStyle(color: kMuted)),
              ],
            ],
            if (!busy && savedFolder != null) ...[
              const SizedBox(height: 20),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.photo_library, color: Colors.purple, size: 32),
                  title: Text(widget.long
                      ? AppSettings.t('Long image Gallery me save ho gayi ($savedCount file)',
                          'Long image saved to Gallery ($savedCount file)')
                      : AppSettings.t('$savedCount images Gallery me save ho gayi',
                          '$savedCount images saved to Gallery')),
                  subtitle: Text(savedFolder!),
                ),
              ),
              if (status != null) ...[
                const SizedBox(height: 8),
                Text(status!, style: const TextStyle(color: kMuted)),
              ],
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: openSaved,
                    icon: const Icon(Icons.open_in_new),
                    label: Text(AppSettings.t('Gallery me kholo', 'Open in Gallery')),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: shareFiles.isEmpty
                        ? null
                        : () async {
                            showActionFeedback(context, FeedbackKind.image, big: false);
                            await Share.shareXFiles(
                                shareFiles.map((f) => XFile(f.path)).toList());
                          },
                    icon: const Icon(Icons.share),
                    label: Text(AppSettings.t('Share karo', 'Share')),
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: busy || bytes == null ? null : run,
              icon: const Icon(Icons.photo_library),
              label: Text(busy
                  ? AppSettings.t('Ho raha hai…', 'Working…')
                  : AppSettings.t('$title — Gallery me save karo', '$title — save to Gallery')),
            ),
          ]),
        ),
      );
}
