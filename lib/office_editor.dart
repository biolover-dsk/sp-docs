// PPTX / DOCX editor for SP Docs Pro (offline, no premium system).
// PPTX: positioned text/image/shape editing on the real slide canvas,
// slide add/duplicate/delete/reorder, notes, themes (backgrounds),
// transitions, entrance animations, present mode, export PPTX + PDF.
// Export edits the original OOXML package in place (master, layouts,
// theme and untouched parts are preserved byte-for-byte).
// DOCX: paragraph/heading edit, add/delete, bold, add image, export
// DOCX + PDF. Hindi text is kept as Unicode throughout.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:xml/xml.dart';

import 'errors.dart';
import 'feedback.dart';
import 'theme.dart';
import 'utils.dart';

// ---------------------------------------------------------------- model

class SlideEl {
  int id;
  String type; // text | image | shape | table
  double x, y, w, h; // fractions of slide size
  String text;
  Uint8List? image;
  String? mediaPath;
  Color fill;
  Color textColor;
  String shape; // rect roundRect ellipse triangle rightArrow star5 line
  double fontSize;
  bool bold;
  TextAlign align;
  bool isNew;
  SlideEl({
    required this.id,
    required this.type,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.text = '',
    this.image,
    this.mediaPath,
    this.fill = const Color(0xFF5B8DEF),
    this.textColor = const Color(0xFF2D2440),
    this.shape = 'rect',
    this.fontSize = 24,
    this.bold = false,
    this.align = TextAlign.left,
    this.isNew = false,
  });
  SlideEl copy() => SlideEl(
        id: id, type: type, x: x, y: y, w: w, h: h, text: text,
        image: image, mediaPath: mediaPath, fill: fill,
        textColor: textColor, shape: shape, fontSize: fontSize,
        bold: bold, align: align, isNew: isNew,
      );
}

class DeckSlide {
  List<SlideEl> elements;
  Color bg;
  String notes;
  String transition; // none fade push wipe split zoom dissolve
  String animation; // none fade fly zoom
  String? sourcePath; // ppt/slides/slideN.xml in the original package
  String? notesPath;
  bool cloneOfSource;
  final Set<int> deletedIds = {};
  DeckSlide({
    required this.elements,
    this.bg = Colors.white,
    this.notes = '',
    this.transition = 'none',
    this.animation = 'none',
    this.sourcePath,
    this.notesPath,
    this.cloneOfSource = false,
  });
  DeckSlide copy({bool clone = false}) => DeckSlide(
        elements: elements.map((e) => e.copy()).toList(),
        bg: bg, notes: notes, transition: transition,
        animation: animation, sourcePath: sourcePath,
        notesPath: clone ? null : notesPath,
        cloneOfSource: clone || cloneOfSource,
      )..deletedIds.addAll(deletedIds);
}

class Deck {
  double widthEmu, heightEmu;
  List<DeckSlide> slides;
  Map<String, List<int>> entries; // original package, edited on export
  Deck(this.widthEmu, this.heightEmu, this.slides, this.entries);
  double get aspect => widthEmu / heightEmu;
}

// ---------------------------------------------------------------- helpers

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _hex(Color c) =>
    (c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

Color _colorFromHex(String? hex, Color fallback) {
  if (hex == null || hex.length != 6) return fallback;
  final v = int.tryParse(hex, radix: 16);
  return v == null ? fallback : Color(0xFF000000 | v);
}

Map<String, List<int>> _entriesOf(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  return {
    for (final f in zip.files)
      if (f.isFile) f.name: List<int>.from(f.content as List<int>)
  };
}

String? _textOf(Map<String, List<int>> e, String path) {
  final b = e[path];
  return b == null ? null : utf8.decode(b, allowMalformed: true);
}

Map<String, String> _relsOf(Map<String, List<int>> e, String relsPath) {
  final xml = _textOf(e, relsPath);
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

String _resolve(String folder, String target) {
  var t = target.replaceAll('\\', '/');
  if (t.startsWith('/')) return t.substring(1);
  final parts = folder.split('/').where((s) => s.isNotEmpty).toList();
  for (final seg in t.split('/')) {
    if (seg == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (seg.isNotEmpty && seg != '.') {
      parts.add(seg);
    }
  }
  return parts.join('/');
}

Uint8List _zipBytes(Map<String, List<int>> entries) {
  final archive = Archive();
  // [Content_Types].xml first, as OOXML readers expect.
  final names = entries.keys.toList()
    ..sort((a, b) {
      if (a == '[Content_Types].xml') return -1;
      if (b == '[Content_Types].xml') return 1;
      return a.compareTo(b);
    });
  for (final name in names) {
    final data = entries[name]!;
    archive.addFile(ArchiveFile(name, data.length, data));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive) ?? const []);
}

// ---------------------------------------------------------------- PPTX parse

Deck parseDeck(Uint8List bytes) {
  final entries = _entriesOf(bytes);
  final presXml = _textOf(entries, 'ppt/presentation.xml');
  if (presXml == null) throw 'This does not look like a valid PowerPoint (.pptx) file';
  var widthEmu = 12192000.0, heightEmu = 6858000.0; // 13.33 x 7.5 in
  final sz = RegExp(r'<p:sldSz[^>]*cx="(\d+)"[^>]*cy="(\d+)"').firstMatch(presXml);
  if (sz != null) {
    widthEmu = double.parse(sz.group(1)!);
    heightEmu = double.parse(sz.group(2)!);
  }
  // Slide order from presentation.xml + its rels (not file numbering).
  final presRels = _relsOf(entries, 'ppt/_rels/presentation.xml.rels');
  var slidePaths = <String>[];
  final lst = RegExp(r'<p:sldIdLst>(.*?)</p:sldIdLst>', dotAll: true)
      .firstMatch(presXml)
      ?.group(1);
  if (lst != null) {
    for (final m in RegExp(r'r:id="([^"]+)"').allMatches(lst)) {
      final target = presRels[m.group(1)];
      if (target != null) slidePaths.add(_resolve('ppt', target));
    }
  }
  if (slidePaths.isEmpty) {
    slidePaths = entries.keys
        .where((n) => RegExp(r'^ppt/slides/slide\d+\.xml$').hasMatch(n))
        .toList()
      ..sort();
  }
  final slides = [
    for (final path in slidePaths)
      _parseSlide(entries, path, widthEmu, heightEmu)
  ];
  if (slides.isEmpty) {
    slides.add(DeckSlide(elements: []));
  }
  return Deck(widthEmu, heightEmu, slides, entries);
}

DeckSlide _parseSlide(Map<String, List<int>> entries, String path,
    double widthEmu, double heightEmu) {
  final xmlText = _textOf(entries, path) ?? '';
  final doc = XmlDocument.parse(xmlText);
  final rels = _relsOf(
      entries, 'ppt/slides/_rels/${path.split('/').last}.rels');
  var bg = Colors.white;
  final bgClr = doc
      .findAllElements('p:bg')
      .firstOrNull
      ?.findAllElements('a:srgbClr')
      .firstOrNull
      ?.getAttribute('val');
  if (bgClr != null) bg = _colorFromHex(bgClr, bg);
  var transition = 'none';
  final tr = doc.findAllElements('p:transition').firstOrNull;
  if (tr != null && tr.childElements.isNotEmpty) {
    transition = tr.childElements.first.name.local;
  }
  final elements = <SlideEl>[];
  final spTree = doc.findAllElements('p:spTree').firstOrNull;
  if (spTree != null) {
    for (final node in spTree.childElements) {
      _collectElements(node, entries, rels, widthEmu, heightEmu, elements);
    }
  }
  // Speaker notes.
  var notes = '';
  String? notesPath;
  for (final entry in rels.entries) {
    final target = _resolve('ppt/slides', entry.value);
    if (target.startsWith('ppt/notesSlides/')) {
      notesPath = target;
      final nXml = _textOf(entries, target);
      if (nXml != null) {
        final nDoc = XmlDocument.parse(nXml);
        final bodies = nDoc.findAllElements('p:txBody').toList();
        // Last text body is the notes placeholder (first is slide image).
        if (bodies.isNotEmpty) {
          notes = bodies.last
              .findAllElements('a:p')
              .map((p) => p.findAllElements('a:t').map((t) => t.innerText).join())
              .join('\n')
              .trim();
        }
      }
    }
  }
  return DeckSlide(
    elements: elements,
    bg: bg,
    notes: notes,
    transition: transition,
    sourcePath: path,
    notesPath: notesPath,
  );
}

void _collectElements(
  XmlElement node,
  Map<String, List<int>> entries,
  Map<String, String> rels,
  double widthEmu,
  double heightEmu,
  List<SlideEl> out,
) {
  final local = node.name.local;
  if (local == 'grpSp') {
    for (final child in node.childElements) {
      _collectElements(child, entries, rels, widthEmu, heightEmu, out);
    }
    return;
  }
  if (!['sp', 'pic', 'cxnSp', 'graphicFrame'].contains(local)) return;
  final cNvPr = node.findAllElements('p:cNvPr').firstOrNull;
  final id = int.tryParse(cNvPr?.getAttribute('id') ?? '') ?? out.length + 2;
  final xfrm = node.findAllElements('a:xfrm').firstOrNull;
  double frac(String tag, String attr, double total, double fallback) {
    final v = xfrm?.getElement(tag)?.getAttribute(attr);
    final n = v == null ? null : double.tryParse(v);
    return n == null ? fallback : n / total;
  }

  final x = frac('a:off', 'x', widthEmu, 0.1);
  final y = frac('a:off', 'y', heightEmu, 0.1);
  final w = frac('a:ext', 'cx', widthEmu, 0.4);
  final h = frac('a:ext', 'cy', heightEmu, 0.2);

  if (local == 'pic') {
    final embed = node
        .findAllElements('a:blip')
        .firstOrNull
        ?.getAttribute('r:embed');
    final target = embed == null ? null : rels[embed];
    final mediaPath = target == null ? null : _resolve('ppt/slides', target);
    final img = mediaPath == null ? null : entries[mediaPath];
    out.add(SlideEl(
      id: id, type: 'image', x: x, y: y, w: w, h: h,
      image: img == null ? null : Uint8List.fromList(img),
      mediaPath: mediaPath,
    ));
    return;
  }
  // Text (shape / connector / table frame).
  final paras = <String>[];
  var fontSize = 24.0;
  var bold = false;
  var textColor = const Color(0xFF2D2440);
  var align = TextAlign.left;
  final txBody = node.findAllElements('p:txBody').firstOrNull ??
      node.findAllElements('a:txBody').firstOrNull;
  if (txBody != null) {
    for (final p in txBody.findAllElements('a:p')) {
      final line = p.findAllElements('a:t').map((t) => t.innerText).join();
      paras.add(line);
      final pPr = p.getElement('a:pPr');
      align = switch (pPr?.getAttribute('algn')) {
        'ctr' => TextAlign.center,
        'r' => TextAlign.right,
        _ => align,
      };
      for (final rPr in p.findAllElements('a:rPr')) {
        final sz = double.tryParse(rPr.getAttribute('sz') ?? '');
        if (sz != null && sz > 0) fontSize = math.max(fontSize, sz / 100);
        if (rPr.getAttribute('b') == '1') bold = true;
        final clr = rPr
            .findAllElements('a:srgbClr')
            .firstOrNull
            ?.getAttribute('val');
        if (clr != null) textColor = _colorFromHex(clr, textColor);
      }
    }
  } else if (local == 'graphicFrame') {
    for (final tc in node.findAllElements('a:tc')) {
      paras.add(tc.findAllElements('a:t').map((t) => t.innerText).join(' '));
    }
  }
  final geom = node
      .findAllElements('a:prstGeom')
      .firstOrNull
      ?.getAttribute('prst');
  final fillHex = node
      .findAllElements('p:spPr')
      .firstOrNull
      ?.findAllElements('a:solidFill')
      .firstOrNull
      ?.findAllElements('a:srgbClr')
      .firstOrNull
      ?.getAttribute('val');
  final hasFill = fillHex != null;
  final text = paras.join('\n').trimRight();
  out.add(SlideEl(
    id: id,
    type: local == 'graphicFrame'
        ? 'table'
        : (hasFill && geom != null && geom != 'rect' || (hasFill && text.isEmpty)
            ? 'shape'
            : 'text'),
    x: x, y: y, w: w, h: h,
    text: text,
    fill: _colorFromHex(fillHex, const Color(0xFF5B8DEF)),
    textColor: textColor,
    shape: geom ?? 'rect',
    fontSize: fontSize,
    bold: bold,
    align: align,
  ));
}

// ---------------------------------------------------------------- PPTX export

String _txBodyXml(SlideEl e) {
  final algn = switch (e.align) {
    TextAlign.center => 'ctr',
    TextAlign.right => 'r',
    _ => 'l',
  };
  final sz = (e.fontSize * 100).round();
  final paras = e.text.split('\n').map((line) {
    final run = line.isEmpty
        ? ''
        : '<a:r><a:rPr lang="en-IN" sz="$sz"${e.bold ? ' b="1"' : ''}>'
            '<a:solidFill><a:srgbClr val="${_hex(e.textColor)}"/></a:solidFill>'
            '<a:latin typeface="Calibri"/><a:cs typeface="Calibri"/></a:rPr>'
            '<a:t>${_esc(line)}</a:t></a:r>';
    return '<a:p><a:pPr algn="$algn"/>$run</a:p>';
  }).join();
  return '<p:txBody><a:bodyPr wrap="square"><a:normAutofit/></a:bodyPr>'
      '<a:lstStyle/>$paras</p:txBody>';
}

String _shapeXml(SlideEl e, Deck deck, {String? embedId}) {
  final cx = (e.x * deck.widthEmu).round();
  final cy = (e.y * deck.heightEmu).round();
  final w = math.max(1, (e.w * deck.widthEmu).round());
  final h = math.max(1, (e.h * deck.heightEmu).round());
  final xfrm = '<a:xfrm><a:off x="$cx" y="$cy"/><a:ext cx="$w" cy="$h"/></a:xfrm>';
  if (e.type == 'image') {
    return '<p:pic><p:nvPicPr><p:cNvPr id="${e.id}" name="Picture ${e.id}"/>'
        '<p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>'
        '<p:blipFill><a:blip r:embed="$embedId"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>'
        '<p:spPr>$xfrm<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>';
  }
  final geom = e.type == 'shape' ? e.shape : 'rect';
  final fill = e.type == 'shape'
      ? '<a:solidFill><a:srgbClr val="${_hex(e.fill)}"/></a:solidFill>'
      : '<a:noFill/>';
  return '<p:sp><p:nvSpPr><p:cNvPr id="${e.id}" name="Shape ${e.id}"/>'
      '<p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
      '<p:spPr>$xfrm<a:prstGeom prst="$geom"><a:avLst/></a:prstGeom>$fill</p:spPr>'
      '${_txBodyXml(e)}</p:sp>';
}

String _blankSlideXml() =>
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
    '<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
    '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
    '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>'
    '<a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
    '</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>';

String _relsXml(List<({String id, String type, String target})> rels) =>
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '${rels.map((r) => '<Relationship Id="${r.id}" Type="${r.type}" Target="${r.target}"/>').join()}'
    '</Relationships>';

const _relSlide =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide';
const _relLayout =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout';
const _relImage =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';
const _relNotes =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesSlide';

int _nextRelId(Map<String, String> rels) {
  var max = 0;
  for (final id in rels.keys) {
    final n = int.tryParse(id.replaceAll('rId', '')) ?? 0;
    if (n > max) max = n;
  }
  return max + 1;
}

/// Adds a relationship to a .rels part, returns its rId.
String _addRel(Map<String, List<int>> entries, String relsPath,
    String type, String target) {
  final existing = _relsOf(entries, relsPath);
  final id = 'rId${_nextRelId(existing)}';
  final list = <({String id, String type, String target})>[];
  final old = _textOf(entries, relsPath);
  if (old != null) {
    for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(old)) {
      final tag = m.group(0)!;
      list.add((
        id: RegExp(r'Id="([^"]+)"').firstMatch(tag)?.group(1) ?? '',
        type: RegExp(r'Type="([^"]+)"').firstMatch(tag)?.group(1) ?? '',
        target: RegExp(r'Target="([^"]+)"').firstMatch(tag)?.group(1) ?? '',
      ));
    }
  }
  list.add((id: id, type: type, target: target));
  entries[relsPath] = utf8.encode(_relsXml(list));
  return id;
}

void _ensureContentType(
    Map<String, List<int>> entries, String part, String contentType) {
  var ct = _textOf(entries, '[Content_Types].xml') ?? '';
  if (ct.contains('PartName="/$part"')) return;
  ct = ct.replaceFirst('</Types>',
      '<Override PartName="/$part" ContentType="$contentType"/></Types>');
  entries['[Content_Types].xml'] = utf8.encode(ct);
}

void _ensureDefaultContentType(
    Map<String, List<int>> entries, String ext, String contentType) {
  var ct = _textOf(entries, '[Content_Types].xml') ?? '';
  if (RegExp('Extension="$ext"').hasMatch(ct)) return;
  ct = ct.replaceFirst(
      '<Types', '<Types').replaceFirst('</Types>',
      '<Default Extension="$ext" ContentType="$contentType"/></Types>');
  entries['[Content_Types].xml'] = utf8.encode(ct);
}

String _transitionXml(String kind) {
  if (kind == 'none') return '';
  final inner = switch (kind) {
    'fade' => '<p:fade thruBlk="1"/>',
    'push' => '<p:push/>',
    'wipe' => '<p:wipe/>',
    'split' => '<p:split orient="horz" dir="out"/>',
    'zoom' => '<p:zoom/>',
    'dissolve' => '<p:dissolve/>',
    _ => '<p:fade thruBlk="1"/>',
  };
  return '<p:transition spd="med">$inner</p:transition>';
}

String _timingXml(String animation, List<SlideEl> elements) {
  if (animation == 'none' || elements.isEmpty) return '';
  final preset = switch (animation) { 'fly' => 5, 'zoom' => 23, _ => 10 };
  var nodeId = 3;
  final effects = StringBuffer();
  for (final e in elements) {
    final a = nodeId++, b = nodeId++, c = nodeId++;
    effects.write('<p:par><p:cTn id="$a" fill="hold"><p:stCondLst>'
        '<p:cond delay="indefinite" evt="onClick"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond>'
        '</p:stCondLst><p:childTnLst><p:par><p:cTn id="$b" fill="hold">'
        '<p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>'
        '<p:par><p:cTn id="$c" presetID="$preset" presetClass="entr" presetSubtype="0" '
        'fill="hold" grpId="0" nodeType="clickEffect"><p:stCondLst><p:cond delay="0"/></p:stCondLst>'
        '<p:childTnLst><p:set><p:cBhvr><p:cTn id="${nodeId++}" dur="1" fill="hold">'
        '<p:stCondLst><p:cond delay="0"/></p:stCondLst></p:cTn>'
        '<p:tgtEl><p:spTgt spid="${e.id}"/></p:tgtEl>'
        '<p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:cBhvr>'
        '<p:to><p:strVal val="visible"/></p:to></p:set>'
        '<p:animEffect transition="in" filter="fade"><p:cBhvr>'
        '<p:cTn id="${nodeId++}" dur="600"/><p:tgtEl><p:spTgt spid="${e.id}"/></p:tgtEl>'
        '</p:cBhvr></p:animEffect></p:childTnLst></p:cTn></p:par>'
        '</p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par>');
  }
  return '<p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot">'
      '<p:childTnLst><p:seq concurrent="1" nextAc="seek">'
      '<p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>'
      '$effects</p:childTnLst></p:cTn>'
      '<p:prevCondLst><p:cond delay="indefinite" evt="onClick"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst>'
      '<p:nextCondLst><p:cond delay="indefinite" evt="onClick"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst>'
      '</p:seq></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>';
}

/// Applies one slide's edits into [entries]; returns its slide part path.
String _exportSlide(
    Deck deck, DeckSlide slide, Map<String, List<int>> entries, int index) {
  var path = slide.sourcePath;
  final isClone = slide.cloneOfSource && path != null;
  if (path == null || isClone) {
    var n = 1;
    while (entries.containsKey('ppt/slides/slide$n.xml')) {
      n++;
    }
    final newPath = 'ppt/slides/slide$n.xml';
    if (isClone) {
      entries[newPath] = List<int>.from(entries[path]!);
      final srcRels = 'ppt/slides/_rels/${path.split('/').last}.rels';
      final relsText = _textOf(entries, srcRels);
      if (relsText != null) {
        // Clone keeps layout/media rels, drops the notes rel.
        final kept = RegExp(r'<Relationship\b[^>]*>')
            .allMatches(relsText)
            .map((m) => m.group(0)!)
            .where((t) => !t.contains('notesSlide'))
            .join();
        entries['ppt/slides/_rels/slide$n.xml.rels'] = utf8.encode(
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '$kept</Relationships>');
      }
    } else {
      entries[newPath] = utf8.encode(_blankSlideXml());
      final layout = entries.keys
              .where((k) => RegExp(r'^ppt/slideLayouts/slideLayout\d+\.xml$')
                  .hasMatch(k))
              .firstOrNull ??
          'ppt/slideLayouts/slideLayout1.xml';
      entries['ppt/slides/_rels/slide$n.xml.rels'] = utf8.encode(_relsXml([
        (
          id: 'rId1',
          type: _relLayout,
          target: '../slideLayouts/${layout.split('/').last}'
        )
      ]));
    }
    _ensureContentType(entries, newPath,
        'application/vnd.openxmlformats-officedocument.presentationml.slide+xml');
    path = newPath;
    slide.sourcePath = newPath;
    slide.cloneOfSource = false;
  }
  final relsPath = 'ppt/slides/_rels/${path.split('/').last}.rels';
  final doc = XmlDocument.parse(_textOf(entries, path)!);
  final root = doc.rootElement;
  final cSld = root.getElement('p:cSld')!;
  // Background / theme colour.
  cSld.findAllElements('p:bg').toList().forEach((e) => e.remove());
  final bg = XmlDocument.parse(
          '<p:bg xmlns:p="urn:x" xmlns:a="urn:y"><p:bgPr><a:solidFill>'
          '<a:srgbClr val="${_hex(slide.bg)}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>')
      .rootElement
      .copy();
  cSld.children.insert(0, bg);
  final spTree = cSld.getElement('p:spTree')!;
  // Existing nodes by shape id.
  final nodes = <int, XmlElement>{};
  for (final node in spTree.descendants.whereType<XmlElement>()) {
    if (node.name.local == 'cNvPr') {
      final id = int.tryParse(node.getAttribute('id') ?? '');
      var parent = node.parent;
      while (parent is XmlElement &&
          !['sp', 'pic', 'cxnSp', 'graphicFrame']
              .contains(parent.name.local)) {
        parent = parent.parent;
      }
      if (id != null && parent is XmlElement) nodes[id] = parent;
    }
  }
  for (final id in slide.deletedIds) {
    nodes[id]?.remove();
  }
  String? embedFor(SlideEl e) {
    if (e.image == null) return null;
    var media = e.mediaPath;
    if (media == null || e.isNew) {
      final ext = (e.image!.length > 3 && e.image![0] == 0x89) ? 'png' : 'jpg';
      media =
          'ppt/media/spdocs_${DateTime.now().microsecondsSinceEpoch}_${e.id}.$ext';
      entries[media] = e.image!;
      _ensureDefaultContentType(
          entries, ext, ext == 'png' ? 'image/png' : 'image/jpeg');
      e.mediaPath = media;
    } else {
      entries[media] = e.image!; // replaced picture, same part
    }
    return _addRel(entries, relsPath, _relImage,
        '../media/${media.split('/').last}');
  }

  for (final e in slide.elements) {
    final node = e.isNew ? null : nodes[e.id];
    if (node == null) {
      final xml = _shapeXml(e, deck,
          embedId: e.type == 'image' ? embedFor(e) : null);
      final el = XmlDocument.parse(
              '<root xmlns:p="urn:p" xmlns:a="urn:a" xmlns:r="urn:r">$xml</root>')
          .rootElement
          .childElements
          .first
          .copy();
      spTree.children.add(el);
      e.isNew = false;
      continue;
    }
    // Position / size.
    final xfrm = node.findAllElements('a:xfrm').firstOrNull;
    if (xfrm != null) {
      xfrm.getElement('a:off')?.setAttribute(
          'x', '${(e.x * deck.widthEmu).round()}');
      xfrm.getElement('a:off')?.setAttribute(
          'y', '${(e.y * deck.heightEmu).round()}');
      xfrm.getElement('a:ext')?.setAttribute(
          'cx', '${math.max(1, (e.w * deck.widthEmu).round())}');
      xfrm.getElement('a:ext')?.setAttribute(
          'cy', '${math.max(1, (e.h * deck.heightEmu).round())}');
    }
    if (e.type == 'image') {
      final blip = node.findAllElements('a:blip').firstOrNull;
      final embed = embedFor(e);
      if (blip != null && embed != null) {
        blip.setAttribute('r:embed', embed);
      }
    } else if (node.name.local != 'graphicFrame') {
      // Replace text body with edited text/style.
      node.findAllElements('p:txBody').toList().forEach((t) => t.remove());
      final tx = XmlDocument.parse(
              '<root xmlns:p="urn:p" xmlns:a="urn:a">${_txBodyXml(e)}</root>')
          .rootElement
          .childElements
          .first
          .copy();
      node.children.add(tx);
      // Shape fill.
      if (e.type == 'shape') {
        final spPr = node.getElement('p:spPr');
        if (spPr != null) {
          spPr.findAllElements('a:solidFill').toList().forEach((f) => f.remove());
          spPr.findAllElements('a:noFill').toList().forEach((f) => f.remove());
          final fill = XmlDocument.parse(
                  '<root xmlns:a="urn:a"><a:solidFill><a:srgbClr val="${_hex(e.fill)}"/></a:solidFill></root>')
              .rootElement
              .childElements
              .first
              .copy();
          final geom = spPr.getElement('a:prstGeom');
          if (geom != null) {
            geom.setAttribute('prst', e.shape);
            spPr.children.insert(spPr.children.indexOf(geom) + 1, fill);
          } else {
            spPr.children.add(fill);
          }
        }
      }
    } else {
      // Table: rewrite cell texts line by line.
      final lines = e.text.split('\n');
      final cells = node.findAllElements('a:tc').toList();
      for (var i = 0; i < cells.length; i++) {
        final texts = cells[i].findAllElements('a:t').toList();
        if (texts.isNotEmpty) {
          texts.first.innerText = i < lines.length ? lines[i] : '';
          for (final extra in texts.skip(1)) {
            extra.innerText = '';
          }
        }
      }
    }
  }
  // Transition + animation (replace any existing).
  root.findAllElements('p:transition').toList().forEach((e) => e.remove());
  root.findAllElements('p:timing').toList().forEach((e) => e.remove());
  final tail = '${_transitionXml(slide.transition)}'
      '${_timingXml(slide.animation, slide.elements)}';
  if (tail.isNotEmpty) {
    final frag = XmlDocument.parse(
        '<root xmlns:p="urn:p" xmlns:a="urn:a">$tail</root>');
    for (final el in frag.rootElement.childElements) {
      root.children.add(el.copy());
    }
  }
  entries[path] =
      utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n$doc');
  _exportNotes(slide, entries, path, relsPath);
  return path;
}

void _exportNotes(DeckSlide slide, Map<String, List<int>> entries,
    String slidePath, String slideRelsPath) {
  if (slide.notes.trim().isEmpty && slide.notesPath == null) return;
  var notesPath = slide.notesPath;
  if (notesPath == null) {
    var n = 1;
    while (entries.containsKey('ppt/notesSlides/notesSlide$n.xml')) {
      n++;
    }
    notesPath = 'ppt/notesSlides/notesSlide$n.xml';
    entries[notesPath] = utf8.encode(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
        '<p:notes xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
        '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>'
        '<a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
        '<p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/>'
        '<p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr>'
        '<p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>'
        '<p:sp><p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/>'
        '<p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr>'
        '<p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/>'
        '<p:txBody><a:bodyPr/><a:lstStyle/><a:p/></p:txBody></p:sp>'
        '</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>');
    _ensureContentType(entries, notesPath,
        'application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml');
    final rels = <({String id, String type, String target})>[
      (
        id: 'rId1',
        type: _relSlide,
        target: '../slides/${slidePath.split('/').last}'
      )
    ];
    final master = entries.keys
        .where((k) => k.startsWith('ppt/notesMasters/'))
        .firstOrNull;
    if (master != null) {
      rels.add((
        id: 'rId2',
        type:
            'http://schemas.openxmlformats.org/officeDocument/2006/relationships/notesMaster',
        target: '../notesMasters/${master.split('/').last}'
      ));
    }
    entries['ppt/notesSlides/_rels/notesSlide$n.xml.rels'] =
        utf8.encode(_relsXml(rels));
    _addRel(entries, slideRelsPath, _relNotes,
        '../notesSlides/notesSlide$n.xml');
    slide.notesPath = notesPath;
  }
  final doc = XmlDocument.parse(_textOf(entries, notesPath)!);
  final bodies = doc.findAllElements('p:txBody').toList();
  if (bodies.isNotEmpty) {
    final body = bodies.last;
    body.findAllElements('a:p').toList().forEach((p) => p.remove());
    for (final line in slide.notes.split('\n')) {
      final p = XmlDocument.parse(
              '<root xmlns:a="urn:a"><a:p><a:r><a:rPr lang="en-IN"/>'
              '<a:t>${_esc(line)}</a:t></a:r></a:p></root>')
          .rootElement
          .childElements
          .first
          .copy();
      body.children.add(p);
    }
  }
  entries[notesPath] =
      utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n$doc');
}

Uint8List exportPptx(Deck deck) {
  final entries = {
    for (final e in deck.entries.entries) e.key: List<int>.from(e.value)
  };
  final paths = <String>[];
  for (var i = 0; i < deck.slides.length; i++) {
    paths.add(_exportSlide(deck, deck.slides[i], entries, i));
  }
  // Rebuild presentation slide list + rels in the edited order.
  final presRelsPath = 'ppt/_rels/presentation.xml.rels';
  final oldRels = _textOf(entries, presRelsPath) ?? '';
  final kept = <({String id, String type, String target})>[];
  var maxId = 0;
  for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(oldRels)) {
    final tag = m.group(0)!;
    final id = RegExp(r'Id="([^"]+)"').firstMatch(tag)?.group(1) ?? '';
    final type = RegExp(r'Type="([^"]+)"').firstMatch(tag)?.group(1) ?? '';
    final target =
        RegExp(r'Target="([^"]+)"').firstMatch(tag)?.group(1) ?? '';
    maxId = math.max(maxId, int.tryParse(id.replaceAll('rId', '')) ?? 0);
    if (type != _relSlide) kept.add((id: id, type: type, target: target));
  }
  final sldIds = StringBuffer();
  for (var i = 0; i < paths.length; i++) {
    final rid = 'rId${++maxId}';
    kept.add((
      id: rid,
      type: _relSlide,
      target: paths[i].replaceFirst('ppt/', '')
    ));
    sldIds.write('<p:sldId id="${256 + i}" r:id="$rid"/>');
  }
  entries[presRelsPath] = utf8.encode(_relsXml(kept));
  var pres = _textOf(entries, 'ppt/presentation.xml')!;
  pres = pres.replaceAll(
      RegExp(r'<p:sldIdLst>.*?</p:sldIdLst>', dotAll: true),
      '<p:sldIdLst>$sldIds</p:sldIdLst>');
  entries['ppt/presentation.xml'] = utf8.encode(pres);
  deck.entries = entries;
  return _zipBytes(entries);
}

// ---------------------------------------------------------------- PPTX UI

const _palette = <Color>[
  Color(0xFF5B8DEF), Color(0xFF9B5DE5), Color(0xFFF15BB5),
  Color(0xFFFF8A3D), Color(0xFF00B4A2), Color(0xFFE63946),
  Color(0xFFFFD60A), Color(0xFF2D2440), Colors.white,
];
const _themes = <({String name, Color bg, Color accent})>[
  (name: 'White', bg: Colors.white, accent: Color(0xFF5B8DEF)),
  (name: 'Pastel', bg: Color(0xFFF1EAFE), accent: Color(0xFF9B5DE5)),
  (name: 'Sky', bg: Color(0xFFDCE9FF), accent: Color(0xFF066CFF)),
  (name: 'Mint', bg: Color(0xFFDFF7EE), accent: Color(0xFF00B4A2)),
  (name: 'Peach', bg: Color(0xFFFFEDE0), accent: Color(0xFFFF8A3D)),
  (name: 'Dark', bg: Color(0xFF241F31), accent: Color(0xFFF15BB5)),
];

class PptxEditorScreen extends StatefulWidget {
  final Uint8List bytes;
  final String name;
  const PptxEditorScreen({super.key, required this.bytes, required this.name});
  @override
  State<PptxEditorScreen> createState() => _PptxEditorScreenState();
}

class _PptxEditorScreenState extends State<PptxEditorScreen> {
  Deck? _deck;
  String? _error;
  int _slide = 0;
  SlideEl? _selected;
  bool _busy = false;
  final List<List<DeckSlide>> _undo = [];
  final List<List<DeckSlide>> _redo = [];

  DeckSlide get _current => _deck!.slides[_slide];
  int get _nextId =>
      _current.elements.fold<int>(1, (a, e) => math.max(a, e.id)) + 1;

  @override
  void initState() {
    super.initState();
    try {
      _deck = parseDeck(widget.bytes);
    } catch (e) {
      _error = '$e';
    }
  }

  void _snapshot() {
    _undo.add(_deck!.slides.map((s) => s.copy()).toList());
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
  }

  void _restore(List<DeckSlide> slides) {
    setState(() {
      _deck!.slides = slides;
      _slide = _slide.clamp(0, slides.length - 1);
      _selected = null;
    });
  }

  Future<void> _save({required bool pdf}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final base = widget.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      if (pdf) {
        final doc = await _deckToPdf(_deck!);
        if (mounted) await savePdf(context, doc, base);
      } else {
        final bytes = exportPptx(_deck!);
        final dir = await getApplicationDocumentsDirectory();
        final file = File('${dir.path}/${safeName(base)}-edited.pptx');
        await file.writeAsBytes(bytes, flush: true);
        if (mounted) await saveFileFlow(context, file);
      }
      if (mounted) {
        showActionFeedback(context, FeedbackKind.save, message: 'Saved');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<PdfDocument> _deckToPdf(Deck deck) async {
    final doc = PdfDocument();
    PdfTrueTypeFont? hindi;
    try {
      final data = await rootBundle.load('assets/fonts/NotoSansDevanagari.ttf');
      hindi = PdfTrueTypeFont(data.buffer.asUint8List(), 14);
    } catch (_) {}
    final pageW = 960.0;
    final pageH = pageW / deck.aspect;
    for (final slide in deck.slides) {
      final section = doc.sections!.add();
      section.pageSettings.size = Size(pageW, pageH);
      section.pageSettings.margins.all = 0;
      final page = section.pages.add();
      final g = page.graphics;
      g.drawRectangle(
          brush: PdfSolidBrush(
              PdfColor(slide.bg.r255, slide.bg.g255, slide.bg.b255)),
          bounds: Rect.fromLTWH(0, 0, pageW, pageH));
      for (final e in slide.elements) {
        final rect = Rect.fromLTWH(
            e.x * pageW, e.y * pageH, e.w * pageW, e.h * pageH);
        if (e.type == 'image' && e.image != null) {
          try {
            g.drawImage(PdfBitmap(e.image!), rect);
          } catch (_) {}
          continue;
        }
        if (e.type == 'shape') {
          final brush =
              PdfSolidBrush(PdfColor(e.fill.r255, e.fill.g255, e.fill.b255));
          if (e.shape == 'ellipse') {
            g.drawEllipse(rect, brush: brush);
          } else {
            g.drawRectangle(brush: brush, bounds: rect);
          }
        }
        if (e.text.trim().isNotEmpty) {
          final size = e.fontSize * pageW / 1280;
          final font = hindi != null
              ? PdfTrueTypeFont(
                  (await rootBundle.load('assets/fonts/NotoSansDevanagari.ttf'))
                      .buffer
                      .asUint8List(),
                  size,
                  style: e.bold ? PdfFontStyle.bold : PdfFontStyle.regular)
              : PdfStandardFont(PdfFontFamily.helvetica, size,
                  style: e.bold ? PdfFontStyle.bold : PdfFontStyle.regular);
          g.drawString(
            e.text,
            font,
            brush: PdfSolidBrush(
                PdfColor(e.textColor.r255, e.textColor.g255, e.textColor.b255)),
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
    return doc;
  }

  void _addText() {
    _snapshot();
    final e = SlideEl(
        id: _nextId, type: 'text', x: 0.15, y: 0.4, w: 0.7, h: 0.18,
        text: 'New text', fontSize: 32, bold: true, isNew: true);
    setState(() {
      _current.elements.add(e);
      _selected = e;
    });
    _editText(e);
  }

  void _addShape(String shape) {
    _snapshot();
    final e = SlideEl(
        id: _nextId, type: 'shape', x: 0.35, y: 0.35, w: 0.3, h: 0.3,
        shape: shape, isNew: true);
    setState(() {
      _current.elements.add(e);
      _selected = e;
    });
  }

  Future<void> _addImage({bool replace = false}) async {
    final picked =
        await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    _snapshot();
    setState(() {
      if (replace && _selected?.type == 'image') {
        _selected!.image = bytes;
        _selected!.mediaPath = null;
        _selected!.isNew = false;
      } else {
        final e = SlideEl(
            id: _nextId, type: 'image', x: 0.25, y: 0.25, w: 0.5, h: 0.5,
            image: bytes, isNew: true);
        _current.elements.add(e);
        _selected = e;
      }
    });
  }

  Future<void> _editText(SlideEl e) async {
    final ctrl = TextEditingController(text: e.text);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit text'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 6,
          decoration: const InputDecoration(hintText: 'Type here…'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('Done')),
        ],
      ),
    );
    if (result != null && mounted) {
      _snapshot();
      setState(() => e.text = result);
    }
  }

  Future<void> _editNotes() async {
    final ctrl = TextEditingController(text: _current.notes);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Speaker notes — slide ${_slide + 1}'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 6,
          decoration: const InputDecoration(
              hintText: 'Notes only you see while presenting…'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('Save')),
        ],
      ),
    );
    if (result != null && mounted) {
      _snapshot();
      setState(() => _current.notes = result);
    }
  }

  void _slideOp(String op) {
    _snapshot();
    setState(() {
      final slides = _deck!.slides;
      switch (op) {
        case 'add':
          slides.insert(
              _slide + 1,
              DeckSlide(elements: [
                SlideEl(
                    id: 2, type: 'text', x: 0.1, y: 0.4, w: 0.8, h: 0.2,
                    text: 'New slide', fontSize: 40, bold: true,
                    align: TextAlign.center, isNew: true)
              ], bg: _current.bg));
          _slide++;
        case 'duplicate':
          slides.insert(_slide + 1, _current.copy(clone: true));
          _slide++;
        case 'delete':
          if (slides.length > 1) {
            slides.removeAt(_slide);
            _slide = _slide.clamp(0, slides.length - 1);
          }
        case 'left':
          if (_slide > 0) {
            final s = slides.removeAt(_slide);
            slides.insert(--_slide, s);
          }
        case 'right':
          if (_slide < slides.length - 1) {
            final s = slides.removeAt(_slide);
            slides.insert(++_slide, s);
          }
      }
      _selected = null;
    });
  }

  Widget _elementView(SlideEl e, Size canvas) {
    final selected = identical(e, _selected);
    Widget child;
    if (e.type == 'image') {
      child = e.image == null
          ? const ColoredBox(
              color: Color(0xFFE9E2FF),
              child: Center(child: Icon(Icons.image_not_supported)))
          : Image.memory(e.image!, fit: BoxFit.contain);
    } else {
      final scale = canvas.width / 1280;
      child = Container(
        decoration: e.type == 'shape'
            ? ShapeDecoration(
                color: e.fill,
                shape: switch (e.shape) {
                  'ellipse' => const OvalBorder(),
                  'roundRect' => RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18)),
                  _ => const RoundedRectangleBorder(),
                },
              )
            : null,
        alignment: Alignment.topLeft,
        padding: const EdgeInsets.all(4),
        child: Text(
          e.text,
          textAlign: e.align,
          style: TextStyle(
            fontSize: math.max(8, e.fontSize * scale),
            fontWeight: e.bold ? FontWeight.w800 : FontWeight.normal,
            color: e.textColor,
            height: 1.2,
            fontFamilyFallback: kFontFallback,
          ),
        ),
      );
      if (e.type == 'shape' &&
          ['triangle', 'rightArrow', 'star5'].contains(e.shape)) {
        child = CustomPaint(
          painter: _ShapePainter(e.shape, e.fill),
          child: child,
        );
      }
    }
    return Positioned(
      left: e.x * canvas.width,
      top: e.y * canvas.height,
      width: math.max(24, e.w * canvas.width),
      height: math.max(20, e.h * canvas.height),
      child: GestureDetector(
        onTap: () => setState(() => _selected = e),
        onDoubleTap: () {
          setState(() => _selected = e);
          if (e.type == 'image') {
            _addImage(replace: true);
          } else {
            _editText(e);
          }
        },
        onPanUpdate: selected
            ? (d) => setState(() {
                  e.x = (e.x + d.delta.dx / canvas.width)
                      .clamp(0.0, 1 - e.w);
                  e.y = (e.y + d.delta.dy / canvas.height)
                      .clamp(0.0, 1 - e.h);
                })
            : null,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(child: child),
            if (selected) ...[
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: kPrimary, width: 2),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: -14,
                bottom: -14,
                child: GestureDetector(
                  onPanUpdate: (d) => setState(() {
                    e.w = (e.w + d.delta.dx / canvas.width).clamp(0.04, 1.0);
                    e.h = (e.h + d.delta.dy / canvas.height).clamp(0.03, 1.0);
                  }),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: const BoxDecoration(
                        color: kPrimary, shape: BoxShape.circle),
                    child: const Icon(Icons.open_in_full,
                        size: 15, color: Colors.white),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    final e = _selected;
    return Material(
      color: Colors.white,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(children: [
            _tool(Icons.text_fields, 'Text', _addText),
            _tool(Icons.crop_square, 'Shape', () => _shapeMenu()),
            _tool(Icons.image, 'Image', () => _addImage()),
            _tool(Icons.note_alt_outlined, 'Notes', _editNotes),
            _tool(Icons.palette_outlined, 'Theme', _themeMenu),
            _tool(Icons.slideshow_outlined, 'Transition', _transitionMenu),
            _tool(Icons.animation, 'Animation', _animationMenu),
            const VerticalDivider(width: 18),
            if (e != null) ...[
              _tool(Icons.edit, 'Edit', () {
                if (e.type == 'image') {
                  _addImage(replace: true);
                } else {
                  _editText(e);
                }
              }),
              _tool(e.bold ? Icons.format_bold : Icons.format_bold_outlined,
                  'Bold', () {
                _snapshot();
                setState(() => e.bold = !e.bold);
              }),
              _tool(Icons.text_decrease, 'Smaller', () {
                _snapshot();
                setState(
                    () => e.fontSize = math.max(8, e.fontSize - 4));
              }),
              _tool(Icons.text_increase, 'Bigger', () {
                _snapshot();
                setState(
                    () => e.fontSize = math.min(120, e.fontSize + 4));
              }),
              _tool(Icons.format_align_left, 'Align', () {
                _snapshot();
                setState(() => e.align = switch (e.align) {
                      TextAlign.left => TextAlign.center,
                      TextAlign.center => TextAlign.right,
                      _ => TextAlign.left,
                    });
              }),
              _tool(Icons.color_lens_outlined, 'Colour', () => _colorMenu(e)),
              _tool(Icons.copy, 'Copy', () {
                _snapshot();
                final c = e.copy()
                  ..id = _nextId
                  ..isNew = true
                  ..x = (e.x + 0.03).clamp(0.0, 0.95)
                  ..y = (e.y + 0.03).clamp(0.0, 0.95);
                setState(() {
                  _current.elements.add(c);
                  _selected = c;
                });
              }),
              _tool(Icons.flip_to_front, 'Front', () {
                _snapshot();
                setState(() {
                  _current.elements.remove(e);
                  _current.elements.add(e);
                });
              }),
              _tool(Icons.delete_outline, 'Delete', () {
                _snapshot();
                setState(() {
                  if (!e.isNew) _current.deletedIds.add(e.id);
                  _current.elements.remove(e);
                  _selected = null;
                });
              }),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _tool(IconData icon, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 22, color: kInk),
          Text(label, style: const TextStyle(fontSize: 10.5, color: kMuted)),
        ]),
      ),
    );
  }

  Future<void> _shapeMenu() async {
    final shape = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(children: [
          for (final s in [
            ('rect', 'Rectangle', Icons.crop_square),
            ('roundRect', 'Rounded', Icons.rounded_corner),
            ('ellipse', 'Circle', Icons.circle_outlined),
            ('triangle', 'Triangle', Icons.change_history),
            ('rightArrow', 'Arrow', Icons.arrow_forward),
            ('star5', 'Star', Icons.star_outline),
          ])
            ListTile(
              leading: Icon(s.$3),
              title: Text(s.$2),
              onTap: () => Navigator.pop(ctx, s.$1),
            ),
        ]),
      ),
    );
    if (shape != null) _addShape(shape);
  }

  Future<void> _colorMenu(SlideEl e) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Colour (shape fill / text)',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            const SizedBox(height: 14),
            Wrap(spacing: 12, runSpacing: 12, children: [
              for (final c in _palette)
                InkWell(
                  onTap: () {
                    _snapshot();
                    setState(() {
                      if (e.type == 'shape') {
                        e.fill = c;
                      } else {
                        e.textColor = c;
                      }
                    });
                    Navigator.pop(ctx);
                  },
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black26)),
                  ),
                ),
            ]),
          ]),
        ),
      ),
    );
  }

  Future<void> _themeMenu() async {
    final theme = await showModalBottomSheet<({String name, Color bg, Color accent})>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Theme — applies to all slides',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ),
          for (final t in _themes)
            ListTile(
              leading: Container(
                width: 46,
                height: 30,
                decoration: BoxDecoration(
                    color: t.bg,
                    border: Border.all(color: t.accent, width: 3),
                    borderRadius: BorderRadius.circular(6)),
              ),
              title: Text(t.name),
              onTap: () => Navigator.pop(ctx, t),
            ),
        ]),
      ),
    );
    if (theme == null) return;
    _snapshot();
    setState(() {
      for (final s in _deck!.slides) {
        s.bg = theme.bg;
        for (final e in s.elements) {
          if (e.type == 'shape') e.fill = theme.accent;
          if (theme.name == 'Dark' && e.type == 'text') {
            e.textColor = Colors.white;
          }
        }
      }
    });
  }

  Future<void> _transitionMenu() async {
    final v = await _choiceMenu('Slide transition', [
      'none', 'fade', 'push', 'wipe', 'split', 'zoom', 'dissolve'
    ], _current.transition);
    if (v == null) return;
    _snapshot();
    setState(() {
      for (final s in _deck!.slides) {
        s.transition = v;
      }
    });
  }

  Future<void> _animationMenu() async {
    final v = await _choiceMenu('Entrance animation (all slides)',
        ['none', 'fade', 'fly', 'zoom'], _current.animation);
    if (v == null) return;
    _snapshot();
    setState(() {
      for (final s in _deck!.slides) {
        s.animation = v;
      }
    });
  }

  Future<String?> _choiceMenu(
      String title, List<String> options, String current) {
    return showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(title,
                style:
                    const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ),
          for (final o in options)
            ListTile(
              leading: Icon(o == current
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off),
              title: Text(o == 'none'
                  ? 'None'
                  : '${o[0].toUpperCase()}${o.substring(1)}'),
              onTap: () => Navigator.pop(ctx, o),
            ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null || _deck == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.name)),
        body: Center(child: Text('Could not open editor.\n${_error ?? ''}')),
      );
    }
    final deck = _deck!;
    return Scaffold(
      backgroundColor: const Color(0xFF2D2440),
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          Text('Slide ${_slide + 1} / ${deck.slides.length} · tap item, drag to move, double-tap to edit',
              style: const TextStyle(fontSize: 11)),
        ]),
        actions: [
          IconButton(
              tooltip: 'Undo',
              icon: const Icon(Icons.undo),
              onPressed: _undo.isEmpty
                  ? null
                  : () {
                      _redo.add(deck.slides.map((s) => s.copy()).toList());
                      _restore(_undo.removeLast());
                    }),
          IconButton(
              tooltip: 'Redo',
              icon: const Icon(Icons.redo),
              onPressed: _redo.isEmpty
                  ? null
                  : () {
                      _undo.add(deck.slides.map((s) => s.copy()).toList());
                      _restore(_redo.removeLast());
                    }),
          IconButton(
              tooltip: 'Present',
              icon: const Icon(Icons.play_arrow),
              onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) =>
                            _PresentScreen(deck: deck, start: _slide)),
                  )),
          PopupMenuButton<String>(
            tooltip: 'Save / export',
            icon: _busy
                ? const SizedBox(
                    width: 20, height: 20, child: CircularProgressIndicator())
                : const Icon(Icons.save),
            onSelected: (v) => _save(pdf: v == 'pdf'),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pptx', child: Text('Save as PPTX')),
              PopupMenuItem(value: 'pdf', child: Text('Export as PDF')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: AspectRatio(
                aspectRatio: deck.aspect,
                child: LayoutBuilder(builder: (ctx, box) {
                  final canvas = Size(box.maxWidth, box.maxHeight);
                  return GestureDetector(
                    onTap: () => setState(() => _selected = null),
                    child: Container(
                      decoration: BoxDecoration(
                        color: _current.bg,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: const [
                          BoxShadow(color: Colors.black54, blurRadius: 18)
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Stack(children: [
                        for (final e in _current.elements)
                          _elementView(e, canvas),
                      ]),
                    ),
                  );
                }),
              ),
            ),
          ),
        ),
        // Slide strip + slide operations.
        Container(
          color: const Color(0xFF3A3157),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            IconButton(
                tooltip: 'Move slide left',
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => _slideOp('left')),
            Expanded(
              child: SizedBox(
                height: 52,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: deck.slides.length,
                  itemBuilder: (_, i) => InkWell(
                    onTap: () => setState(() {
                      _slide = i;
                      _selected = null;
                    }),
                    child: Container(
                      width: 76,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: deck.slides[i].bg,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                            color: i == _slide
                                ? const Color(0xFFFFD60A)
                                : Colors.white24,
                            width: i == _slide ? 3 : 1),
                      ),
                      alignment: Alignment.center,
                      child: Text('${i + 1}',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: deck.slides[i].bg.computeLuminance() > 0.5
                                  ? kInk
                                  : Colors.white)),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
                tooltip: 'Move slide right',
                icon: const Icon(Icons.arrow_forward, color: Colors.white),
                onPressed: () => _slideOp('right')),
            PopupMenuButton<String>(
              tooltip: 'Slide options',
              icon: const Icon(Icons.more_vert, color: Colors.white),
              onSelected: _slideOp,
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'add', child: Text('Add slide')),
                PopupMenuItem(value: 'duplicate', child: Text('Duplicate slide')),
                PopupMenuItem(value: 'delete', child: Text('Delete slide')),
              ],
            ),
          ]),
        ),
        _toolbar(),
      ]),
    );
  }
}

class _ShapePainter extends CustomPainter {
  final String shape;
  final Color color;
  const _ShapePainter(this.shape, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path();
    if (shape == 'triangle') {
      path
        ..moveTo(size.width / 2, 0)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    } else if (shape == 'rightArrow') {
      path
        ..moveTo(0, size.height * 0.3)
        ..lineTo(size.width * 0.6, size.height * 0.3)
        ..lineTo(size.width * 0.6, 0)
        ..lineTo(size.width, size.height / 2)
        ..lineTo(size.width * 0.6, size.height)
        ..lineTo(size.width * 0.6, size.height * 0.7)
        ..lineTo(0, size.height * 0.7)
        ..close();
    } else {
      for (var i = 0; i < 10; i++) {
        final r = i.isEven ? 0.5 : 0.22;
        final a = -math.pi / 2 + i * math.pi / 5;
        final p = Offset(size.width / 2 + math.cos(a) * r * size.width,
            size.height / 2 + math.sin(a) * r * size.height);
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_ShapePainter old) =>
      old.shape != shape || old.color != color;
}

extension on Color {
  int get r255 => (r * 255).round();
  int get g255 => (g * 255).round();
  int get b255 => (b * 255).round();
}

class _PresentScreen extends StatefulWidget {
  final Deck deck;
  final int start;
  const _PresentScreen({required this.deck, required this.start});
  @override
  State<_PresentScreen> createState() => _PresentScreenState();
}

class _PresentScreenState extends State<_PresentScreen> {
  late int _i = widget.start;
  bool _showNotes = false;

  @override
  Widget build(BuildContext context) {
    final slide = widget.deck.slides[_i];
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: () {
          if (_i < widget.deck.slides.length - 1) setState(() => _i++);
        },
        onHorizontalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < 0 &&
              _i < widget.deck.slides.length - 1) {
            setState(() => _i++);
          } else if ((d.primaryVelocity ?? 0) > 0 && _i > 0) {
            setState(() => _i--);
          }
        },
        child: Stack(children: [
          Center(
            child: AspectRatio(
              aspectRatio: widget.deck.aspect,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 450),
                transitionBuilder: (child, anim) =>
                    switch (slide.transition) {
                  'push' || 'wipe' => SlideTransition(
                      position: Tween(
                              begin: const Offset(1, 0), end: Offset.zero)
                          .animate(anim),
                      child: child),
                  'zoom' => ScaleTransition(scale: anim, child: child),
                  _ => FadeTransition(opacity: anim, child: child),
                },
                child: LayoutBuilder(
                  key: ValueKey(_i),
                  builder: (ctx, box) {
                    final canvas = Size(box.maxWidth, box.maxHeight);
                    return Container(
                      color: slide.bg,
                      clipBehavior: Clip.antiAlias,
                      child: Stack(children: [
                        for (var j = 0; j < slide.elements.length; j++)
                          _presentElement(slide.elements[j], canvas, j),
                      ]),
                    );
                  },
                ),
              ),
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: Row(children: [
              IconButton(
                  icon: const Icon(Icons.sticky_note_2_outlined,
                      color: Colors.white70),
                  tooltip: 'Speaker notes',
                  onPressed: () => setState(() => _showNotes = !_showNotes)),
              IconButton(
                  icon: const Icon(Icons.close, color: Colors.white70),
                  onPressed: () => Navigator.pop(context)),
            ]),
          ),
          Positioned(
            bottom: 10,
            left: 0,
            right: 0,
            child: Text('${_i + 1} / ${widget.deck.slides.length}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70)),
          ),
          if (_showNotes && slide.notes.trim().isNotEmpty)
            Positioned(
              left: 16,
              right: 16,
              bottom: 42,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(12)),
                child: Text(slide.notes,
                    style: const TextStyle(color: Colors.white)),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _presentElement(SlideEl e, Size canvas, int index) {
    final scale = canvas.width / 1280;
    final inner = e.type == 'image'
        ? (e.image == null
            ? const SizedBox.shrink()
            : Image.memory(e.image!, fit: BoxFit.contain))
        : Container(
            decoration: e.type == 'shape'
                ? ShapeDecoration(
                    color: e.fill,
                    shape: e.shape == 'ellipse'
                        ? const OvalBorder()
                        : const RoundedRectangleBorder())
                : null,
            padding: const EdgeInsets.all(4),
            child: Text(e.text,
                textAlign: e.align,
                style: TextStyle(
                    fontSize: math.max(8, e.fontSize * scale),
                    fontWeight: e.bold ? FontWeight.w800 : FontWeight.normal,
                    color: e.textColor,
                    height: 1.2,
                    fontFamilyFallback: kFontFallback)),
          );
    final positioned = Positioned(
      left: e.x * canvas.width,
      top: e.y * canvas.height,
      width: math.max(20, e.w * canvas.width),
      height: math.max(16, e.h * canvas.height),
      child: inner,
    );
    // Entrance animation (staggered) when the slide asks for one.
    final slide = widget.deck.slides[_i];
    if (slide.animation == 'none') return positioned;
    return Positioned(
      left: e.x * canvas.width,
      top: e.y * canvas.height,
      width: math.max(20, e.w * canvas.width),
      height: math.max(16, e.h * canvas.height),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: Duration(milliseconds: 450 + index * 140),
        curve: Curves.easeOut,
        builder: (_, t, child) => Opacity(
          opacity: t,
          child: Transform.translate(
            offset: slide.animation == 'fly'
                ? Offset((1 - t) * 60, 0)
                : Offset.zero,
            child: slide.animation == 'zoom'
                ? Transform.scale(scale: 0.7 + 0.3 * t, child: child)
                : child,
          ),
        ),
        child: inner,
      ),
    );
  }
}

// ---------------------------------------------------------------- DOCX editor

class DocPara {
  String text;
  bool heading;
  bool bold;
  Uint8List? image;
  bool isNew;
  DocPara(this.text,
      {this.heading = false, this.bold = false, this.image, this.isNew = false});
}

class DocxEditorScreen extends StatefulWidget {
  final Uint8List bytes;
  final String name;
  const DocxEditorScreen({super.key, required this.bytes, required this.name});
  @override
  State<DocxEditorScreen> createState() => _DocxEditorScreenState();
}

class _DocxEditorScreenState extends State<DocxEditorScreen> {
  Map<String, List<int>> _entries = {};
  List<DocPara> _paras = [];
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    try {
      _entries = _entriesOf(widget.bytes);
      final xml = _textOf(_entries, 'word/document.xml');
      if (xml == null) throw 'This does not look like a valid Word (.docx) file';
      final rels = _relsOf(_entries, 'word/_rels/document.xml.rels');
      final doc = XmlDocument.parse(xml);
      for (final p in doc.findAllElements('w:p')) {
        final style =
            p.findAllElements('w:pStyle').firstOrNull?.getAttribute('w:val');
        final text = p.findAllElements('w:t').map((t) => t.innerText).join();
        Uint8List? image;
        final embed =
            p.findAllElements('a:blip').firstOrNull?.getAttribute('r:embed');
        if (embed != null && rels[embed] != null) {
          final media = _resolve('word', rels[embed]!);
          final b = _entries[media];
          if (b != null) image = Uint8List.fromList(b);
        }
        if (text.trim().isEmpty && image == null) continue;
        _paras.add(DocPara(
          text,
          heading: style != null &&
              (style.startsWith('Heading') || style == 'Title'),
          bold: p.findAllElements('w:b').isNotEmpty,
          image: image,
        ));
      }
      if (_paras.isEmpty) _paras.add(DocPara(''));
    } catch (e) {
      _error = '$e';
    }
  }

  Uint8List _exportDocx() {
    final entries = {
      for (final e in _entries.entries) e.key: List<int>.from(e.value)
    };
    final doc = XmlDocument.parse(_textOf(entries, 'word/document.xml')!);
    final body = doc.findAllElements('w:body').first;
    final sectPr = body.getElement('w:sectPr')?.copy();
    body.children.clear();
    for (final para in _paras) {
      String? embedId;
      if (para.image != null) {
        final ext =
            (para.image!.length > 3 && para.image![0] == 0x89) ? 'png' : 'jpg';
        final media =
            'word/media/spdocs_${DateTime.now().microsecondsSinceEpoch}.$ext';
        entries[media] = para.image!;
        _ensureDefaultContentType(
            entries, ext, ext == 'png' ? 'image/png' : 'image/jpeg');
        embedId = _addRel(entries, 'word/_rels/document.xml.rels', _relImage,
            'media/${media.split('/').last}');
      }
      final style = para.heading
          ? '<w:pPr><w:pStyle w:val="Heading1"/></w:pPr>'
          : '';
      final runProps =
          '<w:rPr>${para.bold || para.heading ? '<w:b/>' : ''}'
          '<w:sz w:val="${para.heading ? 36 : 24}"/></w:rPr>';
      final drawing = embedId == null
          ? ''
          : '<w:r><w:drawing><wp:inline xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">'
              '<wp:extent cx="4572000" cy="2743200"/>'
              '<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
              '<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
              '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
              '<pic:nvPicPr><pic:cNvPr id="0" name="image"/><pic:cNvPicPr/></pic:nvPicPr>'
              '<pic:blipFill><a:blip r:embed="$embedId"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
              '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="4572000" cy="2743200"/></a:xfrm>'
              '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
              '</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
      final xml = '<w:p xmlns:w="urn:w" xmlns:r="urn:r">$style$drawing'
          '<w:r>$runProps<w:t xml:space="preserve">${_esc(para.text)}</w:t></w:r></w:p>';
      final el = XmlDocument.parse('<root>$xml</root>')
          .rootElement
          .childElements
          .first
          .copy();
      body.children.add(el);
    }
    if (sectPr != null) body.children.add(sectPr);
    entries['word/document.xml'] =
        utf8.encode('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n$doc');
    _entries = entries;
    return _zipBytes(entries);
  }

  Future<void> _save({required bool pdf}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final base = widget.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      if (pdf) {
        final doc = PdfDocument();
        doc.pageSettings.size = PdfPageSize.a4;
        doc.pageSettings.margins.all = 42;
        final fontBytes =
            (await rootBundle.load('assets/fonts/NotoSansDevanagari.ttf'))
                .buffer
                .asUint8List();
        var page = doc.pages.add();
        var y = 0.0;
        final size = page.getClientSize();
        for (final para in _paras) {
          if (para.image != null) {
            try {
              final bmp = PdfBitmap(para.image!);
              final w = math.min(size.width, bmp.width.toDouble());
              final h = math.min(320.0, w * bmp.height / bmp.width);
              if (y + h > size.height) {
                page = doc.pages.add();
                y = 0;
              }
              page.graphics.drawImage(bmp, Rect.fromLTWH(0, y, w, h));
              y += h + 12;
            } catch (_) {}
          }
          if (para.text.trim().isEmpty) continue;
          final font = PdfTrueTypeFont(fontBytes, para.heading ? 19 : 12.5,
              style: (para.bold || para.heading)
                  ? PdfFontStyle.bold
                  : PdfFontStyle.regular);
          final lines = (para.text.length / 88).ceil().clamp(1, 60);
          final need = lines * (para.heading ? 26.0 : 18.0) + 8;
          if (y + need > size.height) {
            page = doc.pages.add();
            y = 0;
          }
          page.graphics.drawString(para.text, font,
              brush: PdfSolidBrush(PdfColor(40, 36, 64)),
              bounds: Rect.fromLTWH(0, y, size.width, need),
              format: PdfStringFormat(wordWrap: PdfWordWrapType.word));
          y += need;
        }
        if (mounted) await savePdf(context, doc, base);
      } else {
        final bytes = _exportDocx();
        final dir = await getApplicationDocumentsDirectory();
        final file = File('${dir.path}/${safeName(base)}-edited.docx');
        await file.writeAsBytes(bytes, flush: true);
        if (mounted) await saveFileFlow(context, file);
      }
      if (mounted) {
        showActionFeedback(context, FeedbackKind.save, message: 'Saved');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editPara(int i) async {
    final ctrl = TextEditingController(text: _paras[i].text);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_paras[i].heading ? 'Edit heading' : 'Edit paragraph'),
        content: TextField(
            controller: ctrl, autofocus: true, maxLines: 8),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const Text('Done')),
        ],
      ),
    );
    if (result != null && mounted) {
      setState(() => _paras[i].text = result);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.name)),
        body: Center(child: Text('Could not open editor.\n$_error')),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          const Text('Tap a paragraph to edit',
              style: TextStyle(fontSize: 11)),
        ]),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Save / export',
            icon: _busy
                ? const SizedBox(
                    width: 20, height: 20, child: CircularProgressIndicator())
                : const Icon(Icons.save),
            onSelected: (v) => _save(pdf: v == 'pdf'),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'docx', child: Text('Save as DOCX')),
              PopupMenuItem(value: 'pdf', child: Text('Export as PDF')),
            ],
          ),
        ],
      ),
      body: PastelBackground(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 90),
          itemCount: _paras.length,
          itemBuilder: (_, i) {
            final p = _paras[i];
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                onTap: () => _editPara(i),
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (p.image != null) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.memory(p.image!,
                                fit: BoxFit.contain,
                                height: 220,
                                width: double.infinity),
                          ),
                          const SizedBox(height: 10),
                        ],
                        if (p.text.trim().isNotEmpty)
                          Text(p.text,
                              style: TextStyle(
                                  fontSize: p.heading ? 21 : 16,
                                  fontWeight: (p.heading || p.bold)
                                      ? FontWeight.w800
                                      : FontWeight.normal,
                                  color: kInk,
                                  height: 1.4,
                                  fontFamilyFallback: kFontFallback)),
                        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                          IconButton(
                            tooltip: 'Heading on/off',
                            icon: Icon(Icons.title,
                                color: p.heading ? kPrimary : kMuted),
                            onPressed: () =>
                                setState(() => p.heading = !p.heading),
                          ),
                          IconButton(
                            tooltip: 'Bold on/off',
                            icon: Icon(Icons.format_bold,
                                color: p.bold ? kPrimary : kMuted),
                            onPressed: () =>
                                setState(() => p.bold = !p.bold),
                          ),
                          IconButton(
                            tooltip: 'Add below',
                            icon: const Icon(Icons.add, color: kMuted),
                            onPressed: () => setState(() =>
                                _paras.insert(i + 1, DocPara('New paragraph'))),
                          ),
                          IconButton(
                            tooltip: 'Delete',
                            icon: const Icon(Icons.delete_outline,
                                color: Color(0xFFE63946)),
                            onPressed: _paras.length > 1
                                ? () => setState(() => _paras.removeAt(i))
                                : null,
                          ),
                        ]),
                      ]),
                ),
              ),
            );
          },
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final picked =
              await ImagePicker().pickImage(source: ImageSource.gallery);
          if (picked == null) return;
          final bytes = await picked.readAsBytes();
          setState(() => _paras.add(DocPara('', image: bytes)));
        },
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: const Text('Add image'),
      ),
    );
  }
}
