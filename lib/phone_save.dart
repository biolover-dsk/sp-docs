import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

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
  return saveBytesToDownloads(name, await file.readAsBytes());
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


class PickedDocument {
  final String name;
  final String uri;
  final Uint8List bytes;
  const PickedDocument(this.name, this.uri, this.bytes);
}

/// Native ACTION_OPEN_DOCUMENT picker. Unlike file_selector, it asks
/// Android for a persistable URI grant, so Recent can reopen the same
/// phone file later without copying it into the app.
Future<PickedDocument?> pickDocumentNative() async {
  final data = await _channel.invokeMapMethod<String, dynamic>('pickDocument');
  if (data == null) return null;
  final bytes = data['bytes'];
  if (bytes is! Uint8List) throw 'Picked file could not be read';
  return PickedDocument(
      (data['name'] as String?) ?? 'document.pdf',
      (data['uri'] as String?) ?? '',
      bytes);
}

Future<Uint8List> readUriBytes(String uri) async {
  final data = await _channel
      .invokeMapMethod<String, dynamic>('readUri', {'uri': uri});
  final bytes = data?['bytes'];
  if (bytes is! Uint8List || bytes.isEmpty) {
    throw 'This phone file could not be opened. It may have been moved or deleted.';
  }
  return bytes;
}

Future<void> releaseUriPermission(String uri) async {
  try {
    await _channel.invokeMethod('releaseUriPermission', {'uri': uri});
  } catch (_) {}
}
