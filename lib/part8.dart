import 'dart:io';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'errors.dart';
import 'feedback.dart';
import 'festival.dart';
import 'phone_save.dart';
import 'pin_lock.dart';
import 'settings.dart';
import 'smart_tts.dart';
import 'text_clean.dart';
import 'theme.dart';
import 'utils.dart';

// ---------------- Settings ----------------
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _wmController =
      TextEditingController(text: AppSettings.watermarkText.value);
  @override
  void dispose() { _wmController.dispose(); super.dispose(); }
  Future<void> _saveWatermarkText() async {
    await AppSettings.setWatermarkText(_wmController.text);
    _wmController.text = AppSettings.watermarkText.value;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Watermark: ${AppSettings.watermarkText.value}')));
      setState(() {});
    }
  }

  Future<void> _editWatermark() async {
    _wmController.text = AppSettings.watermarkText.value;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22)),
        title: const Row(children: [
          Icon(Icons.water_drop, color: kPrimary),
          SizedBox(width: 8),
          Text('Watermark text'),
        ]),
        content: TextField(
          controller: _wmController,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'SHUBHAM KUMAWAT',
            helperText: 'Save, home aur har output PDF me lagega.',
          ),
          onSubmitted: (_) => Navigator.pop(ctx, true),
        ),
        actions: [
          TextButton(
              onPressed: () {
                _wmController.text = AppSettings.defaultWatermarkText;
                Navigator.pop(ctx, true);
              },
              child: const Text('Reset')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save')),
        ],
      ),
    );
    if (ok == true) await _saveWatermarkText();
  }

  Widget _tile(String title, String subtitle, ValueNotifier<bool> v,
      void Function(bool) set, IconData icon) {
    return ValueListenableBuilder<bool>(
      valueListenable: v,
      builder: (_, on, __) => Card(
        child: SwitchListTile(
          secondary: Icon(icon, color: kPrimary),
          title: Text(title,
              style: const TextStyle(fontWeight: FontWeight.w700, color: kInk)),
          subtitle: Text(subtitle),
          value: on,
          onChanged: (x) {
            set(x);
            showActionFeedback(context, FeedbackKind.tap, big: false);
            setState(() {});
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ValueListenableBuilder<String>(
              valueListenable: AppSettings.watermarkText,
              builder: (_, wm, __) => _tile('Watermark', '$wm on every PDF',
                  AppSettings.watermarkOn, AppSettings.setWatermark,
                  Icons.water_drop),
            ),
            // Compact watermark row: pencil dabakar edit (bada khaali
            // section nahi).
            ValueListenableBuilder<String>(
              valueListenable: AppSettings.watermarkText,
              builder: (_, wm, __) => Card(
                child: ListTile(
                  leading: const Icon(Icons.water_drop, color: kPrimary),
                  title: const Text('Watermark text',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: kInk)),
                  subtitle: Text(wm, maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    tooltip: 'Edit watermark',
                    icon: const Icon(Icons.edit, size: 20, color: kPrimary),
                    onPressed: _editWatermark,
                  ),
                  onTap: _editWatermark,
                ),
              ),
            ),
            // Sound ka folder: tap karne par alag screen khulegi,
            // saari sound settings usi ke andar (yahan inline nahi).
            Card(
              child: ListTile(
                leading: const Icon(Icons.folder, color: kPrimary),
                title: const Text('Sound',
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: kInk)),
                subtitle: const Text(
                    'Har feature ka sound, volume, pitch, tone'),
                trailing: const Icon(Icons.chevron_right, color: kMuted),
                onTap: () {
                  showActionFeedback(context, FeedbackKind.folder,
                      big: false);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const SoundSettingsPage()),
                  );
                },
              ),
            ),
            const FestivalSettingsCard(),
            _tile('Animation', 'Small animation on every action',
                AppSettings.animationOn, AppSettings.setAnimation,
                Icons.auto_awesome),
            _tile('App lock', 'Open app with fingerprint / PIN',
                AppSettings.appLockOn, AppSettings.setAppLock,
                Icons.fingerprint),
            const SizedBox(height: 14),
            const StorageSection(),
            const SizedBox(height: 14),
            const Card(
              child: ListTile(
                leading: Icon(Icons.cloud_off, color: kPrimary),
                title: Text('Fully offline'),
                subtitle: Text(
                    'All tools work without internet. OCR/TTS language data may download once.'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 22),
              child: Center(
                // App footer permanent fixed; editable watermark sirf
                // PDF ke andar / save hone wali file par lagta hai.
                child: Text('SP Docs Pro · SHUBHAM KUMAWAT',
                  style: const TextStyle(
                      color: kMuted,
                      letterSpacing: 2,
                      fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}


// ---------------- Storage section (Settings) ----------------
class _SavedFile {
  final File file;
  final int size;
  final String where;
  const _SavedFile(this.file, this.size, this.where);
  String get name => file.path.split('/').last;
}

class StorageSection extends StatefulWidget {
  const StorageSection({super.key});
  @override
  State<StorageSection> createState() => _StorageSectionState();
}

class _StorageSectionState extends State<StorageSection> {
  bool _loading = true;
  int _appSize = 0; // installed APK size
  int _dataSize = 0; // app documents (saved files, private, resume)
  int _cacheSize = 0;
  List<_SavedFile> _files = [];

  String _fmt(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) {
      return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  Future<int> _dirSize(Directory dir) async {
    var total = 0;
    try {
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        // Private Folder yahan kabhi nahi dikhega / delete nahi hoga.
        if (e.path.contains('/private/')) continue;
        if (e is File) {
          try {
            total += await e.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    var appSize = 0;
    try {
      appSize = await const MethodChannel('pdf_tools_shubh/gallery')
              .invokeMethod<int>('appSize') ??
          0;
    } catch (_) {}
    final docs = await getApplicationDocumentsDirectory();
    final cache = await getTemporaryDirectory();
    final data = await _dirSize(docs);
    final cacheSize = await _dirSize(cache);
    final files = <_SavedFile>[];
    for (final (sub, label) in [
      ('library', 'App Library'),
      // Private Folder excluded: wahan ki PDF Storage se delete nahi hogi.
      ('resume', 'Resume copy'),
      ('', 'App files'),
    ]) {
      final dir = sub.isEmpty ? docs : Directory('${docs.path}/$sub');
      try {
        await for (final e in dir.list()) {
          if (e is File && !e.path.endsWith('.json')) {
            files.add(_SavedFile(e, await e.length(), label));
          }
        }
      } catch (_) {}
    }
    files.sort((a, b) => b.size.compareTo(a.size));
    if (!mounted) return;
    setState(() {
      _appSize = appSize;
      _dataSize = data;
      _cacheSize = cacheSize;
      _files = files;
      _loading = false;
    });
  }

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(
                minimumSize: const Size(100, 48),
                backgroundColor: const Color(0xFFE63946)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _clearCache() async {
    if (!await _confirm('Clear cache?',
        'Temporary files (${_fmt(_cacheSize)}) will be deleted. Your saved files stay safe.')) {
      return;
    }
    try {
      final cache = await getTemporaryDirectory();
      await for (final e in cache.list()) {
        try {
          await e.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
    if (mounted) {
      showActionFeedback(context, FeedbackKind.delete,
          message: 'Cache cleared');
    }
    _refresh();
  }

  Future<void> _deleteFile(_SavedFile f) async {
    if (!await _confirm(
        'Delete file?', '${f.name} (${_fmt(f.size)}) will be deleted.')) {
      return;
    }
    try {
      await f.file.delete();
    } catch (_) {}
    if (mounted) {
      showActionFeedback(context, FeedbackKind.delete,
          message: 'File deleted', big: false);
    }
    _refresh();
  }

  Future<void> _deleteAllSaved() async {
    if (!await _confirm('Delete all saved files?',
        'All ${_files.length} saved files (${_fmt(_files.fold(0, (a, f) => a + f.size))}) inside SP Docs Pro will be deleted. Files in Downloads/Gallery stay safe.')) {
      return;
    }
    for (final f in _files) {
      try {
        await f.file.delete();
      } catch (_) {}
    }
    if (mounted) {
      showActionFeedback(context, FeedbackKind.delete,
          message: 'Saved files deleted');
    }
    _refresh();
  }

  Widget _row(IconData icon, String label, int size) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Icon(icon, size: 20, color: kPrimary),
          const SizedBox(width: 10),
          Expanded(child: Text(label)),
          Text(_fmt(size),
              style: const TextStyle(fontWeight: FontWeight.w800, color: kInk)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final total = _appSize + _dataSize + _cacheSize;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.storage, color: kPrimary),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Storage',
                  style: TextStyle(
                      fontWeight: FontWeight.w800, color: kInk, fontSize: 16)),
            ),
            IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh),
                onPressed: _loading ? null : _refresh),
          ]),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(18),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            _row(Icons.apps, 'App size', _appSize),
            _row(Icons.folder, 'Saved files & app data', _dataSize),
            _row(Icons.cached, 'Cache', _cacheSize),
            const Divider(),
            _row(Icons.pie_chart, 'Total space used', total),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _cacheSize == 0 ? null : _clearCache,
                  icon: const Icon(Icons.cleaning_services),
                  label: const Text('Clear cache'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _files.isEmpty ? null : _deleteAllSaved,
                  icon: const Icon(Icons.delete_sweep),
                  label: const Text('Delete saved'),
                ),
              ),
            ]),
            const SizedBox(height: 14),
            const Text('Saved files',
                style: TextStyle(fontWeight: FontWeight.w800, color: kInk)),
            if (_files.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('No saved files inside the app yet.',
                    style: TextStyle(color: kMuted)),
              )
            else
              for (final f in _files)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                      f.name.toLowerCase().endsWith('.pdf')
                          ? Icons.picture_as_pdf
                          : Icons.insert_drive_file,
                      color: const Color(0xFFE63946)),
                  title: Text(f.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${f.where} · ${_fmt(f.size)}'),
                  trailing: IconButton(
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline,
                        color: Color(0xFFE63946)),
                    onPressed: () => _deleteFile(f),
                  ),
                ),
          ],
        ]),
      ),
    );
  }
}

// ---------------- App lock gate ----------------
class LockGate extends StatefulWidget {
  final Widget child;
  const LockGate({super.key, required this.child});
  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  bool _unlocked = false;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    await AppSettings.load();
    if (!AppSettings.appLockOn.value) {
      if (mounted) setState(() { _unlocked = true; _checking = false; });
      return;
    }
    await _unlock();
  }

  Future<void> _unlock() async {
    try {
      final auth = LocalAuthentication();
      final ok = await auth.authenticate(
        localizedReason: 'Use fingerprint / PIN to open SP Docs Pro',
        options: const AuthenticationOptions(stickyAuth: true),
      );
      if (mounted) {
        setState(() { _unlocked = ok; _checking = false; });
        if (ok) showActionFeedback(context, FeedbackKind.unlock);
      }
    } catch (e) {
      // Phone me lock hi nahi hai to app band nahi karna chahiye.
      if (mounted) setState(() { _unlocked = true; _checking = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_unlocked) return widget.child;
    return Scaffold(
      body: PastelBackground(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock, size: 72, color: kPrimary),
              const SizedBox(height: 14),
              Text('App is locked',
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w800, color: kInk)),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _unlock,
                icon: const Icon(Icons.fingerprint),
                label: Text('Unlock with fingerprint / PIN'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- Batch ----------------
enum BatchJob { watermark, compress, lock, rotate, pageNumbers }

class BatchTool extends StatefulWidget {
  const BatchTool({super.key});
  @override
  State<BatchTool> createState() => _BatchToolState();
}

class _BatchToolState extends State<BatchTool> {
  final List<XFile> files = [];
  BatchJob job = BatchJob.watermark;
  final _pass = TextEditingController();
  bool busy = false;

  String _jobName(BatchJob j) => switch (j) {
        BatchJob.watermark => 'Watermark',
        BatchJob.compress => 'Compress',
        BatchJob.lock => 'Lock (password)',
        BatchJob.rotate => 'Rotate 90°',
        BatchJob.pageNumbers => 'Page numbers',
      };

  Future<void> _pick() async {
    const group = XTypeGroup(label: 'PDF', extensions: ['pdf']);
    final picked = await openFiles(acceptedTypeGroups: [group]);
    if (picked.isEmpty) return;
    setState(() => files.addAll(picked));
    showActionFeedback(context, FeedbackKind.add,
        message: '${picked.length} file(s) added');
  }

  Future<void> _run() async {
    if (files.isEmpty) {
      await showError(context, 'empty selection');
      return;
    }
    if (job == BatchJob.lock && _pass.text.isEmpty) {
      await showError(context, 'password empty');
      return;
    }
    setState(() => busy = true);
    final progress = ProgressBox()..show(context, 'Batch is running…');
    final done = <XFile>[];
    final failed = <String>[];
    try {
      for (int i = 0; i < files.length; i++) {
        progress.update(
            '${i + 1} / ${files.length} · ${files[i].name}',
            (i + 1) / files.length);
        await Future<void>.delayed(Duration.zero);
        try {
          final bytes = await files[i].readAsBytes();
          final src = PdfDocument(inputBytes: bytes);
          final out = PdfDocument();
          copyPages(src, out, List.generate(src.pages.count, (e) => e));
          final count = src.pages.count;
          src.dispose();
          if (job == BatchJob.rotate) {
            for (int p = 0; p < out.pages.count; p++) {
              out.pages[p].rotation = PdfPageRotateAngle.rotateAngle90;
            }
          }
          if (job == BatchJob.pageNumbers) {
            for (int p = 0; p < out.pages.count; p++) {
              final page = out.pages[p];
              final size = page.getClientSize();
              page.graphics.drawString(
                '${p + 1} / $count',
                PdfStandardFont(PdfFontFamily.helvetica, 12),
                brush: PdfSolidBrush(PdfColor(90, 90, 90)),
                bounds: Rect.fromLTWH(0, size.height - 28, size.width, 20),
                format: PdfStringFormat(alignment: PdfTextAlignment.center),
              );
            }
          }
          if (job == BatchJob.compress) {
            out.compressionLevel = PdfCompressionLevel.best;
          }
          final base = files[i].name.replaceAll(
              RegExp(r'\.pdf$', caseSensitive: false), '');
          final f = await writePdf(out, '$base-${job.name}',
              password: job == BatchJob.lock ? _pass.text : null,
              applyWatermark: job == BatchJob.watermark ||
                  AppSettings.watermarkOn.value);
          done.add(XFile(f.path));
        } catch (_) {
          failed.add(files[i].name);
        }
      }
      progress.close(context);
      if (mounted) {
        showActionFeedback(context, FeedbackKind.success,
            message: '${done.length} file(s) ready');
        if (failed.isNotEmpty) {
          await showError(context,
              'invalid pdf: ${failed.join(', ')}',
              title: 'These files failed');
        }
        if (done.isNotEmpty) await Share.shareXFiles(done);
      }
    } catch (e) {
      progress.close(context);
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Batch — many PDFs at once')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
                'Pick many PDFs, one job runs on all of them.',
                style: const TextStyle(color: kMuted, height: 1.45)),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: busy ? null : _pick,
              icon: const Icon(Icons.library_add),
              label: Text(files.isEmpty
                  ? 'Pick PDF files'
                  : '${files.length} files selected'),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final j in BatchJob.values)
                  ChoiceChip(
                    label: Text(_jobName(j)),
                    selected: job == j,
                    onSelected: (_) {
                      setState(() => job = j);
                      showActionFeedback(context, FeedbackKind.select,
                          big: false);
                    },
                  ),
              ],
            ),
            if (job == BatchJob.lock) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                obscureText: true,
                decoration: InputDecoration(
                    labelText: 'Same password for all',
                    border: const OutlineInputBorder()),
              ),
            ],
            const SizedBox(height: 12),
            for (int i = 0; i < files.length; i++)
              Card(
                child: ListTile(
                  leading:
                      const Icon(Icons.picture_as_pdf, color: Colors.red),
                  title: Text(files[i].name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => files.removeAt(i)),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: busy ? null : _run,
              icon: const Icon(Icons.play_arrow),
              label: Text(busy
                  ? 'Working…'
                  : 'Run on all'),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------- OCR ----------------
class OcrTool extends StatefulWidget {
  const OcrTool({super.key});
  @override
  State<OcrTool> createState() => _OcrToolState();
}

class _OcrToolState extends State<OcrTool> {
  String text = '';
  bool busy = false;
  bool hindi = true;

  Future<void> _run(ImageSource source) async {
    try {
      final picked = await ImagePicker().pickImage(source: source);
      if (picked == null) return;
      setState(() => busy = true);
      showActionFeedback(context, FeedbackKind.scan, big: false);
      final recognizer = TextRecognizer(
          script: hindi
              ? TextRecognitionScript.devanagiri
              : TextRecognitionScript.latin);
      try {
        final result =
            await recognizer.processImage(InputImage.fromFilePath(picked.path));
        if (mounted) {
          setState(() => text = cleanExtractedText(result.text));
          showActionFeedback(context,
              text.isEmpty ? FeedbackKind.error : FeedbackKind.success,
              message: text.isEmpty
                  ? 'No text found'
                  : 'Text found');
        }
      } finally {
        await recognizer.close();
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _savePdf() async {
    if (text.trim().isEmpty) return;
    try {
      final doc = PdfDocument();
      final font = PdfStandardFont(PdfFontFamily.helvetica, 13);
      var page = doc.pages.add();
      final size = page.getClientSize();
      var y = 36.0;
      for (final line in text.split('\n')) {
        final words = line.split(' ');
        var current = '';
        final lines = <String>[];
        for (final w in words) {
          if ((current + w).length > 85) {
            lines.add(current);
            current = '$w ';
          } else {
            current += '$w ';
          }
        }
        lines.add(current);
        for (final l in lines) {
          if (y > size.height - 50) {
            page = doc.pages.add();
            y = 36;
          }
          page.graphics.drawString(l, font,
              bounds: Rect.fromLTWH(36, y, size.width - 72, 20));
          y += 19;
        }
      }
      if (mounted) await savePdf(context, doc, 'ocr-text');
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('OCR — text from photo')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
                'Extract text from a photo/scan. Hindi (Devanagari) supported. Language data may download once, then offline.',
                style: const TextStyle(color: kMuted, height: 1.45)),
            const SizedBox(height: 12),
            Row(
              children: [
                ChoiceChip(
                  label: const Text('Hindi'),
                  selected: hindi,
                  onSelected: (_) => setState(() => hindi = true),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('English'),
                  selected: !hindi,
                  onSelected: (_) => setState(() => hindi = false),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: busy ? null : () => _run(ImageSource.camera),
                    icon: const Icon(Icons.photo_camera),
                    label: Text('Take photo'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _run(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library),
                    label: Text('From gallery'),
                  ),
                ),
              ],
            ),
            if (busy) ...[
              const SizedBox(height: 18),
              const LinearProgressIndicator(),
            ],
            if (text.isNotEmpty) ...[
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(text,
                      style: const TextStyle(height: 1.5, color: kInk)),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (context.mounted) {
                          showActionFeedback(context, FeedbackKind.save,
                              message: 'Copied');
                        }
                      },
                      icon: const Icon(Icons.copy),
                      label: Text('Copy'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _savePdf,
                      icon: const Icon(Icons.picture_as_pdf),
                      label: Text('Make PDF'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------- Read aloud ----------------
class ReadAloudTool extends StatefulWidget {
  const ReadAloudTool({super.key});
  @override
  State<ReadAloudTool> createState() => _ReadAloudToolState();
}

class _ReadAloudToolState extends State<ReadAloudTool> {
  final _tts = FlutterTts();
  final _smartTts = SmartTts();
  List<TtsLine> _lines = [];
  String text = '';
  String name = '';
  bool playing = false;
  bool? hindi; // null = auto language
  int _chunk = 0;
  List<String> _chunks = [];

  @override
  void dispose() {
    _smartTts.stop();
    _tts.stop();
    super.dispose();
  }

  Future<void> _pick() async {
    const group = XTypeGroup(label: 'PDF', extensions: ['pdf']);
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return;
    try {
      final bytes = await file.readAsBytes();
      final doc = PdfDocument(inputBytes: bytes);
      final extractor = PdfTextExtractor(doc);
      final extracted = cleanExtractedText(extractor.extractText());
      final styled = <TtsLine>[];
      try {
        for (final l in extractor.extractTextLines()) {
          var bold = false;
          try {
            final dynamic d = l;
            bold = '${d.fontStyle ?? ''}'.toLowerCase().contains('bold') ||
                '${d.fontName ?? ''}'.toLowerCase().contains('bold');
          } catch (_) {}
          styled.add(TtsLine(l.text, fontSize: l.fontSize, bold: bold));
        }
      } catch (_) {}
      doc.dispose();
      if (extracted.trim().isEmpty) {
        if (mounted) {
          await showError(context, 'empty text',
              title: 'No text found — run OCR first on a scanned PDF');
        }
        return;
      }
      setState(() {
        text = extracted;
        name = file.name;
        _lines = styled.isNotEmpty
            ? styled
            : [for (final l in extracted.split('\n')) TtsLine(l)];
        _chunks = List.filled(
            _smartTts.segmentCount(_lines, forceHindi: hindi), '');
        _chunk = 0;
      });
      showActionFeedback(context, FeedbackKind.text,
          message: 'PDF ready');
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  List<String> _split(String s) {
    final out = <String>[];
    var rest = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    while (rest.length > 350) {
      var cut = rest.lastIndexOf('. ', 350);
      if (cut < 100) cut = rest.lastIndexOf(' ', 350);
      if (cut < 100) cut = 350;
      out.add(rest.substring(0, cut + 1));
      rest = rest.substring(cut + 1).trim();
    }
    if (rest.isNotEmpty) out.add(rest);
    return out;
  }

  Future<void> _play() async {
    if (_lines.isEmpty) return;
    setState(() => playing = true);
    showActionFeedback(context, FeedbackKind.open, big: false);
    await _smartTts.speakLines(_lines, forceHindi: hindi,
        onProgress: (done, total) {
      _chunk = done;
      if (_chunks.length != total) _chunks = List.filled(total, '');
      if (mounted) setState(() {});
    });
    if (mounted) setState(() => playing = false);
  }

  Future<void> _pause() async {
    await _smartTts.pause();
    setState(() => playing = false);
  }

  Future<void> _stop() async {
    await _smartTts.stop();
    await _tts.stop();
    setState(() {
      playing = false;
      _chunk = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Read aloud')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            OutlinedButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.upload_file),
              label: Text(name.isEmpty
                  ? 'Pick a PDF'
                  : name),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Auto language (Hindi/English/other)'),
                  selected: hindi == null,
                  onSelected: (_) => setState(() => hindi = null),
                ),
                ChoiceChip(
                  label: const Text('Hindi voice'),
                  selected: hindi == true,
                  onSelected: (_) => setState(() => hindi = true),
                ),
                ChoiceChip(
                  label: const Text('English voice'),
                  selected: hindi == false,
                  onSelected: (_) => setState(() => hindi = false),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                FilledButton.icon(
                  onPressed: text.isEmpty || playing ? null : _play,
                  icon: const Icon(Icons.play_arrow),
                  label: Text('Play'),
                ),
                OutlinedButton.icon(
                  onPressed: playing ? _pause : null,
                  icon: const Icon(Icons.pause),
                  label: Text('Pause'),
                ),
                OutlinedButton.icon(
                  onPressed: text.isEmpty ? null : _stop,
                  icon: const Icon(Icons.stop),
                  label: Text('Stop'),
                ),
              ],
            ),
            if (_chunks.isNotEmpty) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(
                  value: _chunks.isEmpty ? 0 : _chunk / _chunks.length),
              const SizedBox(height: 6),
              Text('${_chunk} / ${_chunks.length}',
                  style: const TextStyle(color: kMuted)),
            ],
            if (text.isNotEmpty) ...[
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: SelectableText(
                      text.length > 4000
                          ? '${safeTruncate(text, 4000)}…'
                          : text,
                      style: const TextStyle(
                          height: 1.5,
                          letterSpacing: 0,
                          fontFamilyFallback: kFontFallback,
                          color: kInk)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------- Private folder ----------------
class PrivateFolderTool extends StatefulWidget {
  const PrivateFolderTool({super.key});
  @override
  State<PrivateFolderTool> createState() => _PrivateFolderToolState();
}

class _PrivateFolderToolState extends State<PrivateFolderTool> {
  List<File> files = [];
  // System lock: phone ka fingerprint / PIN / pattern (local_auth,
  // biometricOnly false = PIN fallback bhi chalega).
  bool _lockOn = true;
  bool _unlocked = false;
  bool _checking = true;
  bool _customPinSet = false;

  Future<bool> _auth(String reason) async {
    try {
      final auth = LocalAuthentication();
      final supported = await auth.isDeviceSupported();
      if (!supported) return false; // PIN se khul jayega
      return await auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
            stickyAuth: true, biometricOnly: false),
      );
    } catch (_) {
      return false;
    }
  }

  /// PIN unlock: default developer PIN (additional key) ya user ka
  /// khud set kiya hua 4-digit PIN — dono chalenge jab lock ON ho.
  Future<bool> _pinUnlock() async {
    final pin = await showPinDialog(context,
        title: 'Private folder PIN',
        subtitle: 'Apna 4-digit PIN dalo');
    if (pin == null || !mounted) return false;
    if (isPrivateDefaultPin(pin)) return true;
    try {
      final p = await SharedPreferences.getInstance();
      final saved = p.getString('private_custom_pin_hash');
      if (saved != null && saved == hashPin(pin)) return true;
    } catch (_) {}
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Galat PIN')));
    }
    return false;
  }

  /// Fingerprint/system lock ya PIN — jo bhi sahi ho.
  Future<bool> _authorize(String reason) async {
    if (await _auth(reason)) return true;
    if (!mounted) return false;
    return _pinUnlock();
  }

  Future<void> _setCustomPin() async {
    final pin = await showPinDialog(context,
        title: _customPinSet ? 'Change your PIN' : 'Set your PIN',
        subtitle: 'Apna naya 4-digit PIN chuno',
        confirmLabel: 'Next');
    if (pin == null || !mounted) return;
    final again = await showPinDialog(context,
        title: 'PIN dobara dalo',
        subtitle: 'Confirm karne ke liye wahi PIN phir dalo',
        confirmLabel: 'Save PIN');
    if (again == null || !mounted) return;
    if (again != pin) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Dono PIN alag hain — phir try karo')));
      return;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('private_custom_pin_hash', hashPin(pin));
    } catch (_) {}
    if (mounted) {
      setState(() => _customPinSet = true);
      showActionFeedback(context, FeedbackKind.lock,
          message: 'Tumhara PIN set ho gaya', big: false);
    }
  }

  Future<void> _removeCustomPin() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove('private_custom_pin_hash');
    } catch (_) {}
    if (mounted) {
      setState(() => _customPinSet = false);
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Apna PIN hata diya')));
    }
  }

  Future<void> _initLock() async {
    try {
      final p = await SharedPreferences.getInstance();
      _lockOn = p.getBool('private_lock_on') ?? true;
      _customPinSet = p.getString('private_custom_pin_hash') != null;
    } catch (_) {}
    if (!_lockOn) {
      if (mounted) setState(() { _unlocked = true; _checking = false; });
      return;
    }
    final ok = await _auth('Private folder kholne ke liye fingerprint / PIN');
    if (mounted) {
      setState(() { _unlocked = ok; _checking = false; });
      if (ok) showActionFeedback(context, FeedbackKind.unlock, big: false);
    }
  }

  Future<void> _setLock(bool on) async {
    if (!on && !await _authorize('Lock band karne ke liye fingerprint / PIN')) {
      return;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('private_lock_on', on);
    } catch (_) {}
    if (mounted) {
      setState(() { _lockOn = on; _unlocked = true; });
      showActionFeedback(context, FeedbackKind.lock,
          message: on
              ? 'Private folder lock ON — fingerprint / PIN lagega'
              : 'Private folder lock OFF',
          big: false);
    }
  }

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/private');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  @override
  void initState() {
    super.initState();
    _setSecure(true); // screenshot/recording band, sirf yahan
    _load();
    _initLock();
  }

  @override
  void dispose() {
    _setSecure(false);
    super.dispose();
  }

  Future<void> _setSecure(bool on) async {
    try {
      await const MethodChannel('pdf_tools_shubh/gallery')
          .invokeMethod('setSecure', {'on': on});
    } catch (_) {}
  }

  /// Remove = pehle poochho kahan move karna hai (destination picker),
  /// wahan save hone ke baad hi private copy hategi.
  Future<void> _removeFile(File f) async {
    final name = f.path.split('/').last;
    final choice = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Remove "$name"?',
                style: const TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
            const SizedBox(height: 6),
            const Text('Pehle batao kahan move karna hai:',
                style: TextStyle(color: kMuted)),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50)),
              onPressed: () => Navigator.pop(ctx, 'picker'),
              icon: const Icon(Icons.folder_open),
              label: const Text('Phone me location chuno (move)'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50)),
              onPressed: () => Navigator.pop(ctx, 'library'),
              icon: const Icon(Icons.library_books),
              label: const Text('App Library me move karo'),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              icon: const Icon(Icons.delete_outline,
                  color: Color(0xFFE63946)),
              label: const Text('Hamesha ke liye delete karo',
                  style: TextStyle(color: Color(0xFFE63946))),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ]),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    try {
      if (choice == 'picker') {
        final saved =
            await saveBytesViaPicker(name, await f.readAsBytes());
        if (saved == null) return; // picker cancel: file private me hi rahi
        await f.delete();
      } else if (choice == 'library') {
        final docs = await getApplicationDocumentsDirectory();
        final lib = Directory('${docs.path}/library');
        if (!await lib.exists()) await lib.create(recursive: true);
        await f.copy('${lib.path}/$name');
        await f.delete();
      } else {
        await f.delete();
      }
      await _load();
      if (mounted) {
        showActionFeedback(context, FeedbackKind.delete,
            message: choice == 'delete'
                ? 'PDF deleted'
                : 'PDF private folder se move ho gayi');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  Future<void> _load() async {
    final d = await _dir();
    final list = await d.list().where((e) => e is File).cast<File>().toList();
    if (mounted) setState(() => files = list);
  }

  Future<void> _add() async {
    const group = XTypeGroup(label: 'PDF', extensions: ['pdf']);
    final picked = await openFiles(acceptedTypeGroups: [group]);
    if (picked.isEmpty) return;
    try {
      final d = await _dir();
      for (final f in picked) {
        await File(f.path).copy('${d.path}/${safeName(f.name)}.pdf');
      }
      await _load();
      if (mounted) {
        showActionFeedback(context, FeedbackKind.lock,
            message: 'Moved to private folder');
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return Scaffold(
        appBar: AppBar(title: const Text('Private folder')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (!_unlocked) {
      return Scaffold(
        appBar: AppBar(title: const Text('Private folder')),
        body: PastelBackground(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock, size: 72, color: kPrimary),
                const SizedBox(height: 14),
                const Text('Private folder locked',
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: kInk)),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: () async {
                    final ok = await _auth(
                        'Private folder kholne ke liye fingerprint / PIN');
                    if (mounted && ok) {
                      setState(() => _unlocked = true);
                      showActionFeedback(context, FeedbackKind.unlock,
                          big: false);
                    }
                  },
                  icon: const Icon(Icons.fingerprint),
                  label: const Text('Unlock — fingerprint / PIN'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    final ok = await _pinUnlock();
                    if (mounted && ok) {
                      setState(() => _unlocked = true);
                      showActionFeedback(context, FeedbackKind.unlock,
                          big: false);
                    }
                  },
                  icon: const Icon(Icons.pin),
                  label: const Text('PIN se kholo'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Private folder')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: SwitchListTile(
                secondary: const Icon(Icons.fingerprint, color: kPrimary),
                title: const Text('Private folder lock',
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: kInk)),
                subtitle: const Text(
                    'Phone ka fingerprint / PIN / pattern lagega kholne me'),
                value: _lockOn,
                onChanged: _setLock,
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.pin, color: kPrimary),
                title: Text(_customPinSet ? 'Change your PIN' : 'Set your PIN',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, color: kInk)),
                subtitle: Text(_customPinSet
                    ? 'Tumhara 4-digit PIN set hai — usi se folder khulega'
                    : 'Apna 4-digit PIN banao, usi se folder khulega'),
                trailing: _customPinSet
                    ? IconButton(
                        tooltip: 'Remove my PIN',
                        icon: const Icon(Icons.delete_outline,
                            color: Color(0xFFE63946)),
                        onPressed: _removeCustomPin)
                    : const Icon(Icons.chevron_right),
                onTap: _setCustomPin,
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.lock, color: kPrimary),
                title: Text('Hidden inside the app'),
                subtitle: Text('Not visible in gallery/file manager. Note: not encrypted.'),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: Text('Add PDF to private folder'),
            ),
            const SizedBox(height: 14),
            if (files.isEmpty)
              Text('Empty for now',
                  style: const TextStyle(color: kMuted)),
            for (final f in files)
              Card(
                child: ListTile(
                  leading:
                      const Icon(Icons.picture_as_pdf, color: Colors.red),
                  title: Text(f.path.split('/').last,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) async {
                      if (v == 'share') {
                        await Share.shareXFiles([XFile(f.path)]);
                      } else if (v == 'save') {
                        if (context.mounted) {
                          await saveFileFlow(context, f);
                        }
                      } else if (v == 'delete') {
                        await _removeFile(f);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                          value: 'share',
                          child: Text('Share')),
                      PopupMenuItem(
                          value: 'save',
                          child: Text('Save to phone')),
                      PopupMenuItem(
                          value: 'delete',
                          child: Text('Remove / move…')),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// Uint8List rakha hai taaki aage kaam aaye bina warning ke.
typedef Bytes = Uint8List;
