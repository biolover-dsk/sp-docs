import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'theme.dart';

/// Permanent PIN gates, stored only as salted iterated hashes in code;
/// plain PINs are never shown in the UI. Two separate PINs:
/// festival theme preview (developer only) and the Private Folder
/// default additional key.
const _previewPinHash = 'spdocs-pin-v1:80cd82b8';
const _privateDefaultPinHash = 'spdocs-pin-v1:c360bb15';

String hashPin(String pin) {
  var h = 0x811c9dc5;
  final s = 'SPDocsPro::$pin::pin-lock-v1';
  for (var round = 0; round < 4000; round++) {
    for (final c in s.codeUnits) {
      h ^= c + round;
      h = (h * 0x01000193) & 0xffffffff;
      h ^= h >> 13;
    }
  }
  return 'spdocs-pin-v1:${h.toRadixString(16).padLeft(8, '0')}';
}

bool isPreviewPin(String pin) => hashPin(pin) == _previewPinHash;
bool isPrivateDefaultPin(String pin) => hashPin(pin) == _privateDefaultPinHash;

/// 4-digit PIN entry dialog. Returns the entered PIN, or null on cancel.
Future<String?> showPinDialog(
  BuildContext context, {
  required String title,
  String? subtitle,
  String confirmLabel = 'Unlock',
}) async {
  final controller = TextEditingController();
  String? error;
  final result = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        void submit() {
          final pin = controller.text.trim();
          if (pin.length != 4) {
            setLocal(() => error = '4 digit ka PIN dalo');
            return;
          }
          Navigator.pop(ctx, pin);
        }

        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(children: [
            const Icon(Icons.lock, color: kPrimary),
            const SizedBox(width: 8),
            Expanded(child: Text(title)),
          ]),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (subtitle != null) ...[
              Text(subtitle, style: const TextStyle(color: kMuted)),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              maxLength: 4,
              style: const TextStyle(
                  fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: 10),
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                hintText: '••••',
                counterText: '',
                errorText: error,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
              onChanged: (_) {
                if (error != null) setLocal(() => error = null);
                if (controller.text.length == 4) submit();
              },
              onSubmitted: (_) => submit(),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(onPressed: submit, child: Text(confirmLabel)),
          ],
        );
      },
    ),
  );
  controller.dispose();
  return result;
}
