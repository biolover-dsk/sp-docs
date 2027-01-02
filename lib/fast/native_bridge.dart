import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

class PdfInput {
  const PdfInput({
    this.uri,
    this.path,
    required this.name,
    this.size = -1,
    this.mime,
  });

  factory PdfInput.fromMap(Map<Object?, Object?> m) => PdfInput(
        uri: m['uri'] as String?,
        path: m['path'] as String?,
        name: (m['name'] as String?) ?? 'Document.pdf',
        size: (m['size'] as num?)?.toInt() ?? -1,
        mime: m['mime'] as String?,
      );

  final String? uri;
  final String? path;
  final String name;
  final int size;
  final String? mime;

  bool get isPdf {
    final m = mime?.toLowerCase();
    return m == 'application/pdf' || name.toLowerCase().endsWith('.pdf');
  }
}

class Native {
  Native._();

  static const _channel = MethodChannel('sp_docs/native');
  static final _progress = <String, void Function(double)>{};
  static void Function(PdfInput)? _onOpen;
  static bool _listening = false;
  static int _job = 0;

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'open') {
        _onOpen?.call(PdfInput.fromMap(args));
      } else if (call.method == 'progress') {
        _progress[args['job']]?.call((args['value'] as num).toDouble());
      }
    });
  }

  static set onExternalOpen(void Function(PdfInput) handler) {
    _listen();
    _onOpen = handler;
  }

  static Future<PdfInput?> initialExternal() async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('getInitial');
    return m == null ? null : PdfInput.fromMap(m);
  }

  static Future<PdfInput?> pickPdf() async {
    final m = await _channel.invokeMapMethod<Object?, Object?>('pickPdf');
    return m == null ? null : PdfInput.fromMap(m);
  }

  /// Metadata only; never reads the document bytes.
  static Future<PdfInput?> describe(String uri) async {
    final m = await _channel
        .invokeMapMethod<Object?, Object?>('describe', {'uri': uri});
    return m == null ? null : PdfInput.fromMap(m);
  }

  static String newJob() => 'job${++_job}';

  static Future<void> cancel(String job) =>
      _channel.invokeMethod('cancel', {'job': job});

  static Future<bool> persist(String uri) async =>
      await _channel.invokeMethod<bool>('persist', {'uri': uri}) ?? false;

  /// Streams [uri] into app cache. Returns the file path.
  static Future<String> copyToCache(
    PdfInput input, {
    required String job,
    void Function(double)? onProgress,
  }) async {
    _listen();
    if (onProgress != null) _progress[job] = onProgress;
    try {
      return (await _channel.invokeMethod<String>('copyToCache', {
        'job': job,
        'uri': input.uri,
        'name': input.name,
      }))!;
    } finally {
      _progress.remove(job);
    }
  }

  /// System "Save to..." dialog. Returns false when the user cancels.
  static Future<bool> saveAs(String path, String name) async =>
      await _channel
          .invokeMethod<bool>('saveAs', {'path': path, 'name': name}) ??
      false;

  /// Returns null when the provider cannot give a seekable descriptor.
  static Future<FdSource?> openFd(String uri) async {
    try {
      final m = await _channel
          .invokeMapMethod<String, Object?>('openFd', {'uri': uri});
      if (m == null) return null;
      return FdSource(m['fd'] as int, (m['size'] as num).toInt());
    } on PlatformException {
      return null;
    }
  }
}

typedef _PreadC = IntPtr Function(Int32, Pointer<Uint8>, IntPtr, Int64);
typedef _Pread = int Function(int, Pointer<Uint8>, int, int);

final DynamicLibrary _libc = Platform.isAndroid
    ? DynamicLibrary.open('libc.so')
    : DynamicLibrary.process();
final _Pread _pread = _libc.lookupFunction<_PreadC, _Pread>('pread64');
final int Function(int) _close = _libc
    .lookupFunction<Int32 Function(Int32), int Function(int)>('close');

/// Owns a detached Android file descriptor. pread() has no shared seek
/// position, so reads are safe without locking.
class FdSource {
  FdSource(this.fd, this.size);

  static const _chunk = 64 * 1024;

  final int fd;
  final int size;
  bool _closed = false;

  int read(Uint8List buffer, int position, int length) {
    if (_closed || position < 0 || position >= size) return 0;
    final wanted = math.min(length, size - position);
    final scratch = malloc<Uint8>(_chunk);
    try {
      var done = 0;
      while (done < wanted) {
        final n = _pread(
            fd, scratch, math.min(_chunk, wanted - done), position + done);
        if (n <= 0) break;
        buffer.setRange(done, done + n, scratch.asTypedList(n));
        done += n;
      }
      return done;
    } finally {
      malloc.free(scratch);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _close(fd);
  }
}
