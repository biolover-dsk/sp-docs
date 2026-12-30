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
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'errors.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart';

// ---------------- Settings ----------------
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Widget _tile(String hi, String en, String subHi, String subEn,
      ValueNotifier<bool> v, void Function(bool) set, IconData icon) {
    return ValueListenableBuilder<bool>(
      valueListenable: v,
      builder: (_, on, __) => Card(
        child: SwitchListTile(
          secondary: Icon(icon, color: kPrimary),
          title: Text(AppSettings.t(hi, en),
              style: const TextStyle(fontWeight: FontWeight.w700, color: kInk)),
          subtitle: Text(AppSettings.t(subHi, subEn)),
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
      appBar: AppBar(title: Text(AppSettings.t('Settings', 'Settings'))),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _tile('Watermark', 'Watermark', 'Har PDF par SHUBHAM KUMAWAT',
                'SHUBHAM KUMAWAT on every PDF', AppSettings.watermarkOn,
                AppSettings.setWatermark, Icons.water_drop),
            _tile('Sound', 'Sound', 'Halki sound har kaam par',
                'Light sound on every action', AppSettings.soundOn,
                AppSettings.setSound, Icons.volume_up),
            _tile('Animation', 'Animation', 'Har kaam par chhoti animation',
                'Small animation on every action', AppSettings.animationOn,
                AppSettings.setAnimation, Icons.auto_awesome),
            _tile('Hindi bhasha', 'Hindi language', 'Band = English labels',
                'Off = English labels', AppSettings.hindi,
                AppSettings.setHindi, Icons.language),
            _tile('App lock', 'App lock',
                'Fingerprint / PIN se app khulega',
                'Open app with fingerprint / PIN', AppSettings.appLockOn,
                AppSettings.setAppLock, Icons.fingerprint),
            const SizedBox(height: 14),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_off, color: kPrimary),
                title: Text(AppSettings.t('Poora offline', 'Fully offline')),
                subtitle: Text(AppSettings.t(
                    'Sab tools bina internet chalte hain. OCR/TTS ki language data pehli baar phone se aa sakti hai.',
                    'All tools work without internet. OCR/TTS language data may download once.')),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text('PDF Tools SHUBH · SHUBHAM KUMAWAT',
                    style: TextStyle(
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
        localizedReason: AppSettings.t(
            'PDF Tools SHUBH kholne ke liye fingerprint / PIN do',
            'Use fingerprint / PIN to open PDF Tools SHUBH'),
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
              Text(AppSettings.t('App band hai', 'App is locked'),
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.w800, color: kInk)),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _unlock,
                icon: const Icon(Icons.fingerprint),
                label: Text(AppSettings.t('Fingerprint / PIN se kholo',
                    'Unlock with fingerprint / PIN')),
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
        message: '${picked.length} file add ho gayi');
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
    final progress = ProgressBox()..show(context, 'Batch chal raha hai…');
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
            message: '${done.length} file taiyaar');
        if (failed.isNotEmpty) {
          await showError(context,
              'invalid pdf: ${failed.join(', ')}',
              title: AppSettings.t(
                  'Ye files nahi hui', 'These files failed'));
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
      appBar: AppBar(title: const Text('Batch — ek saath kai PDF')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
                AppSettings.t(
                    'Kai PDF chuno, ek hi kaam sab par ek saath hoga.',
                    'Pick many PDFs, one job runs on all of them.'),
                style: const TextStyle(color: kMuted, height: 1.45)),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: busy ? null : _pick,
              icon: const Icon(Icons.library_add),
              label: Text(files.isEmpty
                  ? AppSettings.t('PDF files chunein', 'Pick PDF files')
                  : '${files.length} files chuni gayi'),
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
                    labelText: AppSettings.t(
                        'Sab par yahi password lagega',
                        'Same password for all'),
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
                  ? AppSettings.t('Chal raha hai…', 'Working…')
                  : AppSettings.t('Sab par chalao', 'Run on all')),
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
          setState(() => text = result.text);
          showActionFeedback(context,
              text.isEmpty ? FeedbackKind.error : FeedbackKind.success,
              message: text.isEmpty
                  ? AppSettings.t('Text nahi mila', 'No text found')
                  : AppSettings.t('Text mil gaya', 'Text found'));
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
      appBar: AppBar(title: const Text('OCR — photo se text')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
                AppSettings.t(
                    'Photo ya scan se likha hua text nikalo. Hindi (Devanagari) bhi chalega. Pehli baar language data phone se aa sakta hai, phir offline.',
                    'Extract text from a photo/scan. Hindi (Devanagari) supported. Language data may download once, then offline.'),
                style: const TextStyle(color: kMuted, height: 1.45)),
            const SizedBox(height: 12),
            Row(
              children: [
                ChoiceChip(
                  label: const Text('हिन्दी'),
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
                    label: Text(AppSettings.t('Photo lo', 'Take photo')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _run(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library),
                    label: Text(AppSettings.t('Gallery se lo', 'From gallery')),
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
                              message: AppSettings.t(
                                  'Copy ho gaya', 'Copied'));
                        }
                      },
                      icon: const Icon(Icons.copy),
                      label: Text(AppSettings.t('Copy', 'Copy')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _savePdf,
                      icon: const Icon(Icons.picture_as_pdf),
                      label: Text(AppSettings.t('PDF banao', 'Make PDF')),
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
  String text = '';
  String name = '';
  bool playing = false;
  bool hindi = true;
  int _chunk = 0;
  List<String> _chunks = [];

  @override
  void dispose() {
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
      final extracted = PdfTextExtractor(doc).extractText();
      doc.dispose();
      if (extracted.trim().isEmpty) {
        if (mounted) {
          await showError(context, 'empty text',
              title: AppSettings.t('Text nahi mila',
                  'No text found — scanned PDF par pehle OCR chalao'));
        }
        return;
      }
      setState(() {
        text = extracted;
        name = file.name;
        _chunks = _split(extracted);
        _chunk = 0;
      });
      showActionFeedback(context, FeedbackKind.text,
          message: AppSettings.t('PDF taiyaar hai', 'PDF ready'));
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
    if (_chunks.isEmpty) return;
    await _tts.setLanguage(hindi ? 'hi-IN' : 'en-US');
    await _tts.setSpeechRate(0.48);
    setState(() => playing = true);
    showActionFeedback(context, FeedbackKind.open, big: false);
    while (playing && _chunk < _chunks.length) {
      final r = await _tts.speak(_chunks[_chunk]);
      if (r != 1) break;
      _chunk++;
      if (mounted) setState(() {});
    }
    if (mounted) setState(() => playing = false);
  }

  Future<void> _pause() async {
    await _tts.pause();
    setState(() => playing = false);
  }

  Future<void> _stop() async {
    await _tts.stop();
    setState(() {
      playing = false;
      _chunk = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Read aloud — PDF suno')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            OutlinedButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.upload_file),
              label: Text(name.isEmpty
                  ? AppSettings.t('PDF chunein', 'Pick a PDF')
                  : name),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                ChoiceChip(
                  label: const Text('हिन्दी awaaz'),
                  selected: hindi,
                  onSelected: (_) => setState(() => hindi = true),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('English voice'),
                  selected: !hindi,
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
                  label: Text(AppSettings.t('Sunao', 'Play')),
                ),
                OutlinedButton.icon(
                  onPressed: playing ? _pause : null,
                  icon: const Icon(Icons.pause),
                  label: Text(AppSettings.t('Roko', 'Pause')),
                ),
                OutlinedButton.icon(
                  onPressed: text.isEmpty ? null : _stop,
                  icon: const Icon(Icons.stop),
                  label: Text(AppSettings.t('Band', 'Stop')),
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
                          ? '${text.substring(0, 4000)}…'
                          : text,
                      style: const TextStyle(height: 1.5, color: kInk)),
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

  Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/private');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  @override
  void initState() {
    super.initState();
    _load();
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
            message: AppSettings.t(
                'Private folder me gaya', 'Moved to private folder'));
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Private folder')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: ListTile(
                leading: const Icon(Icons.lock, color: kPrimary),
                title: Text(AppSettings.t(
                    'Ye folder app ke andar chhupa hai',
                    'Hidden inside the app')),
                subtitle: Text(AppSettings.t(
                    'Gallery/file manager me nahi dikhega. Note: ye encrypted nahi hai — app lock on karna aur surakshit rahega.',
                    'Not visible in gallery/file manager. Note: not encrypted — turn on app lock for safety.')),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: Text(AppSettings.t(
                  'PDF private folder me dalo', 'Add PDF to private folder')),
            ),
            const SizedBox(height: 14),
            if (files.isEmpty)
              Text(AppSettings.t('Abhi khaali hai', 'Empty for now'),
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
                        await f.delete();
                        await _load();
                        if (context.mounted) {
                          showActionFeedback(
                              context, FeedbackKind.delete);
                        }
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                          value: 'share',
                          child: Text(AppSettings.t('Share', 'Share'))),
                      PopupMenuItem(
                          value: 'save',
                          child: Text(AppSettings.t(
                              'Phone me save', 'Save to phone'))),
                      PopupMenuItem(
                          value: 'delete',
                          child: Text(AppSettings.t('Hatao', 'Delete'))),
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
