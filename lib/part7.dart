import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

import 'feedback.dart';
import 'part5.dart' show err, writeBytes;
import 'theme.dart';
import 'utils.dart';

String unescapeXml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String escapeXml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// .docx ke document.xml se text nikalo (basic).
String docxText(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  for (final f in zip.files) {
    if (f.name == 'word/document.xml') {
      final xml = utf8.decode(f.content as List<int>, allowMalformed: true);
      final paras = xml.split(RegExp(r'</w:p>'));
      final out = <String>[];
      for (final p in paras) {
        final texts = RegExp(r'<w:t[^>]*>([^<]*)</w:t>')
            .allMatches(p)
            .map((m) => unescapeXml(m.group(1)!))
            .join();
        out.add(texts);
      }
      return out.join('\n');
    }
  }
  throw 'This does not look like a valid Word (.docx) file';
}

/// .xlsx se text rows nikalo (basic: sharedStrings + sheet values).
String xlsxText(Uint8List bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  final shared = <String>[];
  String? sheetXml;
  for (final f in zip.files) {
    if (f.name == 'xl/sharedStrings.xml') {
      final xml = utf8.decode(f.content as List<int>, allowMalformed: true);
      for (final si in xml.split(RegExp(r'</si>'))) {
        shared.add(RegExp(r'<t[^>]*>([^<]*)</t>')
            .allMatches(si)
            .map((m) => unescapeXml(m.group(1)!))
            .join());
      }
    }
    if (f.name.startsWith('xl/worksheets/sheet') && f.name.endsWith('.xml')) {
      sheetXml ??= utf8.decode(f.content as List<int>, allowMalformed: true);
    }
  }
  if (sheetXml == null) {
    if (shared.isEmpty) throw 'This does not look like a valid Excel (.xlsx) file';
    return shared.join('\n');
  }
  final rows = <String>[];
  for (final row in sheetXml.split(RegExp(r'</row>'))) {
    final cells = <String>[];
    for (final c in RegExp(r'<c [^>]*?(?:t="(\w+)")?[^>]*>(.*?)</c>', dotAll: true)
        .allMatches(row)) {
      final type = c.group(1);
      final inner = c.group(2) ?? '';
      final v = RegExp(r'<v>([^<]*)</v>').firstMatch(inner)?.group(1);
      final inline =
          RegExp(r'<t[^>]*>([^<]*)</t>').allMatches(inner).map((m) => unescapeXml(m.group(1)!)).join();
      if (inline.isNotEmpty) {
        cells.add(inline);
      } else if (v != null) {
        if (type == 's') {
          final idx = int.tryParse(v);
          cells.add(idx != null && idx < shared.length ? shared[idx] : v);
        } else {
          cells.add(v);
        }
      }
    }
    if (cells.isNotEmpty) rows.add(cells.join('   |   '));
  }
  return rows.isEmpty ? shared.join('\n') : rows.join('\n');
}

PdfDocument textToDoc(String title, String text, {bool mono = false}) {
  final doc = PdfDocument();
  doc.pageSettings.size = PdfPageSize.a4;
  doc.pageSettings.margins.all = 42;
  var page = doc.pages.add();
  final size = page.getClientSize();
  var y = 0.0;
  page.graphics.drawString(
    title,
    PdfStandardFont(PdfFontFamily.helvetica, 18, style: PdfFontStyle.bold),
    brush: PdfSolidBrush(PdfColor(45, 36, 64)),
    bounds: Rect.fromLTWH(0, y, size.width, 26),
  );
  y += 38;
  const fontSize = 12.0;
  final font = PdfStandardFont(
      mono ? PdfFontFamily.courier : PdfFontFamily.helvetica, fontSize);
  final perLine = mono ? 72 : 88;
  for (final raw in text.split('\n')) {
    var line = raw;
    do {
      final chunk = line.length <= perLine ? line : line.substring(0, perLine);
      if (y + 17 > size.height) {
        page = doc.pages.add();
        y = 0;
      }
      if (chunk.isNotEmpty) {
        page.graphics.drawString(chunk, font,
            brush: PdfSolidBrush(PdfColor(40, 40, 50)),
            bounds: Rect.fromLTWH(0, y, size.width, 17));
      }
      y += 17;
      line = line.length <= perLine ? '' : line.substring(perLine);
    } while (line.isNotEmpty);
  }
  return doc;
}

/// Text se basic .docx banao.
Uint8List makeDocx(String text) {
  final paras = text.split('\n').map((line) {
    final t = escapeXml(line);
    return '<w:p><w:r><w:t xml:space="preserve">$t</w:t></w:r></w:p>';
  }).join();
  final documentXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body>$paras</w:body></w:document>';
  const contentTypes =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '</Types>';
  const rels =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
      '</Relationships>';
  final archive = Archive()
    ..addFile(ArchiveFile('[Content_Types].xml', contentTypes.length, utf8.encode(contentTypes)))
    ..addFile(ArchiveFile('_rels/.rels', rels.length, utf8.encode(rels)))
    ..addFile(ArchiveFile('word/document.xml', documentXml.length, utf8.encode(documentXml)));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

enum OfficeMode { wordToPdf, excelToPdf, pdfToWord }

class OfficeTool extends StatefulWidget {
  final OfficeMode mode;
  const OfficeTool({super.key, required this.mode});
  @override
  State<OfficeTool> createState() => _OfficeToolState();
}

class _OfficeToolState extends State<OfficeTool> {
  bool busy = false;
  String? fileName;

  String get title => switch (widget.mode) {
        OfficeMode.wordToPdf => 'Word to PDF',
        OfficeMode.excelToPdf => 'Excel to PDF',
        OfficeMode.pdfToWord => 'PDF to Word',
      };

  Future<void> run() async {
    final ext = switch (widget.mode) {
      OfficeMode.wordToPdf => ['docx'],
      OfficeMode.excelToPdf => ['xlsx'],
      OfficeMode.pdfToWord => ['pdf'],
    };
    final f = await openFile(
        acceptedTypeGroups: [XTypeGroup(label: title, extensions: ext)]);
    if (f == null) return;
    setState(() { busy = true; fileName = f.name; });
    try {
      final bytes = await f.readAsBytes();
      final base = f.name.replaceAll(RegExp(r'\.(docx|xlsx|pdf)$', caseSensitive: false), '');
      if (widget.mode == OfficeMode.pdfToWord) {
        final doc = PdfDocument(inputBytes: bytes);
        final text = PdfTextExtractor(doc).extractText();
        doc.dispose();
        final out = makeDocx(
            '$text\n\n— Made with SP Docs Pro by $watermarkText');
        final file = await writeBytes('$base.docx', out);
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.convert, message: 'Word file created');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (mounted) await saveFileFlow(context, file);
      } else {
        final text = widget.mode == OfficeMode.wordToPdf
            ? docxText(bytes)
            : xlsxText(bytes);
        if (text.trim().isEmpty) throw 'No text found in the file';
        final doc = textToDoc(base, text,
            mono: widget.mode == OfficeMode.excelToPdf);
        if (!mounted) return;
        showActionFeedback(context, FeedbackKind.convert, message: 'PDF created');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (mounted) await savePdf(context, doc, base);
      }
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) err(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: PastelBackground(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: ListTile(
                leading: Icon(
                    widget.mode == OfficeMode.excelToPdf
                        ? Icons.table_chart
                        : Icons.description,
                    color: widget.mode == OfficeMode.excelToPdf
                        ? Colors.green
                        : Colors.blue,
                    size: 34),
                title: Text(fileName ?? 'Pick a file for $title'),
                subtitle: Text(switch (widget.mode) {
                  OfficeMode.wordToPdf => 'Text from the .docx file becomes a PDF (basic — photo/table styling stays simple)',
                  OfficeMode.excelToPdf => 'Rows from the .xlsx become a PDF (basic)',
                  OfficeMode.pdfToWord => 'PDF text becomes a Word (.docx) file (basic)',
                }),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: busy ? null : run,
              icon: const Icon(Icons.swap_horiz),
              label: Text(busy ? 'Working…' : 'Pick a file & $title'),
            ),
          ]),
        ),
      );
}
