import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:file_selector/file_selector.dart';
import 'errors.dart';
import 'phone_save.dart';
import 'feedback.dart';
import 'settings.dart';

const watermarkText = 'SHUBHAM KUMAWAT';

/// Photo watermark: agar assets/me.jpg rakhi ho to photo halki opacity me
/// ghuma kar lagegi, warna naam wala text watermark lagega.
List<int>? _photoBytes;
bool _photoTried = false;

Future<List<int>?> _loadPhoto() async {
  if (_photoTried) return _photoBytes;
  _photoTried = true;
  try {
    final data = await rootBundle.load('assets/me.jpg');
    _photoBytes = data.buffer.asUint8List();
  } catch (_) {
    _photoBytes = null; // photo nahi hai, text watermark chalega
  }
  return _photoBytes;
}

Future<void> addWatermark(PdfDocument doc) async {
  final photo = await _loadPhoto();
  for (int i = 0; i < doc.pages.count; i++) {
    final page = doc.pages[i];
    final g = page.graphics;
    final size = page.getClientSize();
    g.save();
    g.translateTransform(size.width / 2, size.height / 2);
    g.rotateTransform(-35);
    if (photo != null) {
      g.setTransparency(0.16);
      final side = math.min(size.width, size.height) * 0.62;
      g.drawImage(
        PdfBitmap(photo),
        Rect.fromLTWH(-side / 2, -side / 2, side, side),
      );
      // Photo ke neeche naam bhi halka sa.
      g.setTransparency(0.20);
      g.drawString(
        watermarkText,
        PdfStandardFont(PdfFontFamily.helvetica, 26, style: PdfFontStyle.bold),
        brush: PdfSolidBrush(PdfColor(90, 70, 140)),
        bounds: Rect.fromLTWH(-size.width / 2, side / 2 + 8, size.width, 40),
        format: PdfStringFormat(alignment: PdfTextAlignment.center),
      );
    } else {
      g.setTransparency(0.12);
      g.drawString(
        watermarkText,
        PdfStandardFont(PdfFontFamily.helvetica, 42, style: PdfFontStyle.bold),
        brush: PdfSolidBrush(PdfColor(128, 128, 128)),
        bounds: Rect.fromLTWH(-size.width / 2, -30, size.width, 60),
        format: PdfStringFormat(alignment: PdfTextAlignment.center),
      );
    }
    g.restore();
  }
}

void copyPages(PdfDocument src, PdfDocument out, List<int> pages) {
  for (final i in pages) {
    final page = src.pages[i];
    final section = out.sections!.add();
    section.pageSettings.size = page.size;
    section.pageSettings.margins.all = 0;
    final newPage = section.pages.add();
    newPage.graphics.drawPdfTemplate(
      page.createTemplate(),
      Offset.zero,
      page.size,
    );
  }
}

/// Pages copy karo, kuch pages ghuma kar bhi.
void copyPagesRotated(PdfDocument src, PdfDocument out, List<int> pages,
    Map<int, int> rotations) {
  for (final i in pages) {
    final page = src.pages[i];
    final deg = ((rotations[i] ?? 0) % 360 + 360) % 360;
    final section = out.sections!.add();
    section.pageSettings.size = page.size;
    section.pageSettings.margins.all = 0;
    final newPage = section.pages.add();
    newPage.graphics.drawPdfTemplate(page.createTemplate(), Offset.zero, page.size);
    newPage.rotation = switch (deg) {
      90 => PdfPageRotateAngle.rotateAngle90,
      180 => PdfPageRotateAngle.rotateAngle180,
      270 => PdfPageRotateAngle.rotateAngle270,
      _ => PdfPageRotateAngle.rotateAngle0,
    };
  }
}

String safeName(String name) =>
    name.replaceAll(RegExp(r'[^\w\- ]'), '-').trim().isEmpty
        ? 'document'
        : name.replaceAll(RegExp(r'[^\w\- ]'), '-').trim();

Future<File> writePdf(PdfDocument doc, String name,
    {String? password, bool applyWatermark = true}) async {
  if (applyWatermark && AppSettings.watermarkOn.value) await addWatermark(doc);
  if (password != null && password.isNotEmpty) {
    doc.security.userPassword = password;
    doc.security.ownerPassword = password;
    doc.security.algorithm = PdfEncryptionAlgorithm.aesx256Bit;
  }
  final bytes = await doc.save();
  doc.dispose();
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}/${safeName(name)}.pdf');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<void> savePdf(BuildContext context, PdfDocument doc, String name) async {
  final file = await writePdf(doc, name);
  if (context.mounted) await saveFileFlow(context, file);
}

/// Save ke baad poochta hai: phone ke folder me save karo, share karo,
/// ya sirf app me rakho. Folder picker phone ka apna hota hai.
Future<void> saveFileFlow(BuildContext context, File file) async {
  if (!context.mounted) return;
  final name = file.path.split('/').last;
  final choice = await showModalBottomSheet<String>(
    context: context,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
                'Saved in the app. What next?',
                style: const TextStyle(color: Colors.black54)),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'folder'),
              icon: const Icon(Icons.folder_open),
              label: Text('Save to a phone folder'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'share'),
              icon: const Icon(Icons.share),
              label: Text('Share'),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'keep'),
              child: Text('Keep in app only (see Recent)'),
            ),
          ],
        ),
      ),
    ),
  );
  if (!context.mounted) return;
  try {
    if (choice == 'folder') {
      final bytes = await file.readAsBytes();
      // Native SAF picker (getSaveLocation is unimplemented on Android).
      final saved = await saveBytesViaPicker(name, bytes);
      if (saved == null) return; // picker cancelled
      if (context.mounted) {
        showActionFeedback(context, FeedbackKind.save,
            message: 'Saved to phone');
      }
    } else if (choice == 'share') {
      await Share.shareXFiles([XFile(file.path)]);
    }
  } catch (e) {
    if (context.mounted) await showError(context, e);
  }
}

/// Chunked page copy: yields to the UI thread every few pages and
/// reports progress, so big PDFs (90+ pages) never ANR/freeze.
Future<void> copyPagesRotatedChunked(
  PdfDocument src,
  PdfDocument out,
  List<int> pages,
  Map<int, int> rotations, {
  void Function(double progress)? onProgress,
}) async {
  for (var start = 0; start < pages.length; start += 2) {
    final end = start + 2 > pages.length ? pages.length : start + 2;
    copyPagesRotated(src, out, pages.sublist(start, end), rotations);
    onProgress?.call(end / pages.length);
    await Future<void>.delayed(Duration.zero);
  }
}

/// Chunked watermark with progress (same anti-ANR reason).
Future<void> addWatermarkChunked(PdfDocument doc,
    {void Function(double progress)? onProgress}) async {
  final photo = await _loadPhoto();
  final total = doc.pages.count;
  for (var start = 0; start < total; start += 5) {
    final end = start + 5 > total ? total : start + 5;
    for (var i = start; i < end; i++) {
      final page = doc.pages[i];
      final g = page.graphics;
      final size = page.getClientSize();
      g.save();
      g.translateTransform(size.width / 2, size.height / 2);
      g.rotateTransform(-35);
      if (photo != null) {
        g.setTransparency(0.16);
        final side = math.min(size.width, size.height) * 0.62;
        g.drawImage(PdfBitmap(photo),
            Rect.fromLTWH(-side / 2, -side / 2, side, side));
        g.setTransparency(0.20);
        g.drawString(
          watermarkText,
          PdfStandardFont(PdfFontFamily.helvetica, 26,
              style: PdfFontStyle.bold),
          brush: PdfSolidBrush(PdfColor(90, 70, 140)),
          bounds: Rect.fromLTWH(-size.width / 2, side / 2 + 8, size.width, 40),
          format: PdfStringFormat(alignment: PdfTextAlignment.center),
        );
      } else {
        g.setTransparency(0.12);
        g.drawString(
          watermarkText,
          PdfStandardFont(PdfFontFamily.helvetica, 42,
              style: PdfFontStyle.bold),
          brush: PdfSolidBrush(PdfColor(128, 128, 128)),
          bounds: Rect.fromLTWH(-size.width / 2, -30, size.width, 60),
          format: PdfStringFormat(alignment: PdfTextAlignment.center),
        );
      }
      g.restore();
    }
    onProgress?.call(total == 0 ? 1 : end / total);
    await Future<void>.delayed(Duration.zero);
  }
}
