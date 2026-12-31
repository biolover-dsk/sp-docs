// Offline Contents/Index builder for SP Docs Pro.
//
// Sources, best first:
//  1. PDF outline/bookmarks (instant, exact)
//  2. Printed index pages (Contents / विषय-सूची / अनुक्रमणिका ...)
//  3. Headings detected in embedded text (Chapter/Unit/अध्याय/इकाई,
//     numbered headings, big/bold short lines) Hindi + English
//  4. ML Kit OCR (Devanagari + Latin) for scanned / handwritten-note
//     pages with no embedded text — best effort, fully offline after
//     the one-time language data download ML Kit itself manages.
//
// Everything runs progressively in the background, chunked so the
// reader never lags, and the result is cached on disk per document
// so reopening shows the index instantly.
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../text_clean.dart';

enum TocSource { outline, printed, heading, ocr, manual }

class TocIndexEntry {
  String title;
  int page; // shown-page index (0-based)
  int level;
  TocSource source;
  TocIndexEntry(this.title, this.page,
      {this.level = 0, this.source = TocSource.heading});

  Map<String, dynamic> toJson() => {
        't': title,
        'p': page,
        'l': level,
        's': source.index,
      };

  static TocIndexEntry? fromJson(dynamic j) {
    if (j is! Map) return null;
    final t = '${j['t'] ?? ''}'.trim();
    final p = (j['p'] as num?)?.toInt() ?? -1;
    if (t.isEmpty || p < 0) return null;
    final s = (j['s'] as num?)?.toInt() ?? 2;
    return TocIndexEntry(t, p,
        level: (j['l'] as num?)?.toInt() ?? 0,
        source: TocSource.values[s.clamp(0, TocSource.values.length - 1)]);
  }
}

/// One extracted/OCR line with the hints heading detection needs.
class TocLine {
  final String text;
  final double fontSize; // 0 when unknown (OCR: block height based)
  final bool bold;
  final double topFrac; // 0..1 down the page
  const TocLine(this.text,
      {this.fontSize = 0, this.bold = false, this.topFrac = 0});
}

final _chapterRe = RegExp(
    r'^(chapter|unit|lesson|module|part|section|topic)\s*[-–—:.]?\s*(\d+|[ivxlc]+)?\b',
    caseSensitive: false);
final _chapterHiRe =
    RegExp(r'^(अध्याय|इकाई|पाठ|भाग|खंड|प्रकरण|विषय)\s*[-–—:.]?\s*([\d०-९]+)?');
final _numberedRe = RegExp(r'^(\d+(?:\.\d+){0,2})\s*[.)\-–—:]?\s+\S');
final _contentsHeadRe = RegExp(
    r'^(contents?|table of contents|index|विषय\s*[-–]?\s*सूची|अनुक्रमणिका|सूची\s*पत्र|विषय\s*वस्तु)\b',
    caseSensitive: false);
final _printedEntryRe =
    RegExp(r'^(.{3,90}?)[\s.·•…\-–—_]{2,}(\d{1,4})\s*$');
final _printedEntrySpaceRe = RegExp(r'^(.{3,90}?)\s{2,}(\d{1,4})\s*$');
final _pageNumOnlyRe = RegExp(r'^[-–—\s]*\d{1,4}[-–—\s]*$');
final _devanagariRe = RegExp(r'[\u0900-\u097F]');

bool _looksLikeJunk(String s) {
  if (s.length < 3 || s.length > 110) return true;
  if (_pageNumOnlyRe.hasMatch(s)) return true;
  final letters = s.runes.where((r) =>
      (r >= 0x41 && r <= 0x5A) ||
      (r >= 0x61 && r <= 0x7A) ||
      (r >= 0x0900 && r <= 0x097F)).length;
  return letters < 3 || letters / s.length < 0.45;
}

/// Score a line as a heading; null = not a heading.
({int level, int score})? headingScore(TocLine line, double bodyFont) {
  final s = line.text.trim();
  if (_looksLikeJunk(s)) return null;
  if (_contentsHeadRe.hasMatch(s)) return null;
  var score = 0;
  var level = 1;
  if (_chapterRe.hasMatch(s) || _chapterHiRe.hasMatch(s)) {
    score += 60;
    level = 0;
  }
  final num = _numberedRe.firstMatch(s);
  if (num != null) {
    score += 35;
    level = num.group(1)!.split('.').length - 1;
  }
  if (bodyFont > 0 && line.fontSize > bodyFont * 1.25) score += 30;
  if (bodyFont > 0 && line.fontSize > bodyFont * 1.6) score += 20;
  if (line.bold) score += 18;
  final words = s.split(RegExp(r'\s+')).length;
  if (words <= 9) score += 10;
  if (words > 14) score -= 25;
  if (line.topFrac < 0.22) score += 12;
  // ALL-CAPS English title line.
  final latin = s.replaceAll(RegExp(r'[^A-Za-z]'), '');
  if (latin.length >= 5 && latin == latin.toUpperCase()) score += 15;
  if (s.endsWith('.') || s.endsWith(',')) score -= 12;
  if (score < 45) return null;
  return (level: level.clamp(0, 2), score: score);
}

/// Parse one printed-index page. Returns entries with printed page
/// numbers converted by [offset] (pdfPage = printed + offset).
List<TocIndexEntry> parsePrintedIndexPage(
    List<TocLine> lines, int offset, int pageCount) {
  final out = <TocIndexEntry>[];
  for (final line in lines) {
    final s = line.text.trim();
    final m = _printedEntryRe.firstMatch(s) ??
        _printedEntrySpaceRe.firstMatch(s);
    if (m == null) continue;
    var title = cleanExtractedText(m.group(1)!).trim();
    title = title.replaceAll(RegExp(r'[\s.·•…\-–—_]+$'), '').trim();
    final printed = int.tryParse(m.group(2)!) ?? -1;
    if (printed < 1 || _looksLikeJunk(title)) continue;
    final page = printed - 1 + offset;
    if (page < 0 || page >= pageCount) continue;
    final level = _numberedRe.hasMatch(title) &&
            title.split('.').length > 2
        ? 1
        : 0;
    out.add(TocIndexEntry(title, page,
        level: level, source: TocSource.printed));
  }
  return out;
}

bool isContentsPage(List<TocLine> lines) {
  var hits = 0;
  for (final line in lines.take(40)) {
    final s = line.text.trim();
    if (_contentsHeadRe.hasMatch(s)) return true;
    if (_printedEntryRe.hasMatch(s)) hits++;
  }
  return hits >= 4;
}

/// Merge, sort, de-duplicate (same title near same page, or same page
/// keeping the strongest source). Manual entries always survive.
List<TocIndexEntry> mergeTocEntries(List<TocIndexEntry> all) {
  const rank = {
    TocSource.manual: 5,
    TocSource.outline: 4,
    TocSource.printed: 3,
    TocSource.heading: 2,
    TocSource.ocr: 1,
  };
  final sorted = [...all]
    ..sort((a, b) {
      final c = a.page.compareTo(b.page);
      return c != 0 ? c : (rank[b.source]! - rank[a.source]!);
    });
  final out = <TocIndexEntry>[];
  for (final e in sorted) {
    final dup = out.any((o) =>
        (o.title.toLowerCase() == e.title.toLowerCase() &&
            (o.page - e.page).abs() <= 2) ||
        (o.page == e.page &&
            o.level == e.level &&
            rank[o.source]! >= rank[e.source]! &&
            e.source != TocSource.manual &&
            o.source != TocSource.manual));
    if (!dup) out.add(e);
  }
  return out;
}

// ---------------------------------------------------------------------------
// Disk cache: one JSON per document, keyed by name+size+pages+head hash.
// ---------------------------------------------------------------------------

String tocCacheKey(String name, int size, int pages, List<int> head) {
  var h = 0x811c9dc5;
  for (final b in head.take(4096)) {
    h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
  }
  final safe = name.replaceAll(RegExp(r'[^\w\-]'), '_');
  return '${safe}_${size}_${pages}_${h.toRadixString(16)}';
}

class TocCacheData {
  final List<TocIndexEntry> entries;
  final int nextPage; // resume point for progressive build
  final bool done;
  const TocCacheData(this.entries, this.nextPage, this.done);
}

Future<File> _cacheFile(String key) async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}/toc_cache');
  if (!await dir.exists()) await dir.create(recursive: true);
  return File('${dir.path}/$key.json');
}

Future<TocCacheData?> loadTocCache(String key) async {
  try {
    final f = await _cacheFile(key);
    if (!await f.exists()) return null;
    final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    if (j['v'] != 1) return null;
    final entries = <TocIndexEntry>[
      for (final e in (j['entries'] as List? ?? []))
        if (TocIndexEntry.fromJson(e) != null) TocIndexEntry.fromJson(e)!,
    ];
    return TocCacheData(
        entries, (j['next'] as num?)?.toInt() ?? 0, j['done'] == true);
  } catch (_) {
    return null;
  }
}

Future<void> saveTocCache(
    String key, List<TocIndexEntry> entries, int nextPage, bool done) async {
  try {
    final f = await _cacheFile(key);
    await f.writeAsString(jsonEncode({
      'v': 1,
      'next': nextPage,
      'done': done,
      'entries': [for (final e in entries) e.toJson()],
    }), flush: true);
  } catch (_) {}
}

bool hasDevanagari(String s) => _devanagariRe.hasMatch(s);
