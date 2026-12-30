import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'feedback.dart';
import 'theme.dart';
import 'utils.dart';

/// Lock: PDF par password lagao. Unlock: sahi password se hatao.
class PasswordTool extends StatefulWidget {
  final bool lock;
  const PasswordTool({super.key, required this.lock});

  @override
  State<PasswordTool> createState() => _PasswordToolState();
}

class _PasswordToolState extends State<PasswordTool> {
  Uint8List? bytes;
  String fileName = 'Pick a PDF';
  bool busy = false;
  bool showPassword = false;
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    const group = XTypeGroup(label: 'PDF', extensions: ['pdf']);
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return;
    final data = await file.readAsBytes();
    setState(() {
      bytes = data;
      fileName = file.name;
    });
    if (mounted) {
      showActionFeedback(context, FeedbackKind.page,
          message: 'PDF loaded');
    }
  }

  Future<void> apply() async {
    if (bytes == null) return;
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
    setState(() => busy = true);
    try {
      // Lock me bina password khulta hai; Unlock me password se khulta hai.
      final src = widget.lock
          ? PdfDocument(inputBytes: bytes!)
          : PdfDocument(inputBytes: bytes!, password: pw);
      final out = PdfDocument();
      copyPages(src, out, List.generate(src.pages.count, (i) => i));
      src.dispose();
      final base = fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final file = await writePdf(
        out,
        widget.lock ? '$base-locked' : '$base-unlocked',
        password: widget.lock ? pw : null,
      );
      if (!mounted) return;
      showActionFeedback(
          context, widget.lock ? FeedbackKind.lock : FeedbackKind.unlock);
      await Future<void>.delayed(const Duration(milliseconds: 750));
      if (mounted) await saveFileFlow(context, file);
      if (mounted) showActionFeedback(context, FeedbackKind.save);
    } catch (e) {
      if (mounted) {
        showActionFeedback(context, FeedbackKind.error,
            message: widget.lock
                ? 'Could not lock the PDF'
                : 'That password looks wrong');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(widget.lock
                ? 'Error: $e'
                : 'Incorrect password, please try again')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lock = widget.lock;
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
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: (busy || bytes == null) ? null : apply,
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
