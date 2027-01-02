// Pure dart:ffi PDFium job: remove security + stamp watermark + streamed save.
// Runs inside a background isolate. No Flutter imports.
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _Doc = Pointer<Void>;

final class _FileWrite extends Struct {
  @Int32()
  external int version;
  external Pointer<NativeFunction<_WriteC>> writeBlock;
}

typedef _WriteC = Int32 Function(Pointer<_FileWrite>, Pointer<Void>, UnsignedLong);

final class _Rect extends Struct {
  @Float()
  external double left;
  @Float()
  external double top;
  @Float()
  external double right;
  @Float()
  external double bottom;
}

class PdfJobException implements Exception {
  const PdfJobException(this.code, this.message);

  /// password | notProtected | alreadyProtected | cancelled | failed
  final String code;
  final String message;

  @override
  String toString() => message;
}

class _Pdfium {
  _Pdfium(DynamicLibrary l)
      : load = l.lookupFunction<_Doc Function(Pointer<Utf8>, Pointer<Utf8>),
            _Doc Function(Pointer<Utf8>, Pointer<Utf8>)>('FPDF_LoadDocument'),
        close = l.lookupFunction<Void Function(_Doc), void Function(_Doc)>(
            'FPDF_CloseDocument'),
        lastError = l.lookupFunction<UnsignedLong Function(), int Function()>(
            'FPDF_GetLastError'),
        securityRevision = l.lookupFunction<Int32 Function(_Doc),
            int Function(_Doc)>('FPDF_GetSecurityHandlerRevision'),
        pageCount = l.lookupFunction<Int32 Function(_Doc), int Function(_Doc)>(
            'FPDF_GetPageCount'),
        loadPage = l.lookupFunction<Pointer<Void> Function(_Doc, Int32),
            Pointer<Void> Function(_Doc, int)>('FPDF_LoadPage'),
        closePage = l.lookupFunction<Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('FPDF_ClosePage'),
        rotation = l.lookupFunction<Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)>('FPDFPage_GetRotation'),
        boundingBox = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<_Rect>),
            int Function(
                Pointer<Void>, Pointer<_Rect>)>('FPDF_GetPageBoundingBox'),
        loadFont = l.lookupFunction<
            Pointer<Void> Function(_Doc, Pointer<Utf8>),
            Pointer<Void> Function(
                _Doc, Pointer<Utf8>)>('FPDFText_LoadStandardFont'),
        closeFont = l.lookupFunction<Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('FPDFFont_Close'),
        newText = l.lookupFunction<
            Pointer<Void> Function(_Doc, Pointer<Void>, Float),
            Pointer<Void> Function(
                _Doc, Pointer<Void>, double)>('FPDFPageObj_CreateTextObj'),
        setText = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint16>),
            int Function(Pointer<Void>, Pointer<Uint16>)>('FPDFText_SetText'),
        fillColor = l.lookupFunction<
            Int32 Function(
                Pointer<Void>, Uint32, Uint32, Uint32, Uint32),
            int Function(
                Pointer<Void>, int, int, int, int)>('FPDFPageObj_SetFillColor'),
        bounds = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Float>, Pointer<Float>,
                Pointer<Float>, Pointer<Float>),
            int Function(Pointer<Void>, Pointer<Float>, Pointer<Float>,
                Pointer<Float>, Pointer<Float>)>('FPDFPageObj_GetBounds'),
        transform = l.lookupFunction<
            Void Function(Pointer<Void>, Double, Double, Double, Double,
                Double, Double),
            void Function(Pointer<Void>, double, double, double, double,
                double, double)>('FPDFPageObj_Transform'),
        insert = l.lookupFunction<
            Void Function(Pointer<Void>, Pointer<Void>),
            void Function(
                Pointer<Void>, Pointer<Void>)>('FPDFPage_InsertObject'),
        generate = l.lookupFunction<Int32 Function(Pointer<Void>),
            int Function(Pointer<Void>)>('FPDFPage_GenerateContent'),
        save = l.lookupFunction<
            Int32 Function(_Doc, Pointer<_FileWrite>, UnsignedLong),
            int Function(
                _Doc, Pointer<_FileWrite>, int)>('FPDF_SaveAsCopy');

  final _Doc Function(Pointer<Utf8>, Pointer<Utf8>) load;
  final void Function(_Doc) close;
  final int Function() lastError;
  final int Function(_Doc) securityRevision;
  final int Function(_Doc) pageCount;
  final Pointer<Void> Function(_Doc, int) loadPage;
  final void Function(Pointer<Void>) closePage;
  final int Function(Pointer<Void>) rotation;
  final int Function(Pointer<Void>, Pointer<_Rect>) boundingBox;
  final Pointer<Void> Function(_Doc, Pointer<Utf8>) loadFont;
  final void Function(Pointer<Void>) closeFont;
  final Pointer<Void> Function(_Doc, Pointer<Void>, double) newText;
  final int Function(Pointer<Void>, Pointer<Uint16>) setText;
  final int Function(Pointer<Void>, int, int, int, int) fillColor;
  final int Function(Pointer<Void>, Pointer<Float>, Pointer<Float>,
      Pointer<Float>, Pointer<Float>) bounds;
  final void Function(Pointer<Void>, double, double, double, double, double,
      double) transform;
  final void Function(Pointer<Void>, Pointer<Void>) insert;
  final int Function(Pointer<Void>) generate;
  final int Function(_Doc, Pointer<_FileWrite>, int) save;
}

/// [password] null = input must be unprotected (watermark only).
/// [cancelFlag] is native memory; a non-zero value aborts the job.
void runPdfiumJob({
  required String libraryPath,
  required String input,
  required String output,
  String? password,
  String? watermark,
  required Pointer<Int32> cancelFlag,
  required void Function(String stage, double fraction) onProgress,
}) {
  final api = _Pdfium(DynamicLibrary.open(libraryPath));
  final arena = Arena();
  _Doc doc = nullptr;

  void checkCancel() {
    if (cancelFlag.value != 0) {
      throw const PdfJobException('cancelled', 'Cancelled');
    }
  }

  try {
    onProgress('Checking password', 0);
    final pathPtr = input.toNativeUtf8(allocator: arena);
    final pwPtr = password == null
        ? nullptr.cast<Utf8>()
        : password.toNativeUtf8(allocator: arena);
    doc = api.load(pathPtr, pwPtr);
    if (doc == nullptr) {
      final error = api.lastError();
      if (error == 4) {
        throw password == null
            ? const PdfJobException(
                'alreadyProtected', 'This PDF is already password protected.')
            : const PdfJobException('password', 'Wrong password.');
      }
      throw PdfJobException('failed', 'Cannot open this PDF (error $error).');
    }
    if (password != null && api.securityRevision(doc) == -1) {
      throw const PdfJobException(
          'notProtected', 'This PDF is not password protected.');
    }
    checkCancel();

    if (watermark != null && watermark.isNotEmpty) {
      _stamp(api, arena, doc, watermark, checkCancel, onProgress);
    }

    // PDFium versions differ: 3 is the old NO_SECURITY value, 4 the new one.
    final flags = password == null ? const [2] : const [3, 4];
    for (final flag in flags) {
      _save(api, arena, doc, flag, input, output, cancelFlag, onProgress);
      checkCancel();
      if (password == null) break;
      final check = api.load(output.toNativeUtf8(allocator: arena), nullptr);
      if (check != nullptr) {
        final clean = api.securityRevision(check) == -1;
        api.close(check);
        if (clean) break;
      }
      if (flag == flags.last) {
        throw const PdfJobException(
            'failed', 'Could not remove the password from this PDF.');
      }
    }
    onProgress('Done', 1);
  } catch (_) {
    try {
      File(output).deleteSync();
    } catch (_) {}
    rethrow;
  } finally {
    if (doc != nullptr) api.close(doc);
    arena.releaseAll();
  }
}

void _stamp(
  _Pdfium api,
  Arena arena,
  _Doc doc,
  String text,
  void Function() checkCancel,
  void Function(String, double) onProgress,
) {
  final font = api.loadFont(doc, 'Helvetica'.toNativeUtf8(allocator: arena));
  if (font == nullptr) return;
  final units = text.codeUnits;
  final wide = arena<Uint16>(units.length + 1);
  wide.asTypedList(units.length + 1)
    ..setAll(0, units)
    ..[units.length] = 0;
  final rect = arena<_Rect>();
  final box = arena<Float>(4);
  final count = api.pageCount(doc);
  var lastPercent = -1;
  try {
    for (var i = 0; i < count; i++) {
      checkCancel();
      final page = api.loadPage(doc, i);
      if (page == nullptr) continue;
      try {
        if (api.boundingBox(page, rect) == 0) continue;
        final w = (rect.ref.right - rect.ref.left).abs();
        final h = (rect.ref.top - rect.ref.bottom).abs();
        final size = math.min(w, h) * 0.065;
        final obj = api.newText(doc, font, size);
        if (obj == nullptr) continue;
        api.setText(obj, wide);
        api.fillColor(obj, 128, 128, 128, 55);
        api.bounds(obj, box, box + 1, box + 2, box + 3);
        final tw = (box + 2).value - box.value;
        final th = (box + 3).value - (box + 1).value;
        // 45 degrees as seen on screen, also for rotated pages.
        final angle = (45 + 90 * api.rotation(page)) * math.pi / 180;
        final c = math.cos(angle), s = math.sin(angle);
        final cx = (rect.ref.left + rect.ref.right) / 2;
        final cy = (rect.ref.top + rect.ref.bottom) / 2;
        api.transform(obj, c, s, -s, c, cx - (c * tw / 2 - s * th / 2),
            cy - (s * tw / 2 + c * th / 2));
        api.insert(page, obj);
        api.generate(page);
      } finally {
        api.closePage(page);
      }
      final percent = (i + 1) * 100 ~/ count;
      if (percent != lastPercent) {
        lastPercent = percent;
        onProgress('Adding watermark', percent / 100);
      }
    }
  } finally {
    api.closeFont(font);
  }
}

void _save(
  _Pdfium api,
  Arena arena,
  _Doc doc,
  int flags,
  String input,
  String output,
  Pointer<Int32> cancelFlag,
  void Function(String, double) onProgress,
) {
  final estimate = math.max(1, File(input).lengthSync());
  final sink = File(output).openSync(mode: FileMode.write);
  final buffer = BytesBuilder(copy: true);
  var written = 0;
  var lastPercent = -1;
  Object? failure;

  void flush() {
    if (buffer.isNotEmpty) sink.writeFromSync(buffer.takeBytes());
  }

  final callback = NativeCallable<_WriteC>.isolateLocal(
    (Pointer<_FileWrite> self, Pointer<Void> data, int size) {
      if (cancelFlag.value != 0) return 0;
      try {
        buffer.add(data.cast<Uint8>().asTypedList(size));
        if (buffer.length >= 256 * 1024) flush();
        written += size;
        final percent = math.min(99, written * 100 ~/ estimate);
        if (percent != lastPercent) {
          lastPercent = percent;
          onProgress('Saving', percent / 100);
        }
        return 1;
      } catch (e) {
        failure = e;
        return 0;
      }
    },
    exceptionalReturn: 0,
  );
  try {
    final writer = arena<_FileWrite>();
    writer.ref.version = 1;
    writer.ref.writeBlock = callback.nativeFunction;
    onProgress('Saving', 0);
    final ok = api.save(doc, writer, flags);
    flush();
    if (cancelFlag.value != 0) {
      throw const PdfJobException('cancelled', 'Cancelled');
    }
    if (ok == 0 || failure != null) {
      throw PdfJobException(
          'failed', 'Could not save the file. ${failure ?? 'Check storage.'}');
    }
  } finally {
    callback.close();
    sink.closeSync();
  }
}

