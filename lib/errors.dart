import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'feedback.dart';
import 'settings.dart';
import 'theme.dart';

/// Error ko aasan Hinglish me samjhata hai, crash nahi hota.
/// Report button error copy kar deta hai taaki bheja ja sake.
String friendlyError(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('password') || s.contains('encrypted') || s.contains('security')) {
    return AppSettings.t(
        'Ye PDF password se band hai. Pehle Unlock tool se password kholo, ya sahi password dalo.',
        'This PDF is password locked. Unlock it first or enter the correct password.');
  }
  if (s.contains('no space') || s.contains('storage') || s.contains('disk')) {
    return AppSettings.t('Phone me jagah kam hai. Kuch files hata kar phir try karo.',
        'Phone storage is low. Free some space and try again.');
  }
  if (s.contains('socket') || s.contains('network') || s.contains('internet') ||
      s.contains('connection')) {
    return AppSettings.t(
        'Internet nahi mil raha. Ye app offline chalta hai, par pehli baar language data ke liye internet lag sakta hai.',
        'No internet. The app works offline, but first-time language data may need internet.');
  }
  if (s.contains('format') || s.contains('invalid') || s.contains('corrupt') ||
      s.contains('header') || s.contains('not a pdf')) {
    return AppSettings.t('Ye file sahi PDF nahi lagti, ya kharab hai. Dusri file try karo.',
        'This file does not look like a valid PDF, or it is damaged. Try another file.');
  }
  if (s.contains('permission') || s.contains('denied') || s.contains('access')) {
    return AppSettings.t('Permission nahi mili. Settings me app ko permission do.',
        'Permission denied. Allow it in phone settings.');
  }
  if (s.contains('empty') || s.contains('no page') || s.contains('select')) {
    return AppSettings.t('Pehle kuch chuno, phir aage badho.',
        'Please select something first.');
  }
  return AppSettings.t('Kuch gadbad ho gayi. Ek baar phir try karo.',
      'Something went wrong. Please try again.');
}

Future<void> showError(BuildContext context, Object e, {String? title}) async {
  if (!context.mounted) return;
  showActionFeedback(context, FeedbackKind.error, big: false);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(title ?? AppSettings.t('Dhyaan do', 'Please note'),
          style: const TextStyle(color: kInk, fontWeight: FontWeight.w800)),
      content: Text(friendlyError(e), style: const TextStyle(height: 1.45)),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: 'PDF Tools SHUBH error: $e'));
            if (ctx.mounted) {
              ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                  content: Text(AppSettings.t(
                      'Error copy ho gaya, bhej sakte ho', 'Error copied, you can send it'))));
            }
          },
          child: Text(AppSettings.t('Report (copy)', 'Report (copy)')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
          child: Text(AppSettings.t('Samajh gaya', 'OK')),
        ),
      ],
    ),
  );
}

/// Kaam chal raha hai wala progress dabba (pages done ke saath).
class ProgressBox {
  final ValueNotifier<String> text = ValueNotifier('');
  final ValueNotifier<double?> value = ValueNotifier(null);
  bool _open = false;

  void show(BuildContext context, String label) {
    text.value = label;
    _open = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<double?>(
              valueListenable: value,
              builder: (_, v, __) => LinearProgressIndicator(value: v, minHeight: 8),
            ),
            const SizedBox(height: 14),
            ValueListenableBuilder<String>(
              valueListenable: text,
              builder: (_, t, __) => Text(t, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }

  void update(String label, [double? v]) {
    text.value = label;
    value.value = v;
  }

  void close(BuildContext context) {
    if (_open && context.mounted) Navigator.of(context, rootNavigator: true).pop();
    _open = false;
  }
}
