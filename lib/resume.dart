import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'large_file.dart';

/// Remembers the last open file + page, persistently.
///
/// Small files keep a private copy, so Continue works even if the
/// original was opened from another app and is gone. Large files
/// are metadata-only (path/URI + size + page): writing another
/// >110 MB copy was part of the crash/storage problem.
class ResumeInfo {
  final String name;
  final int page;
  final File? file;
  final String? uri;
  final int size;

  const ResumeInfo(
    this.name,
    this.page, {
    this.file,
    this.uri,
    this.size = 0,
  });

  bool get isLarge => isLargeDocumentSize(size);
  bool get hasLocalFile => file != null;
  bool get hasUri => uri != null && uri!.startsWith('content://');
}

class ResumeStore {
  static const _nameKey = 'resume_name';
  static const _pageKey = 'resume_page';
  static const _pathKey = 'resume_path';
  static const _uriKey = 'resume_uri';
  static const _sizeKey = 'resume_size';

  static Future<Directory> _dir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/resume');
    await dir.create(recursive: true);
    return dir;
  }

  /// Call when a small file is opened in a reader. Large byte
  /// payloads are never copied; callers should use
  /// [rememberMetadata] for those.
  static Future<void> remember(String name, Uint8List bytes,
      {int page = 0}) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_nameKey, name);
      await p.setInt(_pageKey, page);
      await p.setInt(_sizeKey, bytes.length);
      if (isLargeDocumentSize(bytes.length)) {
        await p.remove(_pathKey);
        await p.remove(_uriKey);
        return;
      }
      final dir = await _dir();
      final ext = name.contains('.') ? name.split('.').last : 'pdf';
      final file = File('${dir.path}/last_file.$ext');
      // Skip rewriting the same file (same name + size).
      if (!await file.exists() || await file.length() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
      }
      await p.setString(_pathKey, file.path);
      await p.remove(_uriKey);
    } catch (_) {}
  }

  /// Metadata-only resume for large/file-backed documents. No file
  /// bytes are copied and no PDF password is ever stored.
  static Future<void> rememberMetadata(
    String name, {
    String? path,
    String? uri,
    required int size,
    int page = 0,
  }) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_nameKey, name);
      await p.setInt(_pageKey, page);
      await p.setInt(_sizeKey, size);
      if (path != null && path.isNotEmpty) {
        await p.setString(_pathKey, path);
      } else {
        await p.remove(_pathKey);
      }
      if (uri != null && uri.startsWith('content://')) {
        await p.setString(_uriKey, uri);
      } else {
        await p.remove(_uriKey);
      }
    } catch (_) {}
  }

  /// Call whenever the reading page changes.
  static Future<void> updatePage(String name, int page) async {
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getString(_nameKey) != name) return;
      await p.setInt(_pageKey, page);
    } catch (_) {}
  }

  static Future<ResumeInfo?> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final name = p.getString(_nameKey);
      if (name == null) return null;
      final path = p.getString(_pathKey);
      final uri = p.getString(_uriKey);
      var size = p.getInt(_sizeKey) ?? 0;
      File? file;
      if (path != null && path.isNotEmpty) {
        final candidate = File(path);
        if (await candidate.exists() && await candidate.length() > 0) {
          file = candidate;
          if (size <= 0) size = await candidate.length();
        }
      }
      final hasUri = uri != null && uri.startsWith('content://');
      if (file == null && !hasUri) return null;
      return ResumeInfo(
        name,
        p.getInt(_pageKey) ?? 0,
        file: file,
        uri: hasUri ? uri : null,
        size: size,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      final p = await SharedPreferences.getInstance();
      final path = p.getString(_pathKey);
      // Only delete the small private resume copy. A large-file
      // path may be the user's original or a streamed cache file
      // still referenced by Recent, so it is not deleted here.
      final size = p.getInt(_sizeKey) ?? 0;
      if (path != null && !isLargeDocumentSize(size)) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
      await p.remove(_nameKey);
      await p.remove(_pageKey);
      await p.remove(_pathKey);
      await p.remove(_uriKey);
      await p.remove(_sizeKey);
    } catch (_) {}
  }
}
