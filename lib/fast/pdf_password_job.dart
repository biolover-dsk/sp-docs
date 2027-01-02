import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'pdfium_core.dart';

export 'pdfium_core.dart' show PdfJobException;

class PdfJobCancelled implements Exception {
  const PdfJobCancelled();
  @override
  String toString() => 'Cancelled';
}


typedef JobProgress = void Function(String stage, double? fraction);

/// One running unlock or lock operation. Use once.
class PdfJob {
  PdfJob._();
  final Pointer<Int32> _cancel = calloc<Int32>();
  late final Future<File> result;

  static PdfJob unlock({
    required String inputPath,
    required String outName,
    required String password,
    String? watermark,
    required void Function(double, String) onProgress,
  }) {
    final job = PdfJob._();
    job.result = job._runUnlock(inputPath, outName, password, watermark,
        (stage, fraction) => onProgress(fraction ?? -1, stage));
    return job;
  }

  static PdfJob lock({
    required String inputPath,
    required String outName,
    required String password,
    String? watermark,
    required void Function(double, String) onProgress,
  }) {
    final job = PdfJob._();
    job.result = job._runLock(inputPath, outName, password, watermark,
        (stage, fraction) => onProgress(fraction ?? -1, stage));
    return job;
  }

  Future<File> _runUnlock(String input, String outName, String password,
      String? watermark, JobProgress onProgress) async {
    try {
      return File(await _unlock(
          input: input,
          outName: outName,
          password: password,
          watermark: watermark,
          onProgress: onProgress));
    } on PdfJobException catch (e) {
      if (e.code == 'cancelled') throw const PdfJobCancelled();
      rethrow;
    }
  }

  Future<File> _runLock(String input, String outName, String password,
      String? watermark, JobProgress onProgress) async {
    try {
      return File(await _lock(
          input: input,
          outName: outName,
          password: password,
          watermark: watermark,
          onProgress: onProgress));
    } on PdfJobException catch (e) {
      if (e.code == 'cancelled') throw const PdfJobCancelled();
      rethrow;
    }
  }
  Isolate? _lockIsolate;
  Completer<void>? _lockDone;
  bool _cancelled = false;
  bool _finished = false;

  void cancel() {
    if (_finished || _cancelled) return;
    _cancelled = true;
    _cancel.value = 1;
    _lockIsolate?.kill(priority: Isolate.immediate);
    final done = _lockDone;
    if (done != null && !done.isCompleted) {
      done.completeError(const PdfJobException('cancelled', 'Cancelled'));
    }
  }

  Future<String> _unlock({
    required String input,
    required String outName,
    required String password,
    required JobProgress onProgress,
    String? watermark,
  }) async {
    final output = await _outputPath(outName);
    try {
      await _pdfium(input, output, password, onProgress, watermark);
      return output;
    } finally {
      _release();
    }
  }

  Future<String> _lock({
    required String input,
    required String outName,
    required String password,
    required JobProgress onProgress,
    String? watermark,
  }) async {
    final output = await _outputPath(outName);
    final stamped = '$output.tmp';
    try {
      // PDFium stamps/saves file-backed first. Encryption then runs in
      // its own killable isolate for every size (no 40 MB hard stop);
      // very large files use more RAM in that stage but never freeze UI.
      await _pdfium(input, stamped, null, onProgress, watermark);
      _throwIfCancelled();
      onProgress('Encrypting', null);
      await _encrypt(stamped, output, password);
      _throwIfCancelled();
      onProgress('Done', 1);
      return output;
    } catch (_) {
      _delete(output);
      rethrow;
    } finally {
      _delete(stamped);
      _release();
    }
  }

  void _throwIfCancelled() {
    if (_cancelled) throw const PdfJobException('cancelled', 'Cancelled');
  }

  void _release() {
    _finished = true;
    calloc.free(_cancel);
  }

  Future<void> _pdfium(String input, String output, String? password,
      JobProgress onProgress, String? watermark) async {
    await pdfrxFlutterInitialize();
    // Makes sure pdfrx has initialised PDFium.
    final warmup = await PdfDocument.createNew(sourceName: 'sp-warmup');
    await warmup.dispose();
    _throwIfCancelled();

    // PDFium is not thread safe: pause pdfrx's worker while our isolate runs.
    await PdfrxEntryFunctions.instance
        .suspendPdfiumWorkerDuringAction(() async {
      final port = ReceivePort();
      final sub = port.listen((m) {
        final list = m as List<Object?>;
        onProgress(list[0] as String, list[1] as double);
      });
      try {
        await _spawnPdfium(port.sendPort, input, output, password,
            watermark, _cancel.address);
      } finally {
        await sub.cancel();
        port.close();
      }
    });
  }

  // Static so the isolate closure captures only sendable values.
  static Future<void> _spawnPdfium(
          SendPort send,
          String input,
          String output,
          String? password,
          String? watermark,
          int flagAddress) =>
      Isolate.run(() {
        runPdfiumJob(
          libraryPath: 'libpdfium.so',
          input: input,
          output: output,
          password: password,
          watermark: watermark,
          cancelFlag: Pointer<Int32>.fromAddress(flagAddress),
          onProgress: (s, f) => send.send(<Object>[s, f]),
        );
      });

  Future<void> _encrypt(String input, String output, String password) async {
    final port = ReceivePort();
    final done = _lockDone = Completer<void>();
    done.future.ignore();
    final sub = port.listen((m) {
      if (done.isCompleted) return;
      if (m == 'ok') {
        done.complete();
      } else if (m == null) {
        // onExit after a successful send is normal; ignore it.
        return;
      } else {
        done.completeError(const PdfJobException(
            'failed', 'Could not lock this PDF. It may be too large for available memory.'));
      }
    });
    try {
      _lockIsolate = await Isolate.spawn(
        _encryptEntry,
        <Object>[port.sendPort, input, output, password],
        onError: port.sendPort,
        onExit: port.sendPort,
      );
      if (_cancelled) _lockIsolate?.kill(priority: Isolate.immediate);
      await done.future;
    } finally {
      _lockIsolate = null;
      await sub.cancel();
      port.close();
    }
  }

  static Future<String> _outputPath(String tag) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/sp_out');
    await dir.create(recursive: true);
    for (final old in dir.listSync().whereType<File>()) {
      if (DateTime.now().difference(old.lastModifiedSync()).inHours > 24) {
        _delete(old.path);
      }
    }
    final safe = tag.replaceAll(RegExp(r'[^\w\- ]'), '-').trim();
    final runDir = Directory(
        '${dir.path}/run_${DateTime.now().millisecondsSinceEpoch}');
    await runDir.create(recursive: true);
    return '${runDir.path}/${safe.isEmpty ? 'document' : safe}.pdf';
  }

  static void _delete(String path) {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }
}

Future<void> _encryptEntry(List<Object> args) async {
  final send = args[0] as SendPort;
  final document =
      sf.PdfDocument(inputBytes: File(args[1] as String).readAsBytesSync());
  try {
    final security = document.security;
    security.algorithm = sf.PdfEncryptionAlgorithm.aesx256Bit;
    security.userPassword = args[3] as String;
    security.ownerPassword = args[3] as String;
    File(args[2] as String)
        .writeAsBytesSync(await document.save(), flush: true);
    send.send('ok');
  } finally {
    document.dispose();
  }
}
