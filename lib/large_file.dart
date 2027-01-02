import 'package:flutter/material.dart';

/// Memory-safety routing for very large documents.
///
/// Files at or above this size must never travel through a
/// MethodChannel or Dart as one whole [Uint8List]. Android streams
/// them to an app-private cache file in chunks and the reader opens
/// that file with PDFium's file-backed, progressive loader.
const int largeDocumentThresholdBytes = 64 * 1024 * 1024; // 64 MiB

const int largePdfImageCacheBytes = 32 * 1024 * 1024;
const int largePdfThumbnailCacheBytes = 8 * 1024 * 1024;
const int largePdfThumbnailDiskCacheBytes = 25 * 1024 * 1024;

bool isLargeDocumentSize(int? size) =>
    size != null && size >= largeDocumentThresholdBytes;

String documentExtension(String name) {
  final clean = name.split('?').first.split('#').first;
  final dot = clean.lastIndexOf('.');
  if (dot < 0 || dot == clean.length - 1) return '';
  return clean.substring(dot + 1).toLowerCase();
}

String? extensionFromMime(String? mime) {
  return switch ((mime ?? '').toLowerCase().split(';').first.trim()) {
    'application/pdf' => 'pdf',
    'application/vnd.ms-powerpoint' => 'ppt',
    'application/vnd.openxmlformats-officedocument.presentationml.presentation' =>
      'pptx',
    'application/msword' => 'doc',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document' =>
      'docx',
    'application/vnd.ms-excel' => 'xls',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' =>
      'xlsx',
    'application/vnd.oasis.opendocument.text' => 'odt',
    'application/vnd.oasis.opendocument.spreadsheet' => 'ods',
    'application/vnd.oasis.opendocument.presentation' => 'odp',
    'text/plain' => 'txt',
    'text/csv' => 'csv',
    'image/jpeg' => 'jpg',
    'image/png' => 'png',
    'image/webp' => 'webp',
    'image/gif' => 'gif',
    'image/bmp' => 'bmp',
    _ => null,
  };
}

/// PDF detection without decoding a whole file. [header] should be
/// only the first few bytes read from disk.
bool isPdfDocument({
  required String name,
  String? mime,
  List<int>? header,
}) {
  if (extensionFromMime(mime) == 'pdf') return true;
  if (documentExtension(name) == 'pdf') return true;
  return header != null &&
      header.length >= 4 &&
      header[0] == 0x25 && // %
      header[1] == 0x50 && // P
      header[2] == 0x44 && // D
      header[3] == 0x46; // F
}

enum DocumentOpenRoute {
  pdfBytes,
  pdfFile,
  officeBytes,
  officeFileSmall,
  largeOfficeBlocked,
}

/// Single routing decision used by picker, Open With, Recent and
/// Resume. A path is always preferred for a PDF because PDFium can
/// stream it; office parsers still need bytes, so a large office
/// file is stopped with a message instead of risking an OOM crash.
DocumentOpenRoute documentOpenRoute({
  required String name,
  required int size,
  String? mime,
  List<int>? header,
  required bool hasBytes,
  required bool hasPath,
}) {
  final pdf = isPdfDocument(name: name, mime: mime, header: header);
  if (pdf) {
    if (hasPath) return DocumentOpenRoute.pdfFile;
    return DocumentOpenRoute.pdfBytes;
  }
  if (isLargeDocumentSize(size)) {
    return DocumentOpenRoute.largeOfficeBlocked;
  }
  if (hasBytes) return DocumentOpenRoute.officeBytes;
  return DocumentOpenRoute.officeFileSmall;
}

String largeOfficeMessage(String name) =>
    'This file is very large, so SP Docs Pro cannot open it safely '
    'in the office reader yet. The app has not loaded it into memory. '
    'Please open a smaller copy, or convert it to PDF first.\n\n$name';

Future<void> showLargeOfficeMessage(
  BuildContext context,
  String name,
) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: const Text('Large file'),
      content: Text(largeOfficeMessage(name),
          style: const TextStyle(height: 1.45)),
      actions: [
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
          onPressed: () => Navigator.pop(ctx),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

String memorySafeActionMessage({
  required String action,
  required bool large,
  required bool locked,
}) {
  final reason = large
      ? 'This is a large PDF'
      : locked
          ? 'This PDF is password locked'
          : 'This PDF is in memory-safe mode';
  return '$reason, so $action is paused to prevent the app from '
      'closing. Reading, zoom, page jump and bookmarks still work.';
}

/// Tracks password-dialog attempts for pdfrx's passwordProvider.
/// The first prompt is a normal prompt; every later prompt means
/// the previous password did not open the document.
class PasswordPromptState {
  int attempts = 0;
  bool cancelled = false;
  String? acceptedPassword;

  bool get nextPromptIsWrong => attempts > 0;

  void recordEntered(String password) {
    attempts++;
    acceptedPassword = password;
  }

  void recordCancelled() {
    cancelled = true;
    acceptedPassword = null;
  }
}
