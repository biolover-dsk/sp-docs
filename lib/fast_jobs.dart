import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show compute;
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'settings.dart';
import 'utils.dart' show defaultWatermarkText;

/// Heavy PDF work in background isolates. The UI thread only shows
/// progress; page copying / watermarking / saving never freezes tools.

void _copyPage(PdfDocument src, PdfDocument out, int i, [int rotation = 0]) {
  final page = src.pages[i];
  final section = out.sections!.add();
  section.pageSettings.size = page.size;
  section.pageSettings.margins.all = 0;
  final newPage = section.pages.add();
  newPage.graphics.drawPdfTemplate(page.createTemplate(), Offset.zero, page.size);
  newPage.rotation = switch (((rotation % 360) + 360) % 360) {
    90 => PdfPageRotateAngle.rotateAngle90,
    180 => PdfPageRotateAngle.rotateAngle180,
    270 => PdfPageRotateAngle.rotateAngle270,
    _ => PdfPageRotateAngle.rotateAngle0,
  };
}

void _watermark(PdfDocument doc, [String text = defaultWatermarkText]) {
  for (var i = 0; i < doc.pages.count; i++) {
    final page = doc.pages[i];
    final g = page.graphics;
    final size = page.getClientSize();
    g.save();
    g.translateTransform(size.width / 2, size.height / 2);
    g.rotateTransform(-35);
    g.setTransparency(0.12);
    g.drawString(
      text.isEmpty ? defaultWatermarkText : text,
      PdfStandardFont(PdfFontFamily.helvetica, 42, style: PdfFontStyle.bold),
      brush: PdfSolidBrush(PdfColor(128, 128, 128)),
      bounds: Rect.fromLTWH(-size.width / 2, -30, size.width, 60),
      format: PdfStringFormat(alignment: PdfTextAlignment.center),
    );
    g.restore();
  }
}

Future<Uint8List> _finish(PdfDocument out, bool watermark, [String text = defaultWatermarkText]) async {
  try {
    if (watermark) _watermark(out, text);
    return Uint8List.fromList(await out.save());
  } finally {
    out.dispose();
  }
}

Future<Uint8List> _mergeJob(Map<String, dynamic> job) async {
  final files = (job['files'] as List).cast<Uint8List>();
  final images = job['images'] == true;
  final out = PdfDocument();
  if (images) {
    for (final bytes in files) {
      final page = out.pages.add();
      final size = page.getClientSize();
      page.graphics.drawImage(
          PdfBitmap(bytes), Rect.fromLTWH(24, 24, size.width - 48, size.height - 48));
    }
  } else {
    for (final bytes in files) {
      final src = PdfDocument(inputBytes: bytes);
      try {
        for (var i = 0; i < src.pages.count; i++) {
          _copyPage(src, out, i);
        }
      } finally {
        src.dispose();
      }
    }
  }
  return _finish(out, job['watermark'] == true, job['watermarkText'] as String? ?? defaultWatermarkText);
}

Future<Uint8List> mergePdfFast(List<Uint8List> files,
        {required bool images, required bool watermark}) =>
    compute(_mergeJob, {'files': files, 'images': images, 'watermark': watermark, 'watermarkText': AppSettings.watermarkText.value});

Future<Uint8List> _pagesJob(Map<String, dynamic> job) async {
  final src = PdfDocument(inputBytes: job['bytes'] as Uint8List);
  final out = PdfDocument();
  try {
    final pages = (job['pages'] as List).cast<int>();
    final rotations = (job['rotations'] as Map).cast<int, int>();
    for (final i in pages) {
      if (i >= 0 && i < src.pages.count) _copyPage(src, out, i, rotations[i] ?? 0);
    }
  } finally {
    src.dispose();
  }
  return _finish(out, job['watermark'] == true, job['watermarkText'] as String? ?? defaultWatermarkText);
}

Future<Uint8List> extractPagesFast(Uint8List bytes, List<int> pages,
        {Map<int, int> rotations = const {}, required bool watermark}) =>
    compute(_pagesJob, {
      'bytes': bytes,
      'pages': pages,
      'rotations': rotations,
      'watermark': watermark, 'watermarkText': AppSettings.watermarkText.value,
    });

/// Smart Save transform (page size / watermark / password / light
/// compression) off the UI thread. Raster compression stays streamed
/// in smart_save.dart because Printing is a platform channel, but its
/// JPEG encoding is offloaded there too.
Future<Uint8List> _smartTransformJob(Map<String, dynamic> job) async {
  final bytes = job['bytes'] as Uint8List;
  final targetW = (job['targetW'] as num?)?.toDouble();
  final targetH = (job['targetH'] as num?)?.toDouble();
  PdfDocument out;
  if (targetW != null && targetH != null) {
    final src = PdfDocument(inputBytes: bytes);
    out = PdfDocument();
    try {
      final target = Size(targetW, targetH);
      for (var i = 0; i < src.pages.count; i++) {
        final page = src.pages[i];
        final section = out.sections!.add();
        section.pageSettings.size = target;
        section.pageSettings.margins.all = 0;
        final newPage = section.pages.add();
        final scale = math.min(
            target.width / page.size.width, target.height / page.size.height);
        final w = page.size.width * scale;
        final h = page.size.height * scale;
        newPage.graphics.drawPdfTemplate(page.createTemplate(),
            Offset((target.width - w) / 2, (target.height - h) / 2), Size(w, h));
      }
    } finally {
      src.dispose();
    }
  } else {
    out = PdfDocument(inputBytes: bytes);
  }
  try {
    if (job['watermark'] == true) _watermark(out, job['watermarkText'] as String? ?? defaultWatermarkText);
    if (job['bestCompression'] == true) {
      out.compressionLevel = PdfCompressionLevel.best;
    }
    final password = job['password'] as String?;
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

Future<Uint8List> smartTransformFast(Uint8List bytes,
        {Size? target,
        required bool watermark,
        String? password,
        bool bestCompression = false}) =>
    compute(_smartTransformJob, {
      'bytes': bytes,
      'targetW': target?.width,
      'targetH': target?.height,
      'watermark': watermark, 'watermarkText': AppSettings.watermarkText.value,
      'password': password,
      'bestCompression': bestCompression,
    });
