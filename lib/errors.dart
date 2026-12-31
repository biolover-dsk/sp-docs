import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'feedback.dart';
import 'theme.dart';

/// Error ko aasan Hinglish me samjhata hai, crash nahi hota.
/// Report button error copy kar deta hai taaki bheja ja sake.
String friendlyError(Object e) {
  final s = e.toString().toLowerCase();
  if (s.contains('password') || s.contains('encrypted') || s.contains('security')) {
    return 'This PDF is password locked. Unlock it first or enter the correct password.';
  }
  if (s.contains('no space') || s.contains('storage') || s.contains('disk')) {
    return 'Phone storage is low. Free some space and try again.';
  }
  if (s.contains('socket') || s.contains('network') || s.contains('internet') ||
      s.contains('connection')) {
    return 'No internet. The app works offline, but first-time language data may need internet.';
  }
  if (s.contains('format') || s.contains('invalid') || s.contains('corrupt') ||
      s.contains('header') || s.contains('not a pdf')) {
    return 'This file does not look like a valid PDF, or it is damaged. Try another file.';
  }
  if (s.contains('permission') || s.contains('denied')) {
    return 'Permission denied. Tap Allow on the popup, or allow it in phone Settings > Apps > SP Docs Pro > Permissions.\n\nCause: $e';
  }
  if (s.contains('content://') || s.contains('mediastore') ||
      s.contains('downloads') || s.contains('save_failed') ||
      s.contains('could not create') || s.contains('could not write')) {
    return 'Could not save to phone storage. Try Phone Storage again (it saves to Downloads/SP Docs Pro), or use Save in App.\n\nCause: $e';
  }
  if (s.contains('empty') || s.contains('no page') || s.contains('select')) {
    return 'Please select something first.';
  }
  return 'Something went wrong. Please try again.\n\nCause: $e';
}

Future<void> showError(BuildContext context, Object e, {String? title}) async {
  if (!context.mounted) return;
  showActionFeedback(context, FeedbackKind.error, big: false);
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(title ?? 'Please note',
          style: const TextStyle(color: kInk, fontWeight: FontWeight.w800)),
      content: Text(friendlyError(e), style: const TextStyle(height: 1.45)),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: 'SP Docs Pro error: $e'));
            if (ctx.mounted) {
              ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                  content: Text('Error copied, you can send it')));
            }
          },
          child: Text('Report (copy)'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          style: FilledButton.styleFrom(minimumSize: const Size(90, 48)),
          child: Text('OK'),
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
