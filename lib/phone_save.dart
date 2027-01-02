import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'large_file.dart';

/// Saving files to the phone.
///
/// Root cause of the old "Something went wrong" on Phone Storage: the
/// SAF save picker returns a content:// URI, and the code treated it as
/// a plain file path (XFile.saveTo / Directory copy), which always
/// fails on Android. Now:
///  1. Primary: native MediaStore save to Downloads/SP Docs Pro
///     (Android 10+ needs no permission; Android 9- shows the direct
///     Allow popup first).
///  2. Fallback: SAF folder/file picker, written through the native
///     content-resolver (writeToUri), so content:// locations work.
const _channel = MethodChannel('pdf_tools_shubh/gallery');

String mimeForName(String name) {
  final ext = name.split('.').last.toLowerCase();
  return switch (ext) {
    'pdf' => 'application/pdf',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'txt' => 'text/plain',
    'csv' => 'text/csv',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'pptx' =>
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    _ => 'application/octet-stream',
  };
}

/// Shows the storage Allow popup on Android 9 and below; on Android 10+
/// MediaStore needs no permission, so this returns true immediately.
Future<bool> requestStoragePermission() async {
  try {
    return await _channel.invokeMethod<bool>('requestStoragePermission') ??
        true;
  } on MissingPluginException {
    return true;
  }
}

/// Saves [bytes] as Downloads/SP Docs Pro/[name]. Returns the saved
/// location (content URI or path). Throws with the actual cause.
Future<String> saveBytesToDownloads(String name, Uint8List bytes) async {
  if (bytes.isEmpty) throw 'Nothing to save (0 bytes)';
  final uri = await _channel.invokeMethod<String>('saveFile', {
    'bytes': bytes,
    'name': name,
    'mime': mimeForName(name),
  });
  if (uri == null || uri.isEmpty) {
    throw 'Downloads save returned empty location';
  }
  return uri;
}

Future<String> saveFileToDownloads(File file) async {
  final name = file.path.split('/').last;
  try {
    final uri = await _channel.invokeMethod<String>('saveFileFromPath', {
      'path': file.path,
      'name': name,
      'mime': mimeForName(name),
    });
    if (uri == null || uri.isEmpty) {
      throw 'Downloads save returned empty location';
    }
    return uri;
  } on MissingPluginException {
    return saveBytesToDownloads(name, await file.readAsBytes());
  }
}

Future<String> saveImageFileToGallery(
    File file, String name, String folder) async {
  final uri = await _channel.invokeMethod<String>('saveImageFromPath', {
    'path': file.path,
    'name': name,
    'folder': folder,
  });
  if (uri == null || uri.isEmpty) throw 'Gallery save returned empty';
  return uri;
}

Future<String?> saveFileViaPicker(File file) async {
  final name = file.path.split('/').last;
  if (await file.length() == 0) throw 'Nothing to save (0 bytes)';
  try {
    return await _channel.invokeMethod<String>('createDocumentFromPath', {
      'path': file.path,
      'name': name,
      'mime': mimeForName(name),
    });
  } on MissingPluginException {
    return saveFileToDownloads(file);
  }
}

Future<void> writeFileToPickedLocation(String pickedPath, File file) async {
  if (await file.length() == 0) throw 'Nothing to save (0 bytes)';
  if (pickedPath.startsWith('content://')) {
    final ok = await _channel.invokeMethod<bool>('writeFileToUri', {
      'uri': pickedPath,
      'path': file.path,
    });
    if (ok != true) throw 'Could not write to the picked location';
  } else {
    await file.copy(pickedPath);
  }
}

/// Writes [bytes] to a location picked with the SAF save picker.
/// [pickedPath] may be a content:// URI (Android) or a file path.
Future<void> writeToPickedLocation(String pickedPath, Uint8List bytes) async {
  if (bytes.isEmpty) throw 'Nothing to save (0 bytes)';
  if (pickedPath.startsWith('content://')) {
    final ok = await _channel.invokeMethod<bool>('writeToUri', {
      'uri': pickedPath,
      'bytes': bytes,
    });
    if (ok != true) throw 'Could not write to the picked location';
  } else {
    await File(pickedPath).writeAsBytes(bytes, flush: true);
  }
}

/// Native SAF "Save as" picker (ACTION_CREATE_DOCUMENT).
/// file_selector's getSaveLocation/getSavePath throws
/// UnimplementedError on Android, so NEVER use it; use this instead.
/// Returns the saved content:// URI, or null when the user cancels.
Future<String?> saveBytesViaPicker(String name, Uint8List bytes) async {
  // SAF picker pehle 0 B file bana deta hai: khaali bytes par picker
  // kholo hi mat, warna Downloads me 0 B file reh jayegi.
  if (bytes.isEmpty) throw 'Nothing to save (0 bytes)';
  try {
    return await _channel.invokeMethod<String>('createDocument', {
      'bytes': bytes,
      'name': name,
      'mime': mimeForName(name),
    });
  } on MissingPluginException {
    // No native picker (non-Android): fall back to Downloads folder.
    return saveBytesToDownloads(name, bytes);
  }
}


/// A document returned by Android.
///
/// Small files keep the old fast in-memory route ([bytes]). Large
/// files, and files whose provider does not report a size, are
/// streamed by Android to an app-private cache file and only
/// [path]/[size]/[uri] cross the MethodChannel. This is the core
/// fix for >110 MB files closing the app.
class PickedDocument {
  final String name;
  final String uri;
  final Uint8List? bytes;
  final String? path;
  final int size;
  final String? mime;

  const PickedDocument({
    required this.name,
    required this.uri,
    this.bytes,
    this.path,
    required this.size,
    this.mime,
  });

  bool get isLarge => isLargeDocumentSize(size);
  bool get hasBytes => bytes != null && bytes!.isNotEmpty;
  bool get hasPath => path != null && path!.isNotEmpty;
  bool get hasUri => uri.isNotEmpty;

  factory PickedDocument.fromMap(Map<dynamic, dynamic> data) {
    final rawBytes = data['bytes'];
    final bytes = rawBytes is Uint8List && rawBytes.isNotEmpty
        ? rawBytes
        : null;
    final path = data['path'] as String?;
    final rawSize = data['size'];
    final size = rawSize is num
        ? rawSize.toInt()
        : bytes?.length ?? 0;
    final uri = (data['uri'] as String?) ?? '';
    if (bytes == null && (path == null || path.isEmpty) && uri.isEmpty) {
      throw 'Picked file could not be read';
    }
    return PickedDocument(
      name: (data['name'] as String?) ?? 'document.pdf',
      uri: uri,
      bytes: bytes,
      path: path,
      size: size,
      mime: data['mime'] as String?,
    );
  }
}

/// Native ACTION_OPEN_DOCUMENT picker. Unlike file_selector, it asks
/// Android for a persistable URI grant, so Recent can reopen the same
/// phone file later without copying it into the app.
Future<PickedDocument?> pickDocumentNative() async {
  final data = await _channel.invokeMapMethod<String, dynamic>('pickDocument');
  if (data == null) return null;
  return PickedDocument.fromMap(data);
}

/// Reopen a phone file. Large files come back as a streamed cache
/// file path, never as whole-file bytes.
Future<PickedDocument> readUriDocument(String uri) async {
  final data = await _channel
      .invokeMapMethod<String, dynamic>('readUri', {'uri': uri});
  if (data == null) {
    throw 'This phone file could not be opened. It may have been moved or deleted.';
  }
  return PickedDocument.fromMap(data);
}

/// Legacy small-file helper. It deliberately refuses to turn a
/// large streamed file back into whole-file bytes.
Future<Uint8List> readUriBytes(String uri) async {
  final doc = await readUriDocument(uri);
  final bytes = doc.bytes;
  if (bytes == null || bytes.isEmpty) {
    throw 'This is a large file and must be opened in large-file mode.';
  }
  return bytes;
}

Future<void> releaseUriPermission(String uri) async {
  try {
    await _channel.invokeMethod('releaseUriPermission', {'uri': uri});
  } catch (_) {}
}
