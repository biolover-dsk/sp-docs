import 'dart:io';
import 'package:flutter/material.dart';
import 'errors.dart';
import 'fast/native_bridge.dart';
import 'fast/pdf_password_job.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';
import 'utils.dart';

/// Lock / Unlock PDF.
///
/// v46: the old UI-thread flow (whole-file bytes + Syncfusion
/// copyPages of every page + watermark/save + read-back/reparse) is
/// deleted. Work runs in a background isolate through PDFium with
/// streamed disk output, progress and Cancel.
class PasswordTool extends StatefulWidget {
  final bool lock;
  const PasswordTool({super.key, required this.lock});

  @override
  State<PasswordTool> createState() => _PasswordToolState();
}

class _PasswordToolState extends State<PasswordTool> {
  PdfInput? _input;
  String fileName = 'Pick a PDF';
  bool busy = false;
  bool showPassword = false;
  double? _progress;
  String _stage = '';
  PdfJob? _job;
  String? _copyJob;
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    final job = _job;
    if (job != null) job.cancel();
    final copyJob = _copyJob;
    if (copyJob != null) Native.cancel(copyJob);
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    if (busy) return;
    try {
      final picked = await Native.pickPdf();
      if (picked == null || !mounted) return;
      setState(() {
        _input = picked;
        fileName = picked.name;
      });
      showActionFeedback(context, FeedbackKind.page,
          message: 'PDF selected');
    } catch (e) {
      if (mounted) await showError(context, e);
    }
  }

  Future<String> _inputPath() async {
    final input = _input!;
    if (input.path != null && input.path!.isNotEmpty) return input.path!;
    final job = _copyJob = Native.newJob();
    if (mounted) {
      setState(() {
        _stage = 'Downloading from source app…';
        _progress = -1;
      });
    }
    try {
      return await Native.copyToCache(
        input,
        job: job,
        onProgress: (v) {
          if (mounted) {
            setState(() {
              _progress = v;
              _stage = v < 0
                  ? 'Downloading from source app…'
                  : 'Downloading ${(v * 100).round()}%';
            });
          }
        },
      );
    } finally {
      if (_copyJob == job) _copyJob = null;
    }
  }

  Future<void> apply() async {
    if (busy || _input == null) return;
    final pw = _password.text;
    if (pw.isEmpty) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'Enter a password');
      return;
    }
    if (widget.lock && pw != _confirm.text) {
      showActionFeedback(context, FeedbackKind.error,
          message: 'The two passwords do not match');
      return;
    }
    setState(() {
      busy = true;
      _progress = -1;
      _stage = widget.lock ? 'Locking…' : 'Unlocking…';
    });
    try {
      final inputPath = await _inputPath();
      if (!mounted) return;
      final base = fileName.replaceAll(
          RegExp(r'\.pdf$', caseSensitive: false), '');
      final outName = widget.lock ? '$base-locked' : '$base-unlocked';
      final watermark =
          AppSettings.watermarkOn.value ? AppSettings.watermarkText.value : null;
      void onProgress(double v, String stage) {
        if (mounted) {
          setState(() {
            _progress = v;
            _stage = stage;
          });
        }
      }

      final job = widget.lock
          ? PdfJob.lock(
              inputPath: inputPath,
              outName: outName,
              password: pw,
              watermark: watermark,
              onProgress: onProgress,
            )
          : PdfJob.unlock(
              inputPath: inputPath,
              outName: outName,
              password: pw,
              watermark: watermark,
              onProgress: onProgress,
            );
      _job = job;
      final File out = await job.result;
      _job = null;
      if (!mounted) return;
      setState(() {
        busy = false;
        _progress = null;
        _stage = '';
      });
      showActionFeedback(
          context, widget.lock ? FeedbackKind.lock : FeedbackKind.unlock);
      await saveFileFlow(context, out, initialWatermark: false);
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } on PdfJobCancelled {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Cancelled.')));
      }
    } on PdfJobException catch (e) {
      if (mounted) {
        showActionFeedback(context, FeedbackKind.error, message: e.message);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message)));
      }
    } catch (e) {
      if (mounted) await showError(context, e);
    } finally {
      _job = null;
      if (mounted && busy) {
        setState(() {
          busy = false;
          _progress = null;
          _stage = '';
        });
      }
    }
  }

  void _cancel() {
    final copyJob = _copyJob;
    if (copyJob != null) Native.cancel(copyJob);
    _job?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final lock = widget.lock;
    final progress = _progress;
    return Scaffold(
      appBar: AppBar(title: Text(lock ? 'Lock PDF' : 'Unlock PDF')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: Container(
                width: 92,
                height: 92,
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: lock
                      ? [const Color(0xFFF15BB5), const Color(0xFF9B5DE5)]
                      : [const Color(0xFF00B4A2), const Color(0xFF066CFF)]),
                  shape: BoxShape.circle,
                ),
                child: Icon(lock ? Icons.lock : Icons.lock_open,
                    color: Colors.white, size: 46),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              lock
                  ? 'A password will be set on the PDF. Nobody can open it without the password.'
                  : 'Enter the correct password; it will be removed and the PDF will open normally.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: kMuted, height: 1.45),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: busy ? null : pick,
              icon: const Icon(Icons.upload_file),
              label: Text(fileName,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _password,
              obscureText: !showPassword,
              enabled: !busy,
              decoration: InputDecoration(
                labelText: lock ? 'New password' : 'PDF password',
                prefixIcon: const Icon(Icons.key, color: kPrimary),
                suffixIcon: IconButton(
                  icon: Icon(
                      showPassword ? Icons.visibility_off : Icons.visibility),
                  onPressed: () =>
                      setState(() => showPassword = !showPassword),
                ),
              ),
            ),
            if (lock) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _confirm,
                obscureText: !showPassword,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: 'Enter the password again',
                  prefixIcon: Icon(Icons.key, color: Color(0xFF9B5DE5)),
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text(
                  'Remember the password — if you forget it, the PDF cannot be opened.',
                  style: TextStyle(color: Color(0xFFF15BB5), fontSize: 13),
                ),
              ),
            ],
            if (busy) ...[
              const SizedBox(height: 22),
              LinearProgressIndicator(
                value: progress == null || progress < 0 ? null : progress,
              ),
              const SizedBox(height: 10),
              Text(
                progress != null && progress >= 0
                    ? '$_stage ${(progress * 100).round()}%'
                    : _stage,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _cancel,
                icon: const Icon(Icons.close),
                label: const Text('Cancel'),
              ),
            ],
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: (busy || _input == null) ? null : apply,
              icon: Icon(lock ? Icons.lock : Icons.lock_open),
              label: Text(busy
                  ? 'Working…'
                  : lock
                      ? 'Lock & Save'
                      : 'Unlock & Save'),
            ),
          ],
        ),
      ),
    );
  }
}
