import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_tools/fast/native_bridge.dart';
import 'package:pdf_tools/smart_save.dart';

void main() {
  String read(String path) => File(path).readAsStringSync();

  group('v46 old slow paths deleted', () {
    test('unlock tool has no UI-thread copyPages or whole-file bytes', () {
      final password = read('lib/password.dart');
      expect(password, isNot(contains('copyPages(')));
      expect(password, isNot(contains('readAsBytes')));
      expect(password, contains('PdfJob.unlock'));
      expect(password, contains('Native.pickPdf'));
      final core = read('lib/fast/pdfium_core.dart');
      expect(core, contains('FPDF_SaveAsCopy'));
      expect(core, contains('PdfJobCancelled'));
    });

    test('external open is fd/custom and one-document', () {
      final reader = read('lib/reader.dart');
      final viewer = read('lib/reader/smooth_viewer.dart');
      final shell = read('lib/shell.dart');
      final native = read('native/MainActivity.kt');
      expect(reader, contains('PdfDocument.openCustom'));
      expect(reader, contains('Native.openFd'));
      expect(reader, isNot(contains('await probe.dispose()')));
      expect(viewer, contains('PdfDocumentRefDirect'));
      expect(shell, isNot(contains('Library.rememberExternal')));
      expect(native, contains('detachFd'));
      expect(native, contains('copyUriToCache'));
      expect(native, isNot(contains('readPdfAsync')));
      expect(native, isNot(contains('streamUriToCache')));
      expect(native, isNot(contains('it.readBytes()')));
    });

    test('save sheet does not parse or read before first frame', () {
      final smart = read('lib/smart_save.dart');
      final utils = read('lib/utils.dart');
      final reader = read('lib/reader.dart');
      expect(smart, contains('addPostFrameCallback'));
      expect(smart, contains('_ensurePrepared'));
      expect(smart, contains('_materializeCache'));
      expect(utils, contains('sourcePath: file.path'));
      final saveFlow = utils.substring(utils.indexOf('Future<void> saveFileFlow'));
      expect(saveFlow, isNot(contains('readAsBytes')));
      final saveCopy = reader.substring(
          reader.indexOf('Future<bool> _saveCopy()'),
          reader.indexOf('Future<void> _saveDialog()'));
      expect(saveCopy, contains('prepareBytes:'));
      expect(saveCopy, isNot(contains('final bytes = await _buildEditedBytes();\n      final suggested')));
    });

    test('external metadata payload parses without bytes', () {
      final input = PdfInput.fromMap({
        'uri': 'content://example/book.pdf',
        'name': 'book.pdf',
        'size': 120 * 1024 * 1024,
        'mime': 'application/pdf',
      });
      expect(input.isPdf, isTrue);
      expect(input.size, 120 * 1024 * 1024);
      expect(input.path, isNull);
    });
  });

  testWidgets('save sheet first frame before prepare completes',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    final completer = Completer<Uint8List>();
    var prepareCalls = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showSmartSaveSheet(
              context,
              prepareBytes: () {
                prepareCalls++;
                return completer.future;
              },
              knownPages: 10,
              sourceSize: 123456,
              defaultName: 'book-edited',
              originalPath: '/tmp/book.pdf',
              initialWatermark: false,
            ),
            child: const Text('Save'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Save & Share'), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(find.text('Original file'), findsOneWidget);
    expect(prepareCalls, 1);
    completer.complete(Uint8List.fromList([37, 80, 68, 70]));
    await tester.pump();
  });
}
