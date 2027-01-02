import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_tools/large_file.dart';
import 'package:pdf_tools/phone_save.dart';

void main() {
  group('large document threshold', () {
    test('64 MiB is the first large size', () {
      expect(isLargeDocumentSize(largeDocumentThresholdBytes - 1), isFalse);
      expect(isLargeDocumentSize(largeDocumentThresholdBytes), isTrue);
      expect(isLargeDocumentSize(111 * 1024 * 1024), isTrue);
      expect(isLargeDocumentSize(null), isFalse);
    });

    test('large PDF with a path is always file-backed', () {
      expect(
        documentOpenRoute(
          name: 'book.pdf',
          size: 120 * 1024 * 1024,
          mime: 'application/pdf',
          hasBytes: false,
          hasPath: true,
        ),
        DocumentOpenRoute.pdfFile,
      );
    });

    test('small PDF keeps the existing bytes route', () {
      expect(
        documentOpenRoute(
          name: 'notes.pdf',
          size: 2 * 1024 * 1024,
          hasBytes: true,
          hasPath: false,
        ),
        DocumentOpenRoute.pdfBytes,
      );
    });

    test('large office file is blocked instead of parsed in memory', () {
      expect(
        documentOpenRoute(
          name: 'deck.pptx',
          size: 120 * 1024 * 1024,
          hasBytes: false,
          hasPath: true,
        ),
        DocumentOpenRoute.largeOfficeBlocked,
      );
      expect(largeOfficeMessage('deck.pptx'), contains('very large'));
    });

    test('PDF can be detected from MIME or header without whole file', () {
      expect(
        isPdfDocument(name: 'download', mime: 'application/pdf'),
        isTrue,
      );
      expect(
        isPdfDocument(name: 'download', header: '%PDF-1.7'.codeUnits),
        isTrue,
      );
      expect(
        isPdfDocument(name: 'slides.pptx', header: [0x50, 0x4b, 3, 4]),
        isFalse,
      );
    });
  });

  group('native payload routing', () {
    test('large payload has path and no bytes', () {
      final doc = PickedDocument.fromMap({
        'name': 'big.pdf',
        'uri': 'content://example/big.pdf',
        'path': '/data/cache/large_docs/big.pdf',
        'size': 120 * 1024 * 1024,
        'mime': 'application/pdf',
      });
      expect(doc.isLarge, isTrue);
      expect(doc.hasPath, isTrue);
      expect(doc.bytes, isNull);
    });

    test('memory-safe message names the paused action', () {
      final message = memorySafeActionMessage(
        action: 'printing',
        large: true,
        locked: false,
      );
      expect(message, contains('large PDF'));
      expect(message, contains('printing is paused'));
      expect(message, contains('page jump'));
    });
  });

  group('password prompt state', () {
    test('first prompt is normal, later prompts are wrong-password', () {
      final state = PasswordPromptState();
      expect(state.nextPromptIsWrong, isFalse);
      state.recordEntered('wrong');
      expect(state.nextPromptIsWrong, isTrue);
      state.recordEntered('correct');
      expect(state.acceptedPassword, 'correct');
      expect(state.cancelled, isFalse);
    });

    test('cancel clears accepted password', () {
      final state = PasswordPromptState()..recordEntered('secret');
      state.recordCancelled();
      expect(state.cancelled, isTrue);
      expect(state.acceptedPassword, isNull);
    });
  });

  group('static crash-path guards', () {
    String read(String path) => File(path).readAsStringSync();

    test('Android VIEW path streams instead of readBytes', () {
      final native = read('native/MainActivity.kt');
      expect(native, contains('queryDocumentSize'));
      expect(native, contains('streamUriToCache'));
      expect(native, contains('ByteArray(64 * 1024)'));
      expect(native, isNot(contains('it.readBytes()')));
      // Both cold-start and warm Open With use the same safe reader.
      expect(native, contains('getInitialPdf'));
      expect(native, contains('onNewIntent'));
      expect('readPdfAsync'.allMatches(native).length,
          greaterThanOrEqualTo(4));
    });

    test('reader does not decrypt-copy locked PDFs on open', () {
      final reader = read('lib/reader.dart');
      expect(reader, isNot(contains('copyPages(doc, out')));
      expect(reader, contains('PdfDocument.openFile'));
      expect(reader, contains('passwordProvider'));
      expect(reader, contains('_guardMemorySafe'));
    });

    test('viewer and thumbnails are file-backed and password-aware', () {
      final viewer = read('lib/reader/smooth_viewer.dart');
      final thumbs = read('lib/reader/thumbnails.dart');
      expect(viewer, contains('PdfViewer.file'));
      expect(viewer, contains('useProgressiveLoading: true'));
      expect(viewer, contains('largePdfImageCacheBytes'));
      expect(thumbs, contains('PdfDocument.openFile'));
      expect(thumbs, contains('passwordProvider'));
      expect(thumbs, contains('largePdfThumbnailCacheBytes'));
    });

    test('Recent and Resume do not copy large bytes', () {
      final library = read('lib/part6.dart');
      final resume = read('lib/resume.dart');
      expect(library, contains('!isLargeDocumentSize(size)'));
      expect(resume, contains('rememberMetadata'));
      expect(resume, contains('isLargeDocumentSize(bytes.length)'));
    });
  });
}
