// Universal document reader for SP Docs Pro: PPT/PPTX, DOC/DOCX, XLS/XLSX,
// TXT/CSV/MD, ODT/ODS/ODP and images, rendered as swipeable pages/slides.
// Office Open XML files are ZIP+XML, parsed with archive (already in
// pubspec) — no new package. Legacy binary .ppt/.doc/.xls get a best-effort
// text extraction. Features: swipe + pinch zoom, thumbnails/outline,
// search with highlight + jump, read aloud (TTS), bookmarks (saved),
// share original, convert to PDF, light/sepia/dark, font size.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'errors.dart';
import 'large_file.dart';
import 'office_editor.dart';
import 'resume.dart';
import 'smart_tts.dart';
import 'feedback.dart';
import 'text_clean.dart';
import 'theme.dart';
import 'utils.dart';

const kOfficeExtensions = <String>[
  'ppt', 'pptx', 'doc', 'docx', 'xls', 'xlsx',
  'txt', 'md', 'csv', 'log', 'rtf',
  'odt', 'ods', 'odp',
  'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp',
];

String fileExtension(String name) =>
    name.contains('.') ? name.split('.').last.toLowerCase() : '';

bool isOfficeFile(String name) =>
    kOfficeExtensions.contains(fileExtension(name));

/// Guess type from magic bytes when the name has no useful extension
/// (some "Open with" senders give a bare display name).
String sniffExtension(Uint8List b, String name) {
  final ext = fileExtension(name);
  if (ext == 'pdf' || kOfficeExtensions.contains(ext)) return ext;
  if (b.length > 4 && b[0] == 0x25 && b[1] == 0x50) return 'pdf'; // %P
  if (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8) return 'jpg';
  if (b.length > 4 && b[0] == 0x89 && b[1] == 0x50) return 'png';
  if (b.length > 4 && b[0] == 0x50 && b[1] == 0x4B) {
    // ZIP: could be pptx/docx/xlsx/odt — peek at entries.
    try {
      final zip = ZipDecoder().decodeBytes(b);
      final names = zip.files.map((f) => f.name).toSet();
      if (names.any((n) => n.startsWith('ppt/slides/'))) return 'pptx';
      if (names.contains('word/document.xml')) return 'docx';
      if (names.contains('xl/workbook.xml')) return 'xlsx';
      if (names.contains('content.xml')) return 'odt';
    } catch (_) {}
  }
  return ext;
}

class DocPage {
  final String title;
  final List<String> paragraphs;
  final List<Uint8List> images;
  final List<List<String>>? table; // spreadsheet / csv grid
  final String searchExtra; // notes / master text: search me mile, dikhe nahi
  const DocPage({
    this.title = '',
    this.paragraphs = const [],
    this.images = const [],
    this.table,
    this.searchExtra = '',
  });
  String get text => cleanExtractedText([
        if (title.isNotEmpty) title,
        ...paragraphs,
        if (table != null) ...table!.map((r) => r.join('  ')),
        if (searchExtra.isNotEmpty) searchExtra,
      ].join('\n'));
}

class ParsedDoc {
  final String kind; // Slides / Document / Spreadsheet / Text / Image
  final List<DocPage> pages;
  final String? note;
  final double aspect; // slide width/height for uncropped landscape fit
  final Deck? deck; // PPTX: exact PowerPoint canvas (no card reflow)
  const ParsedDoc(this.kind, this.pages,
      {this.note, this.aspect = 16 / 9, this.deck});
}

// ---------------------------------------------------------------------------
// XML helpers (regex based, tolerant)
// ---------------------------------------------------------------------------

String _unesc(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&#xA;', '\n')
    .replaceAll('&amp;', '&');

String _stripTags(String xml) =>
    _unesc(xml.replaceAll(RegExp(r'<[^>]+>'), ''));

List<String> _xmlTexts(String xml, String tag) => RegExp(
      '<$tag(?:\\s[^>]*)?>([^<]*)</$tag>',
    ).allMatches(xml).map((m) => _unesc(m.group(1)!)).toList();

Map<String, ArchiveFile> _zipMap(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  return {for (final f in zip.files) f.name: f};
}

String? _zipText(Map<String, ArchiveFile> z, String name) {
  final f = z[name];
  if (f == null) return null;
  return utf8.decode(f.content as List<int>, allowMalformed: true);
}

Uint8List? _zipBytes(Map<String, ArchiveFile> z, String name) {
  final f = z[name];
  if (f == null) return null;
  return Uint8List.fromList(f.content as List<int>);
}

/// Resolve a relationship target like ../media/image1.png against a folder.
String _resolveRel(String folder, String target) {
  var t = target.replaceAll('\\', '/');
  if (t.startsWith('/')) return t.substring(1);
  final parts = folder.split('/').where((e) => e.isNotEmpty).toList();
  for (final seg in t.split('/')) {
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (seg.isNotEmpty && seg != '.') {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

Map<String, String> _rels(Map<String, ArchiveFile> z, String relsPath) {
  final xml = _zipText(z, relsPath);
  if (xml == null) return {};
  final out = <String, String>{};
  for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(xml)) {
    final tag = m.group(0)!;
    final id = RegExp(r'Id="([^"]+)"').firstMatch(tag)?.group(1);
    final target = RegExp(r'Target="([^"]+)"').firstMatch(tag)?.group(1);
    if (id != null && target != null) out[id] = target;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Parsers
// ---------------------------------------------------------------------------

ParsedDoc parseDocument(Uint8List bytes, String name) {
  final ext = sniffExtension(bytes, name);
  switch (ext) {
    case 'pptx':
      return _parsePptx(bytes);
    case 'docx':
      return _parseDocx(bytes);
    case 'xlsx':
      return _parseXlsx(bytes);
    case 'odt':
    case 'ods':
    case 'odp':
      return _parseOdf(bytes, ext);
    case 'jpg':
    case 'jpeg':
    case 'png':
    case 'webp':
    case 'gif':
    case 'bmp':
      return ParsedDoc('Image', [
        DocPage(title: name, images: [bytes])
      ]);
    case 'csv':
      return _parseCsv(bytes);
    case 'ppt':
    case 'doc':
    case 'xls':
      return _parseLegacy(bytes, ext);
    default:
      return _parseText(bytes);
  }
}

ParsedDoc _parsePptx(Uint8List bytes) {
  // Exact deck: original slide size, positions, fonts, colours,
  // background and master/layout design. Text pages are derived only
  // for search / read-aloud / outline — never for display.
  final deck = parseDeck(bytes, keepEntries: false);
  final pages = <DocPage>[];
  for (var i = 0; i < deck.slides.length; i++) {
    final slide = deck.slides[i];
    final els = [...slide.elements]..sort((a, b) =>
        a.y != b.y ? a.y.compareTo(b.y) : a.x.compareTo(b.x));
    final texts = <String>[
      for (final e in els) ...[
        if (e.text.trim().isNotEmpty)
          ...e.text.split('\n').map((t) => t.trim()).where((t) => t.isNotEmpty),
        for (final row in e.table)
          row.map((c) => c.paras.map((q) => q.text).join(' ')).join('  |  '),
      ],
    ].where((t) => t.trim().isNotEmpty).toList();
    final images = <Uint8List>[
      for (final e in els)
        if (e.image != null && e.image!.isNotEmpty) e.image!,
      if (slide.bgImage != null && slide.bgImage!.isNotEmpty) slide.bgImage!,
    ];
    pages.add(DocPage(
      title: texts.isNotEmpty ? texts.first : 'Slide ${i + 1}',
      paragraphs: texts.length > 1 ? texts.sublist(1) : const [],
      images: images,
      // Speaker notes + master/layout ka text bhi search me recognize ho.
      searchExtra: [
        slide.notes,
        for (final e in slide.bgElements) e.text,
      ].where((t) => t.trim().isNotEmpty).join('\n'),
    ));
  }
  return ParsedDoc('Slides', pages, aspect: deck.aspect, deck: deck);
}

ParsedDoc _parseDocx(Uint8List bytes) {
  final z = _zipMap(bytes);
  final xml = _zipText(z, 'word/document.xml');
  if (xml == null) throw 'This does not look like a valid Word (.docx) file';
  final rels = _rels(z, 'word/_rels/document.xml.rels');
  // Walk paragraphs and tables in document order.
  final blocks = <({String text, bool heading, List<Uint8List> images})>[];
  final tokenRe = RegExp(
      r'<w:tbl>.*?</w:tbl>|<w:p(?:\s[^>]*)?>.*?</w:p>',
      dotAll: true);
  for (final m in tokenRe.allMatches(xml)) {
    final chunk = m.group(0)!;
    if (chunk.startsWith('<w:tbl>')) {
      final rows = <String>[];
      for (final row in chunk.split(RegExp(r'</w:tr>'))) {
        final cells = row
            .split(RegExp(r'</w:tc>'))
            .map((c) => _xmlTexts(c, 'w:t').join().trim())
            .where((c) => c.isNotEmpty)
            .toList();
        if (cells.isNotEmpty) rows.add(cells.join('   |   '));
      }
      if (rows.isNotEmpty) {
        blocks.add((text: rows.join('\n'), heading: false, images: const []));
      }
      continue;
    }
    final style =
        RegExp(r'w:val="(Heading\d|Title)"').firstMatch(chunk)?.group(1);
    final text = _xmlTexts(chunk, 'w:t').join();
    final images = <Uint8List>[];
    for (final im in RegExp(r'r:embed="([^"]+)"').allMatches(chunk)) {
      final target = rels[im.group(1)];
      if (target == null) continue;
      final img = _zipBytes(z, _resolveRel('word', target));
      if (img != null && img.isNotEmpty) images.add(img);
    }
    final pageBreak = chunk.contains('w:type="page"') ||
        chunk.contains('lastRenderedPageBreak');
    if (text.trim().isEmpty && images.isEmpty && !pageBreak) continue;
    blocks.add((text: text, heading: style != null, images: images));
    if (pageBreak) {
      blocks.add((text: '\f', heading: false, images: const []));
    }
  }
  // Paginate: ~2600 chars per page, headings start a fresh page when the
  // current page already has content.
  final pages = <DocPage>[];
  var paras = <String>[];
  var imgs = <Uint8List>[];
  var chars = 0;
  var title = '';
  void flush() {
    if (paras.isEmpty && imgs.isEmpty) return;
    pages.add(DocPage(title: title, paragraphs: paras, images: imgs));
    paras = [];
    imgs = [];
    chars = 0;
    title = '';
  }

  for (final b in blocks) {
    if (b.text == '\f') {
      flush();
      continue;
    }
    if (b.heading && (paras.isNotEmpty || imgs.isNotEmpty) && chars > 600) {
      flush();
    }
    if (b.heading && title.isEmpty) title = b.text.trim();
    if (b.text.trim().isNotEmpty) {
      paras.add(b.heading ? '## ${b.text.trim()}' : b.text);
      chars += b.text.length;
    }
    imgs.addAll(b.images);
    if (chars > 2600) flush();
  }
  flush();
  if (pages.isEmpty) {
    pages.add(const DocPage(paragraphs: ['(No readable text in this file)']));
  }
  return ParsedDoc('Document', pages);
}

int _colIndex(String ref) {
  var n = 0;
  for (final ch in ref.codeUnits) {
    if (ch >= 65 && ch <= 90) {
      n = n * 26 + (ch - 64);
    } else {
      break;
    }
  }
  return n - 1;
}

ParsedDoc _parseXlsx(Uint8List bytes) {
  final z = _zipMap(bytes);
  final shared = <String>[];
  final ssXml = _zipText(z, 'xl/sharedStrings.xml');
  if (ssXml != null) {
    for (final si in ssXml.split(RegExp(r'</si>'))) {
      shared.add(_xmlTexts(si, 't').join());
    }
  }
  // Sheet names + order from workbook.xml, targets from its rels.
  final wbXml = _zipText(z, 'xl/workbook.xml') ?? '';
  final wbRels = _rels(z, 'xl/_rels/workbook.xml.rels');
  final sheets = <({String name, String path})>[];
  for (final m in RegExp(r'<sheet\b[^>]*>').allMatches(wbXml)) {
    final tag = m.group(0)!;
    final name =
        _unesc(RegExp(r'name="([^"]*)"').firstMatch(tag)?.group(1) ?? 'Sheet');
    final rid = RegExp(r'r:id="([^"]+)"').firstMatch(tag)?.group(1);
    final target = rid == null ? null : wbRels[rid];
    if (target != null) {
      sheets.add((name: name, path: _resolveRel('xl', target)));
    }
  }
  if (sheets.isEmpty) {
    final paths = z.keys
        .where((n) => RegExp(r'^xl/worksheets/sheet\d+\.xml$').hasMatch(n))
        .toList()
      ..sort();
    for (var i = 0; i < paths.length; i++) {
      sheets.add((name: 'Sheet ${i + 1}', path: paths[i]));
    }
  }
  if (sheets.isEmpty) {
    throw 'This does not look like a valid Excel (.xlsx) file';
  }
  final pages = <DocPage>[];
  for (final sheet in sheets) {
    final xml = _zipText(z, sheet.path) ?? '';
    final rows = <List<String>>[];
    for (final rowChunk in xml.split(RegExp(r'</row>'))) {
      final cells = <int, String>{};
      var maxCol = -1;
      for (final c in RegExp(r'<c\b([^>]*)>(.*?)</c>|<c\b([^>]*)/>',
              dotAll: true)
          .allMatches(rowChunk)) {
        final attrs = c.group(1) ?? c.group(3) ?? '';
        final inner = c.group(2) ?? '';
        final ref = RegExp(r'r="([A-Z]+)\d+"').firstMatch(attrs)?.group(1);
        final type = RegExp(r't="(\w+)"').firstMatch(attrs)?.group(1);
        var value = '';
        final inline = _xmlTexts(inner, 't').join();
        final v = RegExp(r'<v>([^<]*)</v>').firstMatch(inner)?.group(1);
        if (inline.isNotEmpty) {
          value = inline;
        } else if (v != null) {
          if (type == 's') {
            final idx = int.tryParse(v);
            value = (idx != null && idx >= 0 && idx < shared.length)
                ? shared[idx]
                : v;
          } else if (type == 'b') {
            value = v == '1' ? 'TRUE' : 'FALSE';
          } else {
            value = _unesc(v);
          }
        }
        final col = ref == null ? cells.length : _colIndex(ref);
        if (col >= 0) {
          cells[col] = value;
          if (col > maxCol) maxCol = col;
        }
      }
      if (maxCol >= 0 && cells.values.any((e) => e.trim().isNotEmpty)) {
        rows.add(List.generate(maxCol + 1, (i) => cells[i] ?? ''));
      }
    }
    // Split long sheets into pages of 60 rows.
    if (rows.isEmpty) {
      pages.add(DocPage(title: sheet.name, paragraphs: const ['(Empty sheet)']));
    } else {
      for (var start = 0; start < rows.length; start += 60) {
        final end = math.min(start + 60, rows.length);
        pages.add(DocPage(
          title: rows.length > 60
              ? '${sheet.name}  (${start + 1}–$end)'
              : sheet.name,
          table: rows.sublist(start, end),
        ));
      }
    }
  }
  return ParsedDoc('Spreadsheet', pages);
}

ParsedDoc _parseOdf(Uint8List bytes, String ext) {
  final z = _zipMap(bytes);
  final xml = _zipText(z, 'content.xml');
  if (xml == null) throw 'This file could not be read';
  final images = <Uint8List>[];
  for (final name in z.keys) {
    if (name.startsWith('Pictures/')) {
      final img = _zipBytes(z, name);
      if (img != null && img.isNotEmpty) images.add(img);
    }
  }
  if (ext == 'ods') {
    final pages = <DocPage>[];
    for (final tbl in RegExp(r'<table:table\b[^>]*table:name="([^"]*)"[^>]*>(.*?)</table:table>',
            dotAll: true)
        .allMatches(xml)) {
      final rows = <List<String>>[];
      for (final row in (tbl.group(2) ?? '').split(RegExp(r'</table:table-row>'))) {
        final cells = row
            .split(RegExp(r'</table:table-cell>'))
            .map((c) => _stripTags(
                    RegExp(r'<text:p[^>]*>(.*?)</text:p>', dotAll: true)
                            .allMatches(c)
                            .map((m) => m.group(1)!)
                            .join(' '))
                .trim())
            .toList();
        while (cells.isNotEmpty && cells.last.isEmpty) {
          cells.removeLast();
        }
        if (cells.any((c) => c.isNotEmpty)) rows.add(cells);
      }
      pages.add(DocPage(
          title: _unesc(tbl.group(1) ?? 'Sheet'),
          table: rows.isEmpty ? null : rows,
          paragraphs: rows.isEmpty ? const ['(Empty sheet)'] : const []));
    }
    if (pages.isNotEmpty) return ParsedDoc('Spreadsheet', pages);
  }
  final paras = <String>[];
  for (final m
      in RegExp(r'<text:(?:p|h)\b[^>]*>(.*?)</text:(?:p|h)>', dotAll: true)
          .allMatches(xml)) {
    final t = _stripTags(m.group(1)!).trim();
    if (t.isNotEmpty) paras.add(t);
  }
  if (ext == 'odp') {
    // One page per draw:page when present.
    final pageChunks = xml.split(RegExp(r'<draw:page\b')).skip(1).toList();
    if (pageChunks.length > 1) {
      final pages = <DocPage>[];
      for (var i = 0; i < pageChunks.length; i++) {
        final lines = <String>[];
        for (final m in RegExp(r'<text:p\b[^>]*>(.*?)</text:p>', dotAll: true)
            .allMatches(pageChunks[i])) {
          final t = _stripTags(m.group(1)!).trim();
          if (t.isNotEmpty) lines.add(t);
        }
        pages.add(DocPage(
          title: lines.isNotEmpty ? lines.first : 'Slide ${i + 1}',
          paragraphs: lines.length > 1 ? lines.sublist(1) : const [],
        ));
      }
      return ParsedDoc('Slides', pages);
    }
  }
  return ParsedDoc(ext == 'odp' ? 'Slides' : 'Document', [
    DocPage(paragraphs: paras.isEmpty ? const ['(No readable text)'] : paras, images: images)
  ]);
}

ParsedDoc _parseCsv(Uint8List bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  final rows = <List<String>>[];
  for (final line in text.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    // Simple CSV: commas outside quotes.
    final cells = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
          buf.write('"');
          i++;
        } else {
          inQuotes = !inQuotes;
        }
      } else if (ch == ',' && !inQuotes) {
        cells.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    cells.add(buf.toString().trim());
    rows.add(cells);
  }
  final pages = <DocPage>[];
  for (var s = 0; s < rows.length; s += 60) {
    pages.add(DocPage(
        title: rows.length > 60 ? 'Rows ${s + 1}–${math.min(s + 60, rows.length)}' : 'Table',
        table: rows.sublist(s, math.min(s + 60, rows.length))));
  }
  return ParsedDoc('Spreadsheet',
      pages.isEmpty ? [const DocPage(paragraphs: ['(Empty file)'])] : pages);
}

ParsedDoc _parseText(Uint8List bytes) {
  var text = utf8.decode(bytes, allowMalformed: true);
  text = text.replaceAll('\r\n', '\n');
  final lines = text.split('\n');
  final pages = <DocPage>[];
  for (var s = 0; s < lines.length; s += 55) {
    final chunk = lines.sublist(s, math.min(s + 55, lines.length));
    pages.add(DocPage(
      title: lines.length > 55 ? 'Lines ${s + 1}–${s + chunk.length}' : '',
      paragraphs: chunk,
    ));
  }
  return ParsedDoc(
      'Text', pages.isEmpty ? [const DocPage(paragraphs: ['(Empty file)'])] : pages);
}

/// Old binary Office (.ppt/.doc/.xls): pull readable UTF-16LE / ASCII runs.
ParsedDoc _parseLegacy(Uint8List bytes, String ext) {
  final runs = <String>[];
  final buf = StringBuffer();
  void flush() {
    final s = buf.toString().trim();
    if (s.length >= 4 && RegExp(r'[A-Za-zऀ-ॿ]').hasMatch(s)) runs.add(s);
    buf.clear();
  }

  // UTF-16LE runs (most text in legacy Office).
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    final lo = bytes[i], hi = bytes[i + 1];
    final code = lo | (hi << 8);
    final printable = (code >= 0x20 && code < 0x7F) ||
        (code >= 0x900 && code <= 0x97F) ||
        code == 0x0A ||
        code == 0x09;
    if (printable && hi <= 0x09) {
      buf.writeCharCode(code == 0x09 ? 0x20 : code);
    } else {
      flush();
    }
  }
  flush();
  final kind = ext == 'ppt'
      ? 'Slides'
      : ext == 'xls'
          ? 'Spreadsheet'
          : 'Document';
  final pages = <DocPage>[];
  for (var s = 0; s < runs.length; s += 40) {
    pages.add(DocPage(
        paragraphs: runs.sublist(s, math.min(s + 40, runs.length))));
  }
  return ParsedDoc(
    kind,
    pages.isEmpty
        ? [const DocPage(paragraphs: ['No readable text found in this old-format file.'])]
        : pages,
    note:
        'Old .${ext} format: showing extracted text. For full layout, save it as .${ext}x and open again.',
  );
}

// ---------------------------------------------------------------------------
// Reader UI
// ---------------------------------------------------------------------------

enum _Mode { light, sepia, dark }

ParsedDoc _parseInIsolate((Uint8List, String) args) =>
    parseDocument(args.$1, args.$2);

class OfficeReaderScreen extends StatefulWidget {
  final Uint8List bytes;
  final String name;
  final int? initialPage; // resume: open at this page
  final String? originalPath;
  const OfficeReaderScreen(
      {super.key,
      required this.bytes,
      required this.name,
      this.initialPage,
      this.originalPath});

  @override
  State<OfficeReaderScreen> createState() => _OfficeReaderScreenState();
}

class _OfficeReaderScreenState extends State<OfficeReaderScreen> {
  ParsedDoc? _doc;
  String? _error;
  int _page = 0;
  final _ctrl = PageController();
  _Mode _mode = _Mode.light;
  double _fontSize = 16;
  String _query = '';
  Set<int> _bookmarks = {};
  bool _speaking = false;
  bool _pptExact = true; // PowerPoint exact / Card toggle, yaad rehta hai
  bool _barsVisible = true; // landscape exact: tap se top/bottom bars
  final FlutterTts _tts = FlutterTts();
  final SmartTts _smartTts = SmartTts();

  String get _key =>
      'office_bm_${widget.name}_${widget.bytes.length}'.replaceAll(RegExp(r'[^\w]'), '_');

  @override
  void initState() {
    super.initState();
    if (isLargeDocumentSize(widget.bytes.length)) {
      // Last-resort guard: large office files are stopped before
      // parsing so they cannot OOM-close the app.
      _error = largeOfficeMessage(widget.name);
      return;
    }
    // Parse off the UI thread: big PPTX from WhatsApp froze the first
    // frame. Resume copy is deferred for the same reason.
    compute(_parseInIsolate, (widget.bytes, widget.name)).then((doc) {
      if (mounted) setState(() => _doc = doc);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
    Future<void>.delayed(const Duration(seconds: 2), () {
      ResumeStore.remember(widget.name, widget.bytes,
          page: widget.initialPage ?? 0);
    });
    if ((widget.initialPage ?? 0) > 0) {
      _page = widget.initialPage!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_ctrl.hasClients) _ctrl.jumpToPage(_page);
      });
    }
    _loadBookmarks();
    SharedPreferences.getInstance().then((p){ if(mounted) setState(()=>_pptExact=p.getBool('ppt_view_exact')??true); }).catchError((_){});
    _tts.setCompletionHandler(() {
      if (mounted) setState(() => _speaking = false);
    });
  }

  @override
  void dispose() {
    _smartTts.stop();
    _tts.stop();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _loadBookmarks() async {
    try {
      final p = await SharedPreferences.getInstance();
      final saved = p.getStringList(_key) ?? [];
      if (mounted) {
        setState(() => _bookmarks =
            saved.map(int.tryParse).whereType<int>().toSet());
      }
    } catch (_) {}
  }

  Future<void> _toggleBookmark() async {
    setState(() {
      if (_bookmarks.contains(_page)) {
        _bookmarks.remove(_page);
      } else {
        _bookmarks.add(_page);
      }
    });
    showActionFeedback(context, FeedbackKind.star,
        message: _bookmarks.contains(_page)
            ? 'Bookmarked page ${_page + 1}'
            : 'Bookmark removed',
        big: false);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(
          _key, _bookmarks.map((e) => '$e').toList());
    } catch (_) {}
  }

  Color get _bg => switch (_mode) {
        _Mode.light => const Color(0xFFF7F3FF),
        _Mode.sepia => const Color(0xFFF3E7CF),
        _Mode.dark => const Color(0xFF17141F),
      };
  Color get _paper => switch (_mode) {
        _Mode.light => Colors.white,
        _Mode.sepia => const Color(0xFFFBF3DE),
        _Mode.dark => const Color(0xFF241F31),
      };
  Color get _ink => _mode == _Mode.dark ? const Color(0xFFF1ECFF) : kInk;

  Future<void> _setPptExact(bool v) async {
    setState(() => _pptExact = v);
    showActionFeedback(context, FeedbackKind.open,
        message: v ? 'PowerPoint style' : 'Card style', big: false);
    try { final p = await SharedPreferences.getInstance(); await p.setBool('ppt_view_exact', v); } catch (_) {}
  }

  void _goTo(int page) {
    final count = _doc?.pages.length ?? 0;
    if (count == 0) return;
    final target = page.clamp(0, count - 1);
    _ctrl.animateToPage(target,
        duration: const Duration(milliseconds: 320), curve: Curves.easeOut);
  }

  Future<void> _speak() async {
    if (_speaking) {
      await _smartTts.stop();
      await _tts.stop();
      if (mounted) setState(() => _speaking = false);
      return;
    }
    final text = _doc!.pages[_page].text.trim();
    if (text.isEmpty) return;
    setState(() => _speaking = true);
    showActionFeedback(context, FeedbackKind.open,
        message: 'Reading aloud', big: false);
    await _smartTts.speakText(text);
    if (mounted) setState(() => _speaking = false);
  }

  Future<void> _share() async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/${safeName(widget.name)}');
      // safeName strips the dot; keep the real extension for receivers.
      final ext = fileExtension(widget.name);
      final named = ext.isEmpty ? file : File('${file.path}.$ext');
      await named.writeAsBytes(widget.bytes, flush: true);
      await Share.shareXFiles([XFile(named.path)], text: widget.name);
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  Future<void> _convertToPdf() async {
    final doc = _doc!;
    showActionFeedback(context, FeedbackKind.convert,
        message: 'Making PDF…', big: false);
    try {
      final pdf = PdfDocument();
      final deck = doc.deck;
      if (deck != null) {
        // Exact slide-size PDF: same positions, colours and font sizes.
        final pageW = deck.widthInches * 72, pageH = deck.heightInches * 72;
        PdfColor pc(Color c) => PdfColor((c.r * 255).round(),
            (c.g * 255).round(), (c.b * 255).round());
        for (final slide in deck.slides) {
          final section = pdf.sections!.add();
          section.pageSettings.size = Size(pageW, pageH);
          section.pageSettings.margins.all = 0;
          final pg = section.pages.add();
          final g = pg.graphics;
          g.drawRectangle(
              brush: PdfSolidBrush(pc(slide.bgGradient.isEmpty ? slide.bg : slide.bgGradient.first)),
              bounds: Rect.fromLTWH(0, 0, pageW, pageH));
          if (slide.bgImage != null) {
            try {
              g.drawImage(PdfBitmap(slide.bgImage!),
                  Rect.fromLTWH(0, 0, pageW, pageH));
            } catch (_) {}
          }
          for (final e in [...slide.bgElements, ...slide.elements]) {
            final rect = Rect.fromLTWH(
                e.x * pageW, e.y * pageH, e.w * pageW, e.h * pageH);
            if (e.image != null) {
              try { g.drawImage(PdfBitmap(e.image!), rect); } catch (_) {}
            }
            if (e.hasFill && e.type == 'shape') {
              if (e.shape == 'ellipse') {
                g.drawEllipse(rect, brush: PdfSolidBrush(pc(e.fill)));
              } else {
                g.drawRectangle(brush: PdfSolidBrush(pc(e.fill)), bounds: rect);
              }
            }
            if (e.text.trim().isNotEmpty) {
              g.drawString(
                _pdfSafe(e.text),
                PdfStandardFont(PdfFontFamily.helvetica, e.fontSize,
                    style: e.bold ? PdfFontStyle.bold : PdfFontStyle.regular),
                brush: PdfSolidBrush(pc(e.textColor)),
                bounds: rect,
                format: PdfStringFormat(
                  alignment: switch (e.align) {
                    TextAlign.center => PdfTextAlignment.center,
                    TextAlign.right => PdfTextAlignment.right,
                    _ => PdfTextAlignment.left,
                  },
                  wordWrap: PdfWordWrapType.word,
                ),
              );
            }
          }
        }
        if (!mounted) return;
        final base = widget.name.replaceAll(RegExp(r'\.[^.]+$'), '');
        await savePdf(context, pdf, base);
        if (mounted) {
          showActionFeedback(context, FeedbackKind.save, message: 'PDF ready');
        }
        return;
      }
      pdf.pageSettings.size = PdfPageSize.a4;
      pdf.pageSettings.margins.all = 40;
      final titleFont =
          PdfStandardFont(PdfFontFamily.helvetica, 17, style: PdfFontStyle.bold);
      final bodyFont = PdfStandardFont(PdfFontFamily.helvetica, 12);
      for (final page in doc.pages) {
        var p = pdf.pages.add();
        var size = p.getClientSize();
        var y = 0.0;
        void newPageIf(double need) {
          if (y + need > size.height) {
            p = pdf.pages.add();
            size = p.getClientSize();
            y = 0;
          }
        }

        if (page.title.isNotEmpty) {
          newPageIf(30);
          p.graphics.drawString(_pdfSafe(page.title), titleFont,
              brush: PdfSolidBrush(PdfColor(45, 36, 64)),
              bounds: Rect.fromLTWH(0, y, size.width, 26));
          y += 34;
        }
        for (final img in page.images) {
          try {
            final bmp = PdfBitmap(img);
            final w = math.min(size.width, bmp.width.toDouble());
            final h = w * bmp.height / bmp.width;
            final hh = math.min(h, size.height - 20);
            newPageIf(hh + 10);
            p.graphics.drawImage(bmp, Rect.fromLTWH(0, y, w, hh));
            y += hh + 12;
          } catch (_) {}
        }
        final lines = <String>[
          ...page.paragraphs.map((e) => e.replaceFirst('## ', '')),
          if (page.table != null)
            ...page.table!.map((r) => r.join('   |   ')),
        ];
        for (final raw in lines) {
          var line = _pdfSafe(raw);
          do {
            final chunk =
                line.length <= 92 ? line : line.substring(0, 92);
            newPageIf(17);
            if (chunk.trim().isNotEmpty) {
              p.graphics.drawString(chunk, bodyFont,
                  brush: PdfSolidBrush(PdfColor(40, 40, 50)),
                  bounds: Rect.fromLTWH(0, y, size.width, 17));
            }
            y += 17;
            line = line.length <= 92 ? '' : line.substring(92);
          } while (line.isNotEmpty);
          y += 4;
        }
      }
      if (!mounted) return;
      final base = widget.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      await savePdf(context, pdf, base);
      if (mounted) {
        showActionFeedback(context, FeedbackKind.save, message: 'PDF ready');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  /// Standard PDF fonts are Latin-only; keep Hindi out of the drawn text
  /// rather than printing boxes (the reader itself shows it fine).
  String _pdfSafe(String s) =>
      s.replaceAll(RegExp(r'[^\x20-\x7E]'), ' ').replaceAll(RegExp(r' {2,}'), ' ');

  /// Search recognize improve: smart quotes/dash, extra spaces, line
  /// breaks aur zero-width chars ki wajah se match miss nahi hoga.
  String _normSearch(String s) => cleanExtractedText(s)
      .toLowerCase()
      .replaceAll(RegExp(r'[\u2018\u2019\u02BC]'), "'")
      .replaceAll(RegExp(r'[\u201C\u201D]'), '"')
      .replaceAll(RegExp(r'[\u2013\u2014\u2212]'), '-')
      .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF\u00AD]'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  void _showSearch() {
    final controller = TextEditingController(text: _query);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) {
        var query = _query;
        return StatefulBuilder(builder: (ctx, setSheet) {
          final hits = <({int page, int count, String snippet})>[];
          if (query.trim().isNotEmpty) {
            final q = _normSearch(query);
            for (var i = 0; i < _doc!.pages.length; i++) {
              final text = _normSearch(_doc!.pages[i].text);
              final lower = text;
              var count = 0, at = lower.indexOf(q);
              final first = at;
              while (at >= 0) {
                count++;
                at = lower.indexOf(q, at + q.length);
              }
              if (count > 0) {
                final start = math.max(0, first - 40);
                hits.add((
                  page: i,
                  count: count,
                  snippet: text
                      .substring(start, math.min(text.length, first + 70))
                      .replaceAll('\n', ' '),
                ));
              }
            }
          }
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                  left: 18,
                  right: 18,
                  top: 16,
                  bottom: 18 + MediaQuery.of(ctx).viewInsets.bottom),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Search in this file',
                      style: TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w800, color: kInk)),
                  const SizedBox(height: 12),
                  TextField(
                    controller: controller,
                    autofocus: true,
                    decoration: InputDecoration(
                        hintText: 'Type a word…',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  controller.clear();
                                  setSheet(() => query = '');
                                  setState(() => _query = '');
                                })),
                    onChanged: (v) => setSheet(() => query = v),
                  ),
                  const SizedBox(height: 10),
                  if (query.trim().isNotEmpty)
                    Text(
                        hits.isEmpty
                            ? 'No matches'
                            : '${hits.fold<int>(0, (a, h) => a + h.count)} matches on ${hits.length} page(s)',
                        style: const TextStyle(color: kMuted)),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: hits.length,
                      itemBuilder: (_, i) {
                        final h = hits[i];
                        return ListTile(
                          leading: CircleAvatar(child: Text('${h.page + 1}')),
                          title: Text(h.snippet,
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text('${h.count} match(es)'),
                          onTap: () {
                            setState(() => _query = query);
                            Navigator.pop(ctx);
                            _goTo(h.page);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        });
      },
    );
  }

  void _showOutline() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('${_doc!.kind} · ${_doc!.pages.length} pages',
                  style: const TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w800, color: kInk)),
              const SizedBox(height: 10),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _doc!.pages.length,
                  itemBuilder: (_, i) {
                    final p = _doc!.pages[i];
                    final label = p.title.isNotEmpty
                        ? p.title
                        : (p.paragraphs.isNotEmpty
                            ? p.paragraphs.first
                            : 'Page ${i + 1}');
                    return ListTile(
                      leading: CircleAvatar(
                          backgroundColor: i == _page
                              ? kPrimary
                              : const Color(0xFFE9E2FF),
                          child: Text('${i + 1}',
                              style: TextStyle(
                                  color: i == _page ? Colors.white : kInk,
                                  fontSize: 13))),
                      title: Text(label,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: _bookmarks.contains(i)
                          ? const Icon(Icons.bookmark, color: Color(0xFFFFB703))
                          : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        _goTo(i);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _highlighted(String rawText, TextStyle style) {
    final text = cleanExtractedText(rawText);
    style = style.copyWith(
        letterSpacing: 0, fontFamilyFallback: kFontFallback);
    if (_query.trim().isEmpty) return Text(text, style: style);
    final q = _query.toLowerCase();
    final lower = text.toLowerCase();
    final spans = <TextSpan>[];
    var at = 0;
    while (true) {
      final hit = lower.indexOf(q, at);
      if (hit < 0) {
        spans.add(TextSpan(text: text.substring(at)));
        break;
      }
      if (hit > at) spans.add(TextSpan(text: text.substring(at, hit)));
      spans.add(TextSpan(
        text: text.substring(hit, hit + q.length),
        style: const TextStyle(
            backgroundColor: Color(0xFFFFE066), color: Color(0xFF2D2440)),
      ));
      at = hit + q.length;
    }
    return RichText(text: TextSpan(style: style, children: spans));
  }

  /// Exact slide par search highlight: slide waisi ki waisi chalti
  /// rahegi, sirf match wale text box par peeli patti + border aayega.
  Widget _searchWrap(SlideEl e, Size canvas, Widget child) {
    final q = _normSearch(_query);
    if (q.isEmpty) return child;
    final elText = _normSearch([
      e.text,
      for (final row in e.table)
        row.map((c) => c.paras.map((x) => x.text).join(' ')).join(' '),
    ].join(' '));
    if (!elText.contains(q)) return child;
    return Stack(children: [
      child,
      Positioned.fill(
        child: IgnorePointer(
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0x59FFE066),
              border: Border.all(color: const Color(0xFFFFB703), width: 2),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _pageView(DocPage page, int index) {
    // PPT khulne ka style sabse pehla wala card style hi hai (title,
    // photo, bullets ek safed card me). Editing (pencil) aur 3-dot
    // options waise ke waise hain; exact canvas sirf editor ke andar hai.
    final isSlide = _doc!.kind == 'Slides';
    final landscape =
        MediaQuery.of(context).size.width > MediaQuery.of(context).size.height;
    final deck = _doc!.deck;
    if (isSlide && _pptExact && deck != null && index < deck.slides.length) {
      // PowerPoint exact: original size/design/font/colour, screen sides
      // tak full fit (portrait width-full, landscape height-full), pinch zoom.
      return LayoutBuilder(builder: (ctx, box) {
        final w = math.min(box.maxWidth, box.maxHeight * deck.aspect);
        return InteractiveViewer(
          minScale: 1, maxScale: 5,
          child: Center(child: SizedBox(width: w, child: ExactSlideView(deck: deck, slide: deck.slides[index], elementWrapper: _searchWrap))),
        );
      });
    }
    final column = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (page.title.isNotEmpty) ...[
              _highlighted(
                  page.title,
                  TextStyle(
                      fontSize: isSlide ? _fontSize + 13 : _fontSize + 5,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                      height: 1.25)),
              const SizedBox(height: 12),
            ],
            for (final img in page.images) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: isSlide
                          ? double.infinity
                          : MediaQuery.of(context).size.height *
                              (landscape ? 0.52 : 0.42)),
                  child: Image.memory(img, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (page.table != null)
              _tableView(page.table!)
            else
              for (final para in page.paragraphs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: para.startsWith('## ')
                      ? _highlighted(
                          para.substring(3),
                          TextStyle(
                              fontSize: _fontSize + 4,
                              fontWeight: FontWeight.w800,
                              color: _ink,
                              height: 1.3))
                      : _highlighted(
                          isSlide ? '•  $para' : para,
                          TextStyle(
                              fontSize: isSlide ? _fontSize + 3 : _fontSize, color: _ink, height: 1.55)),
                ),
            if (isSlide &&
                page.paragraphs.isEmpty &&
                page.images.isEmpty &&
                deck != null &&
                index < deck.slides.length)
              ExactSlideView(deck: deck, slide: deck.slides[index], elementWrapper: _searchWrap),
            if (page.title.isEmpty &&
                page.paragraphs.isEmpty &&
                page.images.isEmpty &&
                page.table == null)
              Text('(Blank page)', style: TextStyle(color: _ink)),
          ],
        );
    final content = Container(
      // Slides hug the screen sides; documents keep a wider margin.
      margin: EdgeInsets.fromLTRB(isSlide?6:14, isSlide?6:10, isSlide?6:14, isSlide?6:10),
      padding: EdgeInsets.all(isSlide?22:18),
      decoration: BoxDecoration(
        color: _paper,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(
              color: Color(0x22000000), blurRadius: 14, offset: Offset(0, 4))
        ],
      ),
      // Slides: natural height, never clipped (see _ZoomableSlide, which
      // auto-fits the whole slide to the screen). Documents keep their
      // own inner scroll; images fit their aspect box.
      child: isSlide
          ? SingleChildScrollView(child: column)
          : SingleChildScrollView(
              physics: _doc!.kind == 'Image'
                  ? const NeverScrollableScrollPhysics()
                  : const AlwaysScrollableScrollPhysics(),
              child: column,
            ),
    );
    if (isSlide) {
      return _ZoomableSlide(aspect: _doc!.aspect, child: content);
    }
    if (_doc!.kind == 'Image') {
      return InteractiveViewer(
        minScale: 1,
        maxScale: 5,
        panEnabled: true,
        child: Center(
          child: AspectRatio(aspectRatio: 4 / 3, child: content),
        ),
      );
    }
    return content;
  }

  Widget _tableView(List<List<String>> rows) {
    final cols = rows.fold<int>(0, (a, r) => math.max(a, r.length));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowColor: WidgetStatePropertyAll(
            _mode == _Mode.dark ? const Color(0xFF372F4D) : const Color(0xFFE9E2FF)),
        columns: List.generate(
            cols,
            (i) => DataColumn(
                label: Text(i < rows.first.length ? rows.first[i] : '',
                    style: TextStyle(
                        fontWeight: FontWeight.w800, color: _ink)))),
        rows: [
          for (var r = 1; r < rows.length; r++)
            DataRow(cells: [
              for (var c = 0; c < cols; c++)
                DataCell(Text(c < rows[r].length ? rows[r][c] : '',
                    style: TextStyle(color: _ink, fontSize: _fontSize - 2))),
            ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_doc == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.name)),
        body: PastelBackground(
          child: Center(
            child: _error == null
                ? const CircularProgressIndicator()
                : Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                        'This file could not be opened.\n$_error',
                        textAlign: TextAlign.center,
                        style: const TextStyle(height: 1.5, color: kMuted)),
                  ),
          ),
        ),
      );
    }
    final doc = _doc!;
    final size = MediaQuery.of(context).size;
    final immersive = doc.kind == 'Slides' && _pptExact && doc.deck != null &&
        size.width > size.height;
    final topBar = AppBar(
        backgroundColor: _bg,
        foregroundColor: _ink,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            Text('${doc.kind} · ${doc.pages.length} pages',
                style: TextStyle(fontSize: 12, color: _ink.withValues(alpha: 0.65))),
          ],
        ),
        actions: [
          if (['pptx', 'docx'].contains(fileExtension(widget.name)))
            IconButton(
                tooltip: 'Edit',
                icon: const Icon(Icons.edit),
                onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => fileExtension(widget.name) == 'pptx'
                            ? PptxEditorScreen(
                                bytes: widget.bytes, name: widget.name)
                            : DocxEditorScreen(
                                bytes: widget.bytes, name: widget.name),
                      ),
                    )),
          if (doc.kind == 'Slides' && doc.deck != null)
            IconButton(
                tooltip: _pptExact ? 'Card style' : 'PowerPoint style',
                icon: Icon(_pptExact ? Icons.view_agenda_outlined : Icons.slideshow),
                onPressed: () => _setPptExact(!_pptExact)),
          IconButton(
              tooltip: 'Search',
              icon: const Icon(Icons.search),
              onPressed: _showSearch),
          IconButton(
              tooltip: 'Bookmark this page',
              icon: Icon(_bookmarks.contains(_page)
                  ? Icons.bookmark
                  : Icons.bookmark_border),
              onPressed: _toggleBookmark),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'outline':
                  _showOutline();
                case 'speak':
                  _speak();
                case 'share':
                  _share();
                case 'pdf':
                  _convertToPdf();
                case 'light':
                  setState(() => _mode = _Mode.light);
                case 'sepia':
                  setState(() => _mode = _Mode.sepia);
                case 'dark':
                  setState(() => _mode = _Mode.dark);
                case 'ppt_exact':
                  _setPptExact(true);
                case 'ppt_card':
                  _setPptExact(false);
                case 'bigger':
                  setState(() => _fontSize = math.min(26, _fontSize + 2));
                case 'smaller':
                  setState(() => _fontSize = math.max(12, _fontSize - 2));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'outline', child: Text('All pages / outline')),
              PopupMenuItem(value: 'speak', child: Text('Read this page aloud')),
              PopupMenuItem(value: 'pdf', child: Text('Convert to PDF')),
              PopupMenuItem(value: 'share', child: Text('Share original file')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'light', child: Text('Light mode')),
              PopupMenuItem(value: 'sepia', child: Text('Sepia mode')),
              PopupMenuItem(value: 'dark', child: Text('Dark mode')),
              PopupMenuDivider(),
              PopupMenuItem(value: 'ppt_exact', child: Text('PPT: PowerPoint style')),
              PopupMenuItem(value: 'ppt_card', child: Text('PPT: Card style')),
              PopupMenuItem(value: 'bigger', child: Text('Bigger text')),
              PopupMenuItem(value: 'smaller', child: Text('Smaller text')),
            ],
          ),
        ],
      );
    final bottomBar = SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
              child: Row(
                children: [
                  IconButton(
                      tooltip: 'Previous page',
                      icon: Icon(Icons.chevron_left, color: _ink),
                      onPressed: _page > 0 ? () => _goTo(_page - 1) : null),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        LinearProgressIndicator(
                          value: doc.pages.isEmpty
                              ? 0
                              : (_page + 1) / doc.pages.length,
                          backgroundColor: _ink.withValues(alpha: 0.15),
                        ),
                        const SizedBox(height: 4),
                        Text('${_page + 1} / ${doc.pages.length}',
                            style: TextStyle(
                                fontWeight: FontWeight.w700, color: _ink)),
                      ],
                    ),
                  ),
                  IconButton(
                      tooltip: _speaking ? 'Stop reading' : 'Read aloud',
                      icon: Icon(
                          _speaking ? Icons.stop_circle : Icons.volume_up,
                          color: _ink),
                      onPressed: _speak),
                  IconButton(
                      tooltip: 'All pages',
                      icon: Icon(Icons.grid_view, color: _ink),
                      onPressed: _showOutline),
                  IconButton(
                      tooltip: 'Next page',
                      icon: Icon(Icons.chevron_right, color: _ink),
                      onPressed: _page < doc.pages.length - 1
                          ? () => _goTo(_page + 1)
                          : null),
                ],
              ),
            ),
          );
    final pageView = PageView.builder(
              controller: _ctrl,
              itemCount: doc.pages.length,
              onPageChanged: (i) {
                setState(() => _page = i);
                ResumeStore.updatePage(widget.name, i);
                showActionFeedback(context, FeedbackKind.page,
                    message: '${i + 1} / ${doc.pages.length}', big: false);
              },
              itemBuilder: (_, i) => _pageView(doc.pages[i], i),
            );
    return Scaffold(
      backgroundColor: _bg,
      appBar: immersive ? null : topBar,
      body: Stack(children: [
        Positioned.fill(child: immersive
          ? Stack(children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => setState(() => _barsVisible = !_barsVisible),
                  child: pageView,
                ),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                top: _barsVisible ? 0 : -110, left: 0, right: 0,
                child: Material(color: _bg.withValues(alpha: 0.94), child: SafeArea(bottom: false, child: topBar)),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 220),
                bottom: _barsVisible ? 0 : -110, left: 0, right: 0,
                child: Material(color: _bg.withValues(alpha: 0.94), child: bottomBar),
              ),
            ])
          : Column(
        children: [
          if (doc.note != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(14, 4, 14, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: const Color(0xFFFFF3CD),
                  borderRadius: BorderRadius.circular(12)),
              child: Text(doc.note!,
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF6B5410))),
            ),
          Expanded(child: pageView),
          bottomBar,
        ],
      )),
      ]),
    );
  }
}

/// Pehla wala PPT card, pinch zoom; at 1x swipe turns the page.
class _ZoomableSlide extends StatefulWidget {
  final double aspect;
  final Widget child;
  const _ZoomableSlide({required this.aspect, required this.child});

  @override
  State<_ZoomableSlide> createState() => _ZoomableSlideState();
}

class _ZoomableSlideState extends State<_ZoomableSlide> {
  final _transform = TransformationController();
  bool _zoomed = false;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _syncZoom() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, box) {
      // Pehla wala card style: card poori available jagah leta hai,
      // pinch zoom hai, 1x par swipe se page badalta hai.
      return InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        panEnabled: _zoomed,
        boundaryMargin: const EdgeInsets.all(80),
        onInteractionUpdate: (_) => _syncZoom(),
        onInteractionEnd: (_) => _syncZoom(),
        child: SizedBox(
            width: box.maxWidth, height: box.maxHeight, child: widget.child),
      );
    });
  }
}
