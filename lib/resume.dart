import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Remembers the last open file + page, persistently. A private copy of
/// the file is kept in app storage, so Continue works after any time —
/// even if the original was opened from another app and is gone.
class ResumeInfo {
  final String name;
  final int page;
  final File file;
  const ResumeInfo(this.name, this.page, this.file);
}

class ResumeStore {
  static const _nameKey = 'resume_name';
  static const _pageKey = 'resume_page';
  static const _pathKey = 'resume_path';

  static Future<Directory> _dir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/resume');
    await dir.create(recursive: true);
    return dir;
  }

  /// Call when a file is opened in a reader.
  static Future<void> remember(String name, Uint8List bytes,
      {int page = 0}) async {
    try {
      final dir = await _dir();
      final ext = name.contains('.') ? name.split('.').last : 'pdf';
      final file = File('${dir.path}/last_file.$ext');
      // Skip rewriting the same file (same name + size).
      if (!await file.exists() || await file.length() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
      }
      final p = await SharedPreferences.getInstance();
      await p.setString(_nameKey, name);
      await p.setString(_pathKey, file.path);
      await p.setInt(_pageKey, page);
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
      final path = p.getString(_pathKey);
      if (name == null || path == null) return null;
      final file = File(path);
      if (!await file.exists() || await file.length() == 0) return null;
      return ResumeInfo(name, p.getInt(_pageKey) ?? 0, file);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear() async {
    try {
      final p = await SharedPreferences.getInstance();
      final path = p.getString(_pathKey);
      if (path != null) {
        final f = File(path);
        if (await f.exists()) await f.delete();
      }
      await p.remove(_nameKey);
      await p.remove(_pageKey);
      await p.remove(_pathKey);
    } catch (_) {}
  }
}
