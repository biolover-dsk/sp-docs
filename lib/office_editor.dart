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
import 'dart:ui' show instantiateImageCodec;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:xml/xml.dart';

import 'errors.dart';
import 'feedback.dart';
import 'permissions.dart';
import 'theme.dart';
import 'utils.dart';

// ---------------------------------------------------------------- model


class SlideRun {
  String text; double size; bool bold, italic, underline;
  Color color; String? font; double baseline;
  SlideRun(this.text,{this.size=18,this.bold=false,this.italic=false,this.underline=false,this.color=const Color(0xFF000000),this.font,this.baseline=0});
  SlideRun copy()=>SlideRun(text,size:size,bold:bold,italic:italic,underline:underline,color:color,font:font,baseline:baseline);
}
class SlidePara {
  List<SlideRun> runs; TextAlign align; int level; String bullet;
  double lineSpacing, spaceBefore, spaceAfter, indent;
  SlidePara(this.runs,{this.align=TextAlign.left,this.level=0,this.bullet='',this.lineSpacing=1,this.spaceBefore=0,this.spaceAfter=0,this.indent=0});
  SlidePara copy()=>SlidePara(runs.map((e)=>e.copy()).toList(),align:align,level:level,bullet:bullet,lineSpacing:lineSpacing,spaceBefore:spaceBefore,spaceAfter:spaceAfter,indent:indent);
  String get text=>runs.map((e)=>e.text).join();
}
class SlideCell {
  List<SlidePara> paras; Color? fill; double colSpan,rowSpan;
  SlideCell(this.paras,{this.fill,this.colSpan=1,this.rowSpan=1});
  SlideCell copy()=>SlideCell(paras.map((e)=>e.copy()).toList(),fill:fill,colSpan:colSpan,rowSpan:rowSpan);
}
class SlideEl {
  int id; String type; double x,y,w,h; String text; Uint8List? image; String? mediaPath;
  Color fill; Color textColor; String shape; double fontSize; bool bold; TextAlign align; bool isNew;
  List<SlidePara> paras; List<Color> gradient; List<double> gradientStops; bool hasFill;
  Color? lineColor; double lineWidth; double rotation; bool flipH,flipV; double opacity;
  double cropL,cropT,cropR,cropB; String anchor; double insetL,insetT,insetR,insetB;
  List<List<SlideCell>> table; List<double> colWidths,rowHeights; bool placeholder;
  SlideEl({required this.id,required this.type,required this.x,required this.y,required this.w,required this.h,
    this.text='',this.image,this.mediaPath,this.fill=const Color(0xFF5B8DEF),this.textColor=const Color(0xFF2D2440),
    this.shape='rect',this.fontSize=24,this.bold=false,this.align=TextAlign.left,this.isNew=false,
    List<SlidePara>? paras,this.gradient=const [],this.gradientStops=const [],this.hasFill=false,
    this.lineColor,this.lineWidth=0,this.rotation=0,this.flipH=false,this.flipV=false,this.opacity=1,
    this.cropL=0,this.cropT=0,this.cropR=0,this.cropB=0,this.anchor='t',
    this.insetL=9.14,this.insetT=4.57,this.insetR=9.14,this.insetB=4.57,
    this.table=const [],this.colWidths=const [],this.rowHeights=const [],this.placeholder=false}) : paras=paras??[];
  SlideEl copy()=>SlideEl(id:id,type:type,x:x,y:y,w:w,h:h,text:text,image:image,mediaPath:mediaPath,fill:fill,
    textColor:textColor,shape:shape,fontSize:fontSize,bold:bold,align:align,isNew:isNew,
    paras:paras.map((e)=>e.copy()).toList(),gradient:List.of(gradient),gradientStops:List.of(gradientStops),
    hasFill:hasFill,lineColor:lineColor,lineWidth:lineWidth,rotation:rotation,flipH:flipH,flipV:flipV,opacity:opacity,
    cropL:cropL,cropT:cropT,cropR:cropR,cropB:cropB,anchor:anchor,insetL:insetL,insetT:insetT,insetR:insetR,insetB:insetB,
    table:table.map((r)=>r.map((c)=>c.copy()).toList()).toList(),colWidths:List.of(colWidths),rowHeights:List.of(rowHeights),placeholder:placeholder);
}
class DeckSlide {
  List<SlideEl> elements; List<SlideEl> bgElements; Color bg; List<Color> bgGradient; Uint8List? bgImage;
  String notes; String transition; String animation; String? sourcePath; String? notesPath; bool cloneOfSource;
  final Set<int> deletedIds={};
  DeckSlide({required this.elements,List<SlideEl>? bgElements,this.bg=Colors.white,this.bgGradient=const [],this.bgImage,
    this.notes='',this.transition='none',this.animation='none',this.sourcePath,this.notesPath,this.cloneOfSource=false})
    : bgElements=bgElements??[];
  DeckSlide copy({bool clone=false})=>DeckSlide(elements:elements.map((e)=>e.copy()).toList(),
    bgElements:bgElements.map((e)=>e.copy()).toList(),bg:bg,bgGradient:List.of(bgGradient),bgImage:bgImage,
    notes:notes,transition:transition,animation:animation,sourcePath:sourcePath,
    notesPath:clone?null:notesPath,cloneOfSource:clone||cloneOfSource)..deletedIds.addAll(deletedIds);
}
class Deck {
  double widthEmu, heightEmu;
  List<DeckSlide> slides;
  Map<String, List<int>> entries; // original package, edited on export
  Deck(this.widthEmu, this.heightEmu, this.slides, this.entries);
  double get aspect => widthEmu / heightEmu;
  double get widthInches => widthEmu / 914400;
  double get heightInches => heightEmu / 914400;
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
// Exact-canvas parser: slide size from presentation.xml, every element at
// its EMU position, theme/layout/master inheritance for background,
// placeholder geometry, fonts and colours. No reflow anywhere.

class _Theme {
  final Map<String, Color> colors = {};
  final Map<String, String> clrMap = {};
  String majorFont = 'Calibri Light';
  String minorFont = 'Calibri';
}

class _Ctx {
  final Map<String, List<int>> entries;
  final double wEmu, hEmu;
  final _Theme theme = _Theme();
  _Ctx(this.entries, this.wEmu, this.hEmu);
}

XmlElement? _child(XmlElement? e, String name) => e?.getElement(name);
List<XmlElement> _children(XmlElement? e, String name) =>
    e?.findElements(name).toList() ?? const [];
double _num(String? v, double fallback) => double.tryParse(v ?? '') ?? fallback;

Color _transformColor(Color c, XmlElement el) {
  var r = c.r, g = c.g, b = c.b, a = c.a;
  for (final t in el.childElements) {
    final v = _num(t.getAttribute('val'), 100000) / 100000;
    switch (t.name.local) {
      case 'alpha': a = v.clamp(0, 1);
      case 'tint': r += (1 - r) * v; g += (1 - g) * v; b += (1 - b) * v;
      case 'shade': r *= v; g *= v; b *= v;
      case 'lumMod': r *= v; g *= v; b *= v;
      case 'lumOff':
        r += v; g += v; b += v;
      case 'satMod':
        final gray = 0.299 * r + 0.587 * g + 0.114 * b;
        r = gray + (r - gray) * v; g = gray + (g - gray) * v; b = gray + (b - gray) * v;
    }
  }
  return Color.from(alpha: a.clamp(0, 1), red: r.clamp(0, 1), green: g.clamp(0, 1), blue: b.clamp(0, 1));
}

Color? _colorOf(_Ctx ctx, XmlElement? parent) {
  if (parent == null) return null;
  for (final el in parent.childElements) {
    Color? base;
    switch (el.name.local) {
      case 'srgbClr': base = _colorFromHex(el.getAttribute('val'), Colors.black);
      case 'sysClr': base = _colorFromHex(el.getAttribute('lastClr'), Colors.black);
      case 'schemeClr':
        var key = el.getAttribute('val') ?? '';
        key = ctx.theme.clrMap[key] ?? key;
        base = ctx.theme.colors[key];
      case 'prstClr':
        base = const {'black': Colors.black, 'white': Colors.white, 'red': Colors.red,
          'blue': Colors.blue, 'green': Colors.green, 'yellow': Colors.yellow,
          'gray': Colors.grey, 'grey': Colors.grey}[el.getAttribute('val')];
    }
    if (base != null) return _transformColor(base, el);
  }
  return null;
}

({Color? color, List<Color> gradient, List<double> stops, Uint8List? image, bool none})
    _fillOf(_Ctx ctx, XmlElement? spPr, Map<String, String> rels, String folder) {
  const empty = (color: null, gradient: <Color>[], stops: <double>[], image: null, none: false);
  if (spPr == null) return empty;
  if (_child(spPr, 'a:noFill') != null) {
    return (color: null, gradient: const [], stops: const [], image: null, none: true);
  }
  final solid = _child(spPr, 'a:solidFill');
  if (solid != null) {
    return (color: _colorOf(ctx, solid), gradient: const [], stops: const [], image: null, none: false);
  }
  final grad = _child(spPr, 'a:gradFill');
  if (grad != null) {
    final colors = <Color>[]; final stops = <double>[];
    for (final gs in grad.findAllElements('a:gs')) {
      final c = _colorOf(ctx, gs);
      if (c != null) { colors.add(c); stops.add(_num(gs.getAttribute('pos'), 0) / 100000); }
    }
    if (colors.length == 1) colors.add(colors.first);
    return (color: colors.firstOrNull, gradient: colors, stops: stops, image: null, none: false);
  }
  final blip = _child(spPr, 'a:blipFill')?.findAllElements('a:blip').firstOrNull;
  final embed = blip?.getAttribute('r:embed');
  final target = embed == null ? null : rels[embed];
  final bytes = target == null ? null : ctx.entries[_resolve(folder, target)];
  if (bytes != null) {
    return (color: null, gradient: const [], stops: const [], image: Uint8List.fromList(bytes), none: false);
  }
  final patt = _child(spPr, 'a:pattFill');
  if (patt != null) {
    return (color: _colorOf(ctx, _child(patt, 'a:bgClr')) ?? _colorOf(ctx, _child(patt, 'a:fgClr')),
        gradient: const [], stops: const [], image: null, none: false);
  }
  return empty;
}

String _fontOf(_Ctx ctx, XmlElement? rPr, String? fallback) {
  var face = _child(rPr, 'a:latin')?.getAttribute('typeface') ??
      _child(rPr, 'a:ea')?.getAttribute('typeface') ??
      _child(rPr, 'a:cs')?.getAttribute('typeface') ??
      _child(rPr, 'a:sym')?.getAttribute('typeface');
  face ??= fallback;
  if (face == null || face.isEmpty) return ctx.theme.minorFont;
  if (face.startsWith('+mj')) return ctx.theme.majorFont;
  if (face.startsWith('+mn')) return ctx.theme.minorFont;
  return face;
}

/// Default run style from a defRPr / lstStyle level.
({double? size, bool? bold, bool? italic, Color? color, String? font}) _defStyle(
    _Ctx ctx, XmlElement? defRPr) {
  if (defRPr == null) return (size: null, bold: null, italic: null, color: null, font: null);
  final sz = double.tryParse(defRPr.getAttribute('sz') ?? '');
  return (
    size: sz == null ? null : sz / 100,
    bold: defRPr.getAttribute('b') == null ? null : defRPr.getAttribute('b') == '1',
    italic: defRPr.getAttribute('i') == null ? null : defRPr.getAttribute('i') == '1',
    color: _colorOf(ctx, _child(defRPr, 'a:solidFill')),
    font: _fontOf(ctx, defRPr, null),
  );
}

XmlElement? _levelStyle(XmlElement? lstStyle, int level) =>
    _child(lstStyle, 'a:lvl${level + 1}pPr');

List<SlidePara> _parasOf(_Ctx ctx, XmlElement? txBody,
    {XmlElement? inheritLst, double fontScale = 1}) {
  if (txBody == null) return [];
  final ownLst = _child(txBody, 'a:lstStyle');
  final out = <SlidePara>[];
  var autoNum = 0;
  for (final p in _children(txBody, 'a:p')) {
    final pPr = _child(p, 'a:pPr');
    final level = int.tryParse(pPr?.getAttribute('lvl') ?? '') ?? 0;
    final lvlPr = _levelStyle(ownLst, level) ?? _levelStyle(inheritLst, level);
    final align = switch (pPr?.getAttribute('algn') ?? lvlPr?.getAttribute('algn')) {
      'ctr' => TextAlign.center,
      'r' => TextAlign.right,
      'just' || 'dist' => TextAlign.justify,
      _ => TextAlign.left,
    };
    double spacing(String tag, double fallback) {
      final el = _child(pPr, tag) ?? _child(lvlPr, tag);
      final pts = _child(el, 'a:spcPts')?.getAttribute('val');
      if (pts != null) return _num(pts, 0) / 100;
      final pct = _child(el, 'a:spcPct')?.getAttribute('val');
      if (pct != null) return _num(pct, 0) / 1000;
      return fallback;
    }
    final lnPct = _child(_child(pPr, 'a:lnSpc') ?? _child(lvlPr, 'a:lnSpc'), 'a:spcPct')
        ?.getAttribute('val');
    final lnPts = _child(_child(pPr, 'a:lnSpc') ?? _child(lvlPr, 'a:lnSpc'), 'a:spcPts')
        ?.getAttribute('val');
    var bullet = '';
    final buNone = _child(pPr, 'a:buNone') ?? _child(lvlPr, 'a:buNone');
    final buChar = _child(pPr, 'a:buChar') ?? _child(lvlPr, 'a:buChar');
    final buAuto = _child(pPr, 'a:buAutoNum') ?? _child(lvlPr, 'a:buAutoNum');
    if (buNone == null && buChar != null) bullet = buChar.getAttribute('char') ?? '•';
    if (buNone == null && buAuto != null) bullet = '${++autoNum}.';
    final def = _defStyle(ctx, _child(pPr, 'a:defRPr') ?? _child(lvlPr, 'a:defRPr'));
    final runs = <SlideRun>[];
    for (final node in p.childElements) {
      if (node.name.local == 'br') {
        runs.add(SlideRun('\n', size: (def.size ?? 18) * fontScale));
        continue;
      }
      if (node.name.local != 'r' && node.name.local != 'fld') continue;
      final text = _child(node, 'a:t')?.innerText ?? '';
      if (text.isEmpty) continue;
      final rPr = _child(node, 'a:rPr');
      final sz = double.tryParse(rPr?.getAttribute('sz') ?? '');
      runs.add(SlideRun(
        text,
        size: (sz == null ? (def.size ?? 18) : sz / 100) * fontScale,
        bold: rPr?.getAttribute('b') == null ? (def.bold ?? false) : rPr!.getAttribute('b') == '1',
        italic: rPr?.getAttribute('i') == null ? (def.italic ?? false) : rPr!.getAttribute('i') == '1',
        underline: (rPr?.getAttribute('u') ?? 'none') != 'none',
        color: _colorOf(ctx, _child(rPr, 'a:solidFill')) ?? def.color ?? Colors.black,
        font: _fontOf(ctx, rPr, def.font),
        baseline: _num(rPr?.getAttribute('baseline'), 0) / 100000,
      ));
    }
    out.add(SlidePara(
      runs,
      align: align,
      level: level,
      bullet: bullet,
      lineSpacing: lnPct != null
          ? _num(lnPct, 100000) / 100000
          : (lnPts != null ? 1.0 : 1.0),
      spaceBefore: spacing('a:spcBef', 0),
      spaceAfter: spacing('a:spcAft', 0),
      indent: _num(pPr?.getAttribute('marL') ?? lvlPr?.getAttribute('marL'), 0) / 12700,
    ));
  }
  while (out.isNotEmpty && out.last.text.trim().isEmpty && out.length > 1) {
    out.removeLast();
  }
  return out;
}

class _Inherited {
  final Map<String, XmlElement> placeholders = {}; // type/idx -> sp
  final List<SlideEl> bgElements = [];
  XmlElement? bg;
  Map<String, String> bgRels = {};
  String bgFolder = 'ppt/slides';
  XmlElement? titleStyle, bodyStyle, otherStyle;
}

String _phKey(XmlElement sp) {
  final ph = sp.findAllElements('p:ph').firstOrNull;
  if (ph == null) return '';
  return '${ph.getAttribute('type') ?? 'body'}:${ph.getAttribute('idx') ?? ''}';
}

Deck parseDeck(Uint8List bytes, {bool keepEntries = true}) {
  final entries = _entriesOf(bytes);
  final presXml = _textOf(entries, 'ppt/presentation.xml');
  if (presXml == null) throw 'This does not look like a valid PowerPoint (.pptx) file';
  var widthEmu = 12192000.0, heightEmu = 6858000.0;
  final sz = RegExp(r'<p:sldSz[^>]*cx="(\d+)"[^>]*cy="(\d+)"').firstMatch(presXml);
  if (sz != null) {
    widthEmu = double.parse(sz.group(1)!);
    heightEmu = double.parse(sz.group(2)!);
  }
  final ctx = _Ctx(entries, widthEmu, heightEmu);
  final presRels = _relsOf(entries, 'ppt/_rels/presentation.xml.rels');
  var slidePaths = <String>[];
  final lst = RegExp(r'<p:sldIdLst>(.*?)</p:sldIdLst>', dotAll: true)
      .firstMatch(presXml)?.group(1);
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
      ..sort((a, b) => int.parse(RegExp(r'(\d+)').firstMatch(a.split('/').last)!.group(1)!)
          .compareTo(int.parse(RegExp(r'(\d+)').firstMatch(b.split('/').last)!.group(1)!)));
  }
  final slides = [for (final path in slidePaths) _parseSlide(ctx, path)];
  if (slides.isEmpty) slides.add(DeckSlide(elements: []));
  return Deck(widthEmu, heightEmu, slides, keepEntries ? entries : {});
}

void _loadTheme(_Ctx ctx, String? themePath, XmlElement? masterDoc) {
  final xml = themePath == null ? null : _textOf(ctx.entries, themePath);
  if (xml != null) {
    try {
      final doc = XmlDocument.parse(xml);
      final scheme = doc.findAllElements('a:clrScheme').firstOrNull;
      if (scheme != null) {
        for (final el in scheme.childElements) {
          final c = _colorOf(ctx, el);
          if (c != null) ctx.theme.colors[el.name.local] = c;
        }
      }
      final major = doc.findAllElements('a:majorFont').firstOrNull;
      final minor = doc.findAllElements('a:minorFont').firstOrNull;
      ctx.theme.majorFont =
          _child(major, 'a:latin')?.getAttribute('typeface') ?? ctx.theme.majorFont;
      ctx.theme.minorFont =
          _child(minor, 'a:latin')?.getAttribute('typeface') ?? ctx.theme.minorFont;
    } catch (_) {}
  }
  final clrMap = masterDoc?.findAllElements('p:clrMap').firstOrNull;
  if (clrMap != null) {
    for (final a in clrMap.attributes) {
      ctx.theme.clrMap[a.name.local] = a.value;
    }
  }
}

_Inherited _inherited(_Ctx ctx, Map<String, String> slideRels) {
  final inh = _Inherited();
  String? layoutPath, masterPath, themePath;
  for (final t in slideRels.values) {
    final r = _resolve('ppt/slides', t);
    if (r.startsWith('ppt/slideLayouts/')) layoutPath = r;
  }
  Map<String, String> layoutRels = {};
  if (layoutPath != null) {
    layoutRels = _relsOf(ctx.entries,
        'ppt/slideLayouts/_rels/${layoutPath.split('/').last}.rels');
    for (final t in layoutRels.values) {
      final r = _resolve('ppt/slideLayouts', t);
      if (r.startsWith('ppt/slideMasters/')) masterPath = r;
    }
  }
  Map<String, String> masterRels = {};
  XmlElement? masterDoc;
  if (masterPath != null) {
    masterRels = _relsOf(ctx.entries,
        'ppt/slideMasters/_rels/${masterPath.split('/').last}.rels');
    for (final t in masterRels.values) {
      final r = _resolve('ppt/slideMasters', t);
      if (r.startsWith('ppt/theme/')) themePath = r;
    }
    final mx = _textOf(ctx.entries, masterPath);
    if (mx != null) masterDoc = XmlDocument.parse(mx).rootElement;
  }
  if (themePath == null) {
    themePath = ctx.entries.keys
        .where((n) => n.startsWith('ppt/theme/') && n.endsWith('.xml'))
        .firstOrNull;
  }
  _loadTheme(ctx, themePath, masterDoc);

  void absorb(String? path, Map<String, String> rels, String folder,
      {required bool isMaster}) {
    if (path == null) return;
    final xml = _textOf(ctx.entries, path);
    if (xml == null) return;
    final doc = XmlDocument.parse(xml);
    final bg = doc.findAllElements('p:bg').firstOrNull;
    if (bg != null && inh.bg == null) {
      inh.bg = bg; inh.bgRels = rels; inh.bgFolder = folder;
    }
    if (isMaster) {
      final tx = doc.findAllElements('p:txStyles').firstOrNull;
      inh.titleStyle = _child(tx, 'p:titleStyle');
      inh.bodyStyle = _child(tx, 'p:bodyStyle');
      inh.otherStyle = _child(tx, 'p:otherStyle');
    }
    final tree = doc.findAllElements('p:spTree').firstOrNull;
    if (tree == null) return;
    for (final node in tree.childElements) {
      final key = _phKey(node);
      if (key.isNotEmpty) {
        inh.placeholders.putIfAbsent(key, () => node);
        inh.placeholders.putIfAbsent(key.split(':').first, () => node);
      } else {
        // Master/layout decoration (waves, logos, bars) sits behind slides.
        final els = <SlideEl>[];
        _collect(ctx, node, rels, folder, inh, els, const _Xform.identity());
        inh.bgElements.addAll(els);
      }
    }
  }

  // Layout first (closer), then master fills the gaps.
  absorb(layoutPath, layoutRels, 'ppt/slideLayouts', isMaster: false);
  final layoutBg = inh.bg, layoutBgRels = inh.bgRels, layoutBgFolder = inh.bgFolder;
  absorb(masterPath, masterRels, 'ppt/slideMasters', isMaster: true);
  if (layoutBg != null) {
    inh.bg = layoutBg; inh.bgRels = layoutBgRels; inh.bgFolder = layoutBgFolder;
  }
  return inh;
}

class _Xform {
  final double x, y, sx, sy;
  const _Xform(this.x, this.y, this.sx, this.sy);
  const _Xform.identity() : x = 0, y = 0, sx = 1, sy = 1;
}

DeckSlide _parseSlide(_Ctx ctx, String path) {
  final xmlText = _textOf(ctx.entries, path) ?? '';
  final doc = XmlDocument.parse(xmlText);
  final rels = _relsOf(ctx.entries, 'ppt/slides/_rels/${path.split('/').last}.rels');
  final inh = _inherited(ctx, rels);

  var bg = Colors.white;
  var bgGradient = <Color>[];
  Uint8List? bgImage;
  final bgEl = doc.findAllElements('p:bg').firstOrNull ?? inh.bg;
  if (bgEl != null) {
    final own = doc.findAllElements('p:bg').firstOrNull != null;
    final fill = _fillOf(ctx, _child(bgEl, 'p:bgPr') ?? bgEl,
        own ? rels : inh.bgRels, own ? 'ppt/slides' : inh.bgFolder);
    bg = fill.color ?? bg;
    bgGradient = fill.gradient;
    bgImage = fill.image;
  }
  var transition = 'none';
  final tr = doc.findAllElements('p:transition').firstOrNull;
  if (tr != null && tr.childElements.isNotEmpty) {
    transition = tr.childElements.first.name.local;
  }
  final elements = <SlideEl>[];
  final spTree = doc.findAllElements('p:spTree').firstOrNull;
  if (spTree != null) {
    for (final node in spTree.childElements) {
      _collect(ctx, node, rels, 'ppt/slides', inh, elements, const _Xform.identity());
    }
  }
  var notes = '';
  String? notesPath;
  for (final entry in rels.entries) {
    final target = _resolve('ppt/slides', entry.value);
    if (target.startsWith('ppt/notesSlides/')) {
      notesPath = target;
      final nXml = _textOf(ctx.entries, target);
      if (nXml != null) {
        final nDoc = XmlDocument.parse(nXml);
        final bodies = nDoc.findAllElements('p:txBody').toList();
        if (bodies.isNotEmpty) {
          notes = bodies.last
              .findAllElements('a:p')
              .map((p) => p.findAllElements('a:t').map((t) => t.innerText).join())
              .join('\n').trim();
        }
      }
    }
  }
  return DeckSlide(
    elements: elements,
    bgElements: inh.bgElements,
    bg: bg,
    bgGradient: bgGradient,
    bgImage: bgImage,
    notes: notes,
    transition: transition,
    sourcePath: path,
    notesPath: notesPath,
  );
}

void _collect(_Ctx ctx, XmlElement node, Map<String, String> rels, String folder,
    _Inherited inh, List<SlideEl> out, _Xform xf) {
  final local = node.name.local;
  if (local == 'grpSp') {
    final grpPr = _child(node, 'p:grpSpPr');
    final xfrm = _child(grpPr, 'a:xfrm');
    final off = _child(xfrm, 'a:off'), ext = _child(xfrm, 'a:ext');
    final choff = _child(xfrm, 'a:chOff'), chext = _child(xfrm, 'a:chExt');
    var childXf = xf;
    if (off != null && ext != null && choff != null && chext != null) {
      final gx = _num(off.getAttribute('x'), 0) / ctx.wEmu;
      final gy = _num(off.getAttribute('y'), 0) / ctx.hEmu;
      final gw = _num(ext.getAttribute('cx'), ctx.wEmu) / ctx.wEmu;
      final gh = _num(ext.getAttribute('cy'), ctx.hEmu) / ctx.hEmu;
      final cx = _num(choff.getAttribute('x'), 0) / ctx.wEmu;
      final cy = _num(choff.getAttribute('y'), 0) / ctx.hEmu;
      final cw = _num(chext.getAttribute('cx'), ctx.wEmu) / ctx.wEmu;
      final ch = _num(chext.getAttribute('cy'), ctx.hEmu) / ctx.hEmu;
      childXf = _Xform(
        xf.x + (gx - cx * (cw == 0 ? 1 : gw / cw)) * xf.sx,
        xf.y + (gy - cy * (ch == 0 ? 1 : gh / ch)) * xf.sy,
        xf.sx * (cw == 0 ? 1 : gw / cw),
        xf.sy * (ch == 0 ? 1 : gh / ch),
      );
    }
    for (final child in node.childElements) {
      _collect(ctx, child, rels, folder, inh, out, childXf);
    }
    return;
  }
  if (!['sp', 'pic', 'cxnSp', 'graphicFrame'].contains(local)) return;

  final phKey = _phKey(node);
  final inheritSp = phKey.isEmpty
      ? null
      : (inh.placeholders[phKey] ?? inh.placeholders[phKey.split(':').first]);
  final spPr = _child(node, 'p:spPr');
  XmlElement? xfrmOf(XmlElement? n) =>
      n?.findAllElements('a:xfrm').firstOrNull;
  final xfrm = xfrmOf(node) ?? xfrmOf(inheritSp);
  double frac(String tag, String attr, double total, double fallback) {
    final v = _child(xfrm, tag)?.getAttribute(attr);
    final n = v == null ? null : double.tryParse(v);
    return n == null ? fallback : n / total;
  }
  final rawX = frac('a:off', 'x', ctx.wEmu, 0.1);
  final rawY = frac('a:off', 'y', ctx.hEmu, 0.1);
  final rawW = frac('a:ext', 'cx', ctx.wEmu, 0.4);
  final rawH = frac('a:ext', 'cy', ctx.hEmu, 0.2);
  final x = xf.x + rawX * xf.sx, y = xf.y + rawY * xf.sy;
  final w = rawW * xf.sx, h = rawH * xf.sy;
  final rotation = _num(xfrm?.getAttribute('rot'), 0) / 60000;
  final flipH = xfrm?.getAttribute('flipH') == '1';
  final flipV = xfrm?.getAttribute('flipV') == '1';
  final cNvPr = node.findAllElements('p:cNvPr').firstOrNull;
  final id = int.tryParse(cNvPr?.getAttribute('id') ?? '') ?? out.length + 2;

  if (local == 'pic') {
    final blipFill = _child(node, 'p:blipFill');
    final embed = blipFill?.findAllElements('a:blip').firstOrNull?.getAttribute('r:embed');
    final target = embed == null ? null : rels[embed];
    final mediaPath = target == null ? null : _resolve(folder, target);
    final img = mediaPath == null ? null : ctx.entries[mediaPath];
    final srcRect = _child(blipFill, 'a:srcRect');
    double crop(String a) => (_num(srcRect?.getAttribute(a), 0) / 100000).clamp(0, 0.95);
    out.add(SlideEl(
      id: id, type: 'image', x: x, y: y, w: w, h: h,
      image: img == null ? null : Uint8List.fromList(img),
      mediaPath: mediaPath, rotation: rotation, flipH: flipH, flipV: flipV,
      cropL: crop('l'), cropT: crop('t'), cropR: crop('r'), cropB: crop('b'),
      placeholder: phKey.isNotEmpty,
    ));
    return;
  }

  final effectiveSpPr = spPr ?? _child(inheritSp, 'p:spPr');
  final fill = _fillOf(ctx, effectiveSpPr, rels, folder);
  final ln = _child(effectiveSpPr, 'a:ln');
  final lineColor = _colorOf(ctx, _child(ln, 'a:solidFill'));
  final lineWidth = _num(ln?.getAttribute('w'), 0) / 12700; // EMU -> pt
  final geom = effectiveSpPr?.findAllElements('a:prstGeom').firstOrNull?.getAttribute('prst') ??
      (local == 'cxnSp' ? 'line' : 'rect');

  final txBody = _child(node, 'p:txBody') ?? _child(node, 'a:txBody');
  final bodyPr = _child(txBody, 'a:bodyPr');
  final norm = _child(bodyPr, 'a:normAutofit');
  final fontScale = norm == null ? 1.0 : _num(norm.getAttribute('fontScale'), 100000) / 100000;
  final phType = phKey.split(':').first;
  final inheritLst = _child(_child(inheritSp, 'p:txBody'), 'a:lstStyle') ??
      (phType == 'title' || phType == 'ctrTitle'
          ? inh.titleStyle
          : (phKey.isNotEmpty ? inh.bodyStyle : inh.otherStyle));
  var paras = _parasOf(ctx, txBody, inheritLst: inheritLst, fontScale: fontScale);

  final table = <List<SlideCell>>[];
  final colWidths = <double>[];
  final rowHeights = <double>[];
  if (local == 'graphicFrame') {
    final tbl = node.findAllElements('a:tbl').firstOrNull;
    if (tbl != null) {
      for (final gc in tbl.findAllElements('a:gridCol')) {
        colWidths.add(_num(gc.getAttribute('w'), 0));
      }
      for (final tr in _children(tbl, 'a:tr')) {
        rowHeights.add(_num(tr.getAttribute('h'), 0));
        final row = <SlideCell>[];
        for (final tc in _children(tr, 'a:tc')) {
          final tcPr = _child(tc, 'a:tcPr');
          final cellFill = _fillOf(ctx, tcPr, rels, folder);
          row.add(SlideCell(
            _parasOf(ctx, _child(tc, 'a:txBody'), inheritLst: inh.otherStyle),
            fill: cellFill.color,
            colSpan: _num(tc.getAttribute('gridSpan'), 1),
            rowSpan: _num(tc.getAttribute('rowSpan'), 1),
          ));
        }
        table.add(row);
      }
      if (paras.isEmpty && table.isNotEmpty) {
        paras = [for (final r in table) SlidePara([SlideRun(r.map((c) => c.paras.map((p) => p.text).join(' ')).join('  '))])];
      }
    }
  }

  final text = paras.map((p) => p.text).join('\n').trimRight();
  final firstRun = paras.expand((p) => p.runs).firstOrNull;
  double inset(String attr, double fallback) =>
      bodyPr?.getAttribute(attr) == null ? fallback : _num(bodyPr!.getAttribute(attr), 0) / 12700;
  out.add(SlideEl(
    id: id,
    type: local == 'graphicFrame' && table.isNotEmpty
        ? 'table'
        : (fill.color != null || fill.gradient.isNotEmpty || fill.image != null
            ? 'shape'
            : 'text'),
    x: x, y: y, w: w, h: h,
    text: text,
    image: fill.image,
    fill: fill.color ?? const Color(0xFF5B8DEF),
    gradient: fill.gradient,
    gradientStops: fill.stops,
    hasFill: !fill.none && (fill.color != null || fill.gradient.isNotEmpty || fill.image != null),
    textColor: firstRun?.color ?? Colors.black,
    shape: geom,
    fontSize: firstRun?.size ?? 18,
    bold: firstRun?.bold ?? false,
    align: paras.firstOrNull?.align ?? TextAlign.left,
    paras: paras,
    lineColor: lineColor,
    lineWidth: lineWidth,
    rotation: rotation, flipH: flipH, flipV: flipV,
    anchor: bodyPr?.getAttribute('anchor') ?? 't',
    insetL: inset('lIns', 9.14), insetT: inset('tIns', 4.57),
    insetR: inset('rIns', 9.14), insetB: inset('bIns', 4.57),
    table: table, colWidths: colWidths, rowHeights: rowHeights,
    placeholder: phKey.isNotEmpty,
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

// ---------------------------------------------------------- exact renderer
// One slide = one fixed canvas at the deck's original aspect. Elements
// sit at their EMU fractions; font pt -> px through the real slide width
// in inches, so a 32pt title is 32pt at any screen size. No card, no
// reflow, no invented title/bullets.

double _ptScale(Deck deck, Size canvas) =>
    canvas.width / (deck.widthInches * 72);

Widget exactSlideElement(Deck deck, SlideEl e, Size canvas) {
  final pt = _ptScale(deck, canvas);
  Widget child;
  if (e.type == 'image') {
    child = e.image == null
        ? const SizedBox.shrink()
        : ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0, minHeight: 0,
              maxWidth: double.infinity, maxHeight: double.infinity,
              child: Transform.translate(
                offset: Offset(
                  -e.cropL / math.max(0.05, 1 - e.cropL - e.cropR) * e.w * canvas.width,
                  -e.cropT / math.max(0.05, 1 - e.cropT - e.cropB) * e.h * canvas.height,
                ),
                child: SizedBox(
                  width: e.w * canvas.width / math.max(0.05, 1 - e.cropL - e.cropR),
                  height: e.h * canvas.height / math.max(0.05, 1 - e.cropT - e.cropB),
                  child: Image.memory(e.image!, fit: BoxFit.fill, gaplessPlayback: true),
                ),
              ),
            ),
          );
  } else if (e.type == 'table' && e.table.isNotEmpty) {
    child = _tableView(e, pt);
  } else {
    child = Stack(fit: StackFit.expand, children: [
      if (e.hasFill || e.lineColor != null)
        CustomPaint(painter: _ExactShapePainter(e, pt)),
      if (e.image != null)
        Image.memory(e.image!, fit: BoxFit.fill, gaplessPlayback: true),
      Padding(
        padding: EdgeInsets.fromLTRB(
            e.insetL * pt, e.insetT * pt, e.insetR * pt, e.insetB * pt),
        child: Align(
          alignment: switch (e.anchor) {
            'ctr' => Alignment.center,
            'b' => Alignment.bottomCenter,
            _ => Alignment.topCenter,
          },
          child: _parasView(e, pt),
        ),
      ),
    ]);
  }
  if (e.opacity < 0.999) child = Opacity(opacity: e.opacity.clamp(0, 1), child: child);
  if (e.flipH || e.flipV) {
    child = Transform(
      alignment: Alignment.center,
      transform: Matrix4.diagonal3Values(e.flipH ? -1 : 1, e.flipV ? -1 : 1, 1),
      child: child,
    );
  }
  if (e.rotation != 0) {
    child = Transform.rotate(angle: e.rotation * math.pi / 180, child: child);
  }
  return child;
}

Widget _parasView(SlideEl e, double pt) {
  final paras = e.paras.isNotEmpty
      ? e.paras
      : [SlidePara([SlideRun(e.text, size: e.fontSize, bold: e.bold, color: e.textColor)], align: e.align)];
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final para in paras)
        Padding(
          padding: EdgeInsets.only(
            left: (para.indent + para.level * 18) * pt,
            top: para.spaceBefore * pt,
            bottom: para.spaceAfter * pt,
          ),
          child: RichText(
            textAlign: para.align,
            text: TextSpan(children: [
              if (para.bullet.isNotEmpty)
                TextSpan(
                  text: '${para.bullet} ',
                  style: _runStyle(
                      para.runs.firstOrNull ?? SlideRun('', size: 18), pt),
                ),
              for (final run in para.runs)
                TextSpan(text: run.text, style: _runStyle(run, pt)),
              if (para.runs.isEmpty)
                TextSpan(text: ' ', style: TextStyle(fontSize: 18 * pt)),
            ]),
          ),
        ),
    ],
  );
}

TextStyle _runStyle(SlideRun run, double pt) => TextStyle(
      fontSize: math.max(1, run.size * pt),
      fontWeight: run.bold ? FontWeight.w700 : FontWeight.normal,
      fontStyle: run.italic ? FontStyle.italic : FontStyle.normal,
      decoration: run.underline ? TextDecoration.underline : TextDecoration.none,
      color: run.color,
      fontFamily: run.font,
      fontFamilyFallback: kFontFallback,
      height: 1.0,
      letterSpacing: 0,
    );

Widget _tableView(SlideEl e, double pt) {
  final totalW = e.colWidths.fold<double>(0, (a, b) => a + b);
  final totalH = e.rowHeights.fold<double>(0, (a, b) => a + b);
  return LayoutBuilder(builder: (ctx, box) {
    var y = 0.0;
    final cells = <Widget>[];
    for (var r = 0; r < e.table.length; r++) {
      final rowH = totalH > 0 && r < e.rowHeights.length
          ? box.maxHeight * e.rowHeights[r] / totalH
          : box.maxHeight / e.table.length;
      var x = 0.0;
      for (var c = 0; c < e.table[r].length; c++) {
        final cell = e.table[r][c];
        final colW = totalW > 0 && c < e.colWidths.length
            ? box.maxWidth * e.colWidths[c] / totalW
            : box.maxWidth / e.table[r].length;
        cells.add(Positioned(
          left: x, top: y, width: colW * cell.colSpan, height: rowH * cell.rowSpan,
          child: Container(
            decoration: BoxDecoration(
              color: cell.fill,
              border: Border.all(color: const Color(0xFFB9C2D0), width: 0.7),
            ),
            padding: EdgeInsets.all(4 * pt),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final para in cell.paras)
                  RichText(
                    textAlign: para.align,
                    text: TextSpan(children: [
                      for (final run in para.runs)
                        TextSpan(text: run.text, style: _runStyle(run, pt)),
                    ]),
                  ),
              ],
            ),
          ),
        ));
        x += colW * cell.colSpan;
      }
      y += rowH;
    }
    return Stack(children: cells);
  });
}

class _ExactShapePainter extends CustomPainter {
  final SlideEl e;
  final double pt;
  const _ExactShapePainter(this.e, this.pt);
  @override
  void paint(Canvas canvas, Size size) {
    final path = _shapePath(e.shape, size);
    if (e.hasFill) {
      final paint = Paint();
      if (e.gradient.length >= 2) {
        paint.shader = LinearGradient(
          colors: e.gradient,
          stops: e.gradientStops.length == e.gradient.length ? e.gradientStops : null,
          begin: Alignment.topLeft, end: Alignment.bottomRight,
        ).createShader(Offset.zero & size);
      } else {
        paint.color = e.fill;
      }
      canvas.drawPath(path, paint);
    }
    if (e.lineColor != null && e.lineWidth > 0) {
      canvas.drawPath(path, Paint()
        ..style = PaintingStyle.stroke
        ..color = e.lineColor!
        ..strokeWidth = math.max(0.5, e.lineWidth * pt));
    }
  }
  @override
  bool shouldRepaint(_ExactShapePainter old) => old.e != e || old.pt != pt;
}

Path _shapePath(String shape, Size s) {
  final p = Path();
  final w = s.width, h = s.height;
  switch (shape) {
    case 'ellipse': p.addOval(Offset.zero & s);
    case 'roundRect':
      p.addRRect(RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(math.min(w, h) * 0.12)));
    case 'triangle':
      p..moveTo(w / 2, 0)..lineTo(w, h)..lineTo(0, h)..close();
    case 'rtTriangle':
      p..moveTo(0, 0)..lineTo(w, h)..lineTo(0, h)..close();
    case 'diamond':
      p..moveTo(w / 2, 0)..lineTo(w, h / 2)..lineTo(w / 2, h)..lineTo(0, h / 2)..close();
    case 'parallelogram':
      p..moveTo(w * 0.2, 0)..lineTo(w, 0)..lineTo(w * 0.8, h)..lineTo(0, h)..close();
    case 'trapezoid':
      p..moveTo(w * 0.2, 0)..lineTo(w * 0.8, 0)..lineTo(w, h)..lineTo(0, h)..close();
    case 'pentagon' || 'homePlate':
      p..moveTo(0, 0)..lineTo(w * 0.75, 0)..lineTo(w, h / 2)..lineTo(w * 0.75, h)..lineTo(0, h)..close();
    case 'hexagon':
      p..moveTo(w * 0.25, 0)..lineTo(w * 0.75, 0)..lineTo(w, h / 2)..lineTo(w * 0.75, h)..lineTo(w * 0.25, h)..lineTo(0, h / 2)..close();
    case 'chevron':
      p..moveTo(0, 0)..lineTo(w * 0.75, 0)..lineTo(w, h / 2)..lineTo(w * 0.75, h)..lineTo(0, h)..lineTo(w * 0.25, h / 2)..close();
    case 'rightArrow':
      p..moveTo(0, h * 0.3)..lineTo(w * 0.6, h * 0.3)..lineTo(w * 0.6, 0)..lineTo(w, h / 2)..lineTo(w * 0.6, h)..lineTo(w * 0.6, h * 0.7)..lineTo(0, h * 0.7)..close();
    case 'leftArrow':
      p..moveTo(w, h * 0.3)..lineTo(w * 0.4, h * 0.3)..lineTo(w * 0.4, 0)..lineTo(0, h / 2)..lineTo(w * 0.4, h)..lineTo(w * 0.4, h * 0.7)..lineTo(w, h * 0.7)..close();
    case 'upArrow':
      p..moveTo(w * 0.3, h)..lineTo(w * 0.3, h * 0.4)..lineTo(0, h * 0.4)..lineTo(w / 2, 0)..lineTo(w, h * 0.4)..lineTo(w * 0.7, h * 0.4)..lineTo(w * 0.7, h)..close();
    case 'downArrow':
      p..moveTo(w * 0.3, 0)..lineTo(w * 0.7, 0)..lineTo(w * 0.7, h * 0.6)..lineTo(w, h * 0.6)..lineTo(w / 2, h)..lineTo(0, h * 0.6)..lineTo(w * 0.3, h * 0.6)..close();
    case 'star5' || 'star4' || 'star6' || 'star8':
      final points = shape == 'star4' ? 4 : shape == 'star6' ? 6 : shape == 'star8' ? 8 : 5;
      for (var i = 0; i < points * 2; i++) {
        final r = i.isEven ? 0.5 : 0.22;
        final a = -math.pi / 2 + i * math.pi / points;
        final pt2 = Offset(w / 2 + math.cos(a) * r * w, h / 2 + math.sin(a) * r * h);
        i == 0 ? p.moveTo(pt2.dx, pt2.dy) : p.lineTo(pt2.dx, pt2.dy);
      }
      p.close();
    case 'line' || 'straightConnector1':
      p..moveTo(0, h / 2)..lineTo(w, h / 2);
    default:
      p.addRect(Offset.zero & s);
  }
  return p;
}

/// The whole slide at its original size/aspect — reader, editor and
/// present mode all render through this so they look identical.
class ExactSlideView extends StatelessWidget {
  final Deck deck;
  final DeckSlide slide;
  final Widget Function(SlideEl e, Size canvas, Widget child)? elementWrapper;
  const ExactSlideView({super.key, required this.deck, required this.slide, this.elementWrapper});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: deck.aspect,
      child: LayoutBuilder(builder: (ctx, box) {
        final canvas = Size(box.maxWidth, box.maxHeight);
        Widget positioned(SlideEl e, {bool wrap = false}) {
          final child = exactSlideElement(deck, e, canvas);
          return Positioned(
            left: e.x * canvas.width,
            top: e.y * canvas.height,
            width: math.max(0, e.w * canvas.width),
            height: math.max(0, e.h * canvas.height),
            child: wrap && elementWrapper != null
                ? elementWrapper!(e, canvas, child)
                : child,
          );
        }
        return Container(
          clipBehavior: Clip.hardEdge,
          decoration: BoxDecoration(
            color: slide.bg,
            gradient: slide.bgGradient.length >= 2
                ? LinearGradient(colors: slide.bgGradient,
                    begin: Alignment.topLeft, end: Alignment.bottomRight)
                : null,
          ),
          child: Stack(children: [
            if (slide.bgImage != null)
              Positioned.fill(
                  child: Image.memory(slide.bgImage!, fit: BoxFit.fill, gaplessPlayback: true)),
            for (final e in slide.bgElements) positioned(e),
            for (final e in slide.elements) positioned(e, wrap: true),
          ]),
        );
      }),
    );
  }
}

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
  SlideEl? _editing; // direct inline text edit (dialog nahi)
  TextEditingController? _editCtrl;
  final FocusNode _editFocus = FocusNode();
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
    _commitInlineEdit();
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
      for (final e in [...slide.bgElements, ...slide.elements]) {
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
          final size = e.fontSize * pageW / (deck.widthInches * 72);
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
    final picked = await pickImageWithPermission(context,
        source: ImageSource.gallery);
    if (picked == null) return;
    final bytes = await picked.readAsBytes();
    // Image form fix: photo ka asli aspect ratio rakho, slide par
    // kheench kar (stretch) form bigaadna nahi hai.
    var iw = 4.0, ih = 3.0;
    try {
      final codec = await instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      iw = frame.image.width.toDouble();
      ih = frame.image.height.toDouble();
      frame.image.dispose();
      codec.dispose();
    } catch (_) {}
    final aspect = _deck?.aspect ?? 16 / 9;
    var w = 0.55;
    var h = w * aspect * ih / iw;
    if (h > 0.72) { h = 0.72; w = h / (aspect * ih / iw); }
    _snapshot();
    setState(() {
      if (replace && _selected?.type == 'image') {
        final e = _selected!;
        e.image = bytes;
        e.mediaPath = null;
        e.isNew = false;
        e.cropL = e.cropT = e.cropR = e.cropB = 0;
        // Nayi photo ke form ke hisab se box height adjust karo.
        e.h = (e.w * aspect * ih / iw).clamp(0.05, 0.9);
        if (e.y + e.h > 1) e.y = math.max(0, 1 - e.h);
      } else {
        final e = SlideEl(
            id: _nextId, type: 'image',
            x: (1 - w) / 2, y: (1 - h) / 2, w: w, h: h,
            image: bytes, isNew: true);
        _current.elements.add(e);
        _selected = e;
      }
    });
  }

  /// Direct text edit: text par tap karte hi wahi slide par likho,
  /// alag dialog/form nahi khulta. Bahar tap / Done = save.
  void _editText(SlideEl e) {
    if (identical(_editing, e)) return;
    _commitInlineEdit();
    _snapshot();
    _editCtrl?.dispose();
    _editCtrl = TextEditingController(text: e.text);
    setState(() { _selected = e; _editing = e; });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editFocus.requestFocus();
    });
  }

  void _commitInlineEdit() {
    final e = _editing;
    if (e == null) return;
    final result = _editCtrl?.text ?? e.text;
    e.text = result;
    e.paras = [
      for (final line in result.split('\n'))
        SlidePara(
            [SlideRun(line, size: e.fontSize, bold: e.bold, color: e.textColor)],
            align: e.align)
    ];
    _editing = null;
    if (mounted) setState(() {});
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
    _commitInlineEdit();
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

  Widget _elementView(SlideEl e, Size canvas, Widget exactChild) {
    final selected = identical(e, _selected);
    if (identical(e, _editing)) {
      final pt = _ptScale(_deck!, canvas);
      return Material(
        color: Colors.white.withValues(alpha: 0.92),
        child: TextField(
          controller: _editCtrl,
          focusNode: _editFocus,
          maxLines: null,
          expands: true,
          textAlign: e.align,
          textAlignVertical: TextAlignVertical.top,
          style: TextStyle(
              fontSize: (e.fontSize * pt).clamp(10, 72),
              fontWeight: e.bold ? FontWeight.bold : FontWeight.normal,
              color: e.textColor,
              height: 1.15),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.all(6),
            border: OutlineInputBorder(
                borderSide: BorderSide(color: kPrimary, width: 2)),
            focusedBorder: OutlineInputBorder(
                borderSide: BorderSide(color: kPrimary, width: 2)),
          ),
          onTapOutside: (_) => _commitInlineEdit(),
          onSubmitted: (_) => _commitInlineEdit(),
        ),
      );
    }
    final child = exactChild;
    return GestureDetector(
        onTap: () {
          // Direct text: chuna hua text dobara tap = wahi edit shuru.
          if (selected && e.type != 'image') {
            _editText(e);
          } else {
            _commitInlineEdit();
            setState(() => _selected = e);
          }
        },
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
                setState(() { e.bold = !e.bold; for (final para in e.paras) { for (final run in para.runs) { run.bold = e.bold; } } });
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
                setState(() { e.align = switch (e.align) { TextAlign.left => TextAlign.center, TextAlign.center => TextAlign.right, _ => TextAlign.left }; for (final para in e.paras) { para.align = e.align; } });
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
                        e.fill = c; e.hasFill = true; e.gradient = const [];
                      } else {
                        e.textColor = c; for (final para in e.paras) { for (final run in para.runs) { run.color = c; } }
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
        s.bg = theme.bg; s.bgGradient = const []; s.bgImage = null;
        for (final e in s.elements) {
          if (e.type == 'shape') { e.fill = theme.accent; e.gradient = const []; }
          if (theme.name == 'Dark' && e.type == 'text') {
            e.textColor = Colors.white; for (final para in e.paras) { for (final run in para.runs) { run.color = Colors.white; } }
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
              child: GestureDetector(
                onTap: () => setState(() => _selected = null),
                child: ExactSlideView(
                  deck: deck,
                  slide: _current,
                  elementWrapper: _elementView,
                ),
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
                child: ExactSlideView(
                  key: ValueKey(_i),
                  deck: widget.deck,
                  slide: slide,
                  elementWrapper: (e, canvas, child) =>
                      _presentElement(e, canvas, slide.elements.indexOf(e), child),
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

  Widget _presentElement(SlideEl e, Size canvas, int index, Widget inner) {
    final slide = widget.deck.slides[_i];
    if (slide.animation == 'none') return inner;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 450 + index * 140),
      curve: Curves.easeOut,
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: slide.animation == 'fly' ? Offset((1 - t) * 60, 0) : Offset.zero,
          child: slide.animation == 'zoom'
              ? Transform.scale(scale: 0.7 + 0.3 * t, child: child)
              : child,
        ),
      ),
      child: inner,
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
          final picked = await pickImageWithPermission(context,
              source: ImageSource.gallery);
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
