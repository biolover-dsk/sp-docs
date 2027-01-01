import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'settings.dart';
import 'theme.dart';

/// Runtime permissions for SP Docs Pro.
///
/// Android is asked only when a feature is used for the first time (or
/// when the user taps Allow in Settings > Permissions). Documents are
/// different: Android's file picker grants access to the selected file
/// only, so the app never asks for access to every file on the phone.
enum AppPermissionKind { camera, photos, storage }

extension AppPermissionKindX on AppPermissionKind {
  String get key => switch (this) {
        AppPermissionKind.camera => 'camera',
        AppPermissionKind.photos => 'photos',
        AppPermissionKind.storage => 'storage',
      };

  String get title => switch (this) {
        AppPermissionKind.camera => 'Camera',
        AppPermissionKind.photos => 'Photos',
        AppPermissionKind.storage => 'Save to phone storage',
      };

  String get reason => switch (this) {
        AppPermissionKind.camera =>
          'Used only when you scan a page or take a photo for a document.',
        AppPermissionKind.photos =>
          'Used only when you choose photos for Image to PDF, a page, a signature or your account photo.',
        AppPermissionKind.storage =>
          'On Android 10 and newer, saving to Downloads or Gallery needs no storage permission. Older Android versions ask once.',
      };

  IconData get icon => switch (this) {
        AppPermissionKind.camera => Icons.photo_camera_outlined,
        AppPermissionKind.photos => Icons.photo_library_outlined,
        AppPermissionKind.storage => Icons.folder_outlined,
      };
}

class PermissionSnapshot {
  final String status; // granted, limited, denied or not_required
  final int sdk;
  const PermissionSnapshot(this.status, this.sdk);

  bool get allowed => status == 'granted' || status == 'limited';
  bool get notRequired => status == 'not_required';
}

const _channel = MethodChannel('pdf_tools_shubh/gallery');

Future<PermissionSnapshot> permissionSnapshot(AppPermissionKind kind) async {
  try {
    final data = await _channel.invokeMapMethod<String, dynamic>(
      'permissionStatus',
      {'kind': kind.key},
    );
    return PermissionSnapshot(
      (data?['status'] as String?) ?? 'denied',
      (data?['sdk'] as num?)?.toInt() ?? 0,
    );
  } on MissingPluginException {
    // Desktop/test builds have no Android runtime permissions.
    return const PermissionSnapshot('not_required', 0);
  } catch (_) {
    return const PermissionSnapshot('denied', 0);
  }
}

Future<bool> requestAppPermission(AppPermissionKind kind) async {
  try {
    return await _channel.invokeMethod<bool>(
          'requestPermission',
          {'kind': kind.key},
        ) ??
        false;
  } on MissingPluginException {
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> openPhoneAppSettings() async {
  try {
    await _channel.invokeMethod<bool>('openAppSettings');
  } catch (_) {}
}

String _askedKey(AppPermissionKind kind) => 'permissionAsked_${kind.key}';

/// Ask once, just before the feature that needs the permission.
///
/// If the user says no, Android is not nagged again on every tap; the
/// feature explains that the permission is off and offers a direct link
/// to the phone's app settings. Settings > Permissions can also be used
/// to allow it later.
Future<bool> ensureAppPermission(
  BuildContext context,
  AppPermissionKind kind,
) async {
  final before = await permissionSnapshot(kind);
  if (before.allowed || before.notRequired) return true;
  if (!context.mounted) return false;

  final prefs = await SharedPreferences.getInstance();
  final askedBefore = prefs.getBool(_askedKey(kind)) ?? false;

  if (askedBefore) {
    final openSettings = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Row(children: [
          Icon(kind.icon, color: kPrimary),
          const SizedBox(width: 8),
          Expanded(child: Text('${kind.title} permission is off')),
        ]),
        content: Text(
          '${kind.reason}\n\nYou can allow it in phone Settings > Apps > '
          'SP Docs Pro > Permissions, or in this app under Settings > Permissions.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open settings'),
          ),
        ],
      ),
    );
    if (openSettings == true) await openPhoneAppSettings();
    return false;
  }

  final explain = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(children: [
        Icon(kind.icon, color: kPrimary),
        const SizedBox(width: 8),
        Expanded(child: Text('Allow ${kind.title.toLowerCase()}?')),
      ]),
      content: Text(
        '${kind.reason}\n\nAndroid will now show its Allow popup. '
        'SP Docs Pro works fully offline and never uploads your files.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Continue'),
        ),
      ],
    ),
  );

  await prefs.setBool(_askedKey(kind), true);
  if (explain != true) return false;

  final granted = await requestAppPermission(kind);
  if (!granted && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${kind.title} permission was not allowed. You can change it in Settings > Permissions.',
        ),
      ),
    );
  }
  return granted;
}

Future<XFile?> pickImageWithPermission(
  BuildContext context, {
  required ImageSource source,
  int? imageQuality,
}) async {
  final kind = source == ImageSource.camera
      ? AppPermissionKind.camera
      : AppPermissionKind.photos;
  if (!await ensureAppPermission(context, kind)) return null;
  return ImagePicker().pickImage(source: source, imageQuality: imageQuality);
}

Future<List<XFile>> pickMultiImageWithPermission(
  BuildContext context, {
  int? imageQuality,
}) async {
  if (!await ensureAppPermission(context, AppPermissionKind.photos)) {
    return const [];
  }
  return ImagePicker().pickMultiImage(imageQuality: imageQuality);
}

/// Settings > Permissions: every permission in one professional section,
/// with its live status and an Allow button where Android supports one.
class PermissionsPage extends StatefulWidget {
  const PermissionsPage({super.key});

  @override
  State<PermissionsPage> createState() => _PermissionsPageState();
}

class _PermissionsPageState extends State<PermissionsPage>
    with WidgetsBindingObserver {
  final Map<AppPermissionKind, PermissionSnapshot> _status = {};
  AppPermissionKind? _busy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final entries = await Future.wait(
      AppPermissionKind.values.map(
        (kind) async => MapEntry(kind, await permissionSnapshot(kind)),
      ),
    );
    if (!mounted) return;
    setState(() {
      _status
        ..clear()
        ..addEntries(entries);
    });
  }

  Future<void> _allow(AppPermissionKind kind) async {
    setState(() => _busy = kind);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_askedKey(kind), true);
    final granted = await requestAppPermission(kind);
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = null);
    if (!granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${kind.title} is still off. Tap Phone settings to allow it there.',
          ),
        ),
      );
    }
  }

  String _statusText(PermissionSnapshot? snapshot) {
    if (snapshot == null) return 'Checking...';
    return switch (snapshot.status) {
      'granted' => 'Allowed',
      'limited' => 'Limited access allowed',
      'not_required' => 'No permission needed on this Android version',
      _ => 'Not allowed yet',
    };
  }

  Widget _permissionCard(AppPermissionKind kind) {
    final snapshot = _status[kind];
    final allowed = snapshot?.allowed ?? false;
    final notRequired = snapshot?.notRequired ?? false;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              CircleAvatar(
                backgroundColor: kPrimary.withValues(alpha: 0.12),
                child: Icon(kind.icon, color: kPrimary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      kind.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: kInk,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      _statusText(snapshot),
                      style: TextStyle(
                        color: allowed || notRequired
                            ? const Color(0xFF00856A)
                            : kMuted,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                allowed || notRequired
                    ? Icons.check_circle
                    : Icons.info_outline,
                color: allowed || notRequired
                    ? const Color(0xFF00A884)
                    : kMuted,
              ),
            ]),
            const SizedBox(height: 10),
            Text(kind.reason, style: const TextStyle(color: kMuted)),
            if (!allowed && !notRequired) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy == kind ? null : () => _allow(kind),
                icon: _busy == kind
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.lock_open_outlined),
                label: Text('Allow ${kind.title.toLowerCase()}'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoCard({
    required IconData icon,
    required String title,
    required String status,
    required String body,
  }) {
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: kPrimary.withValues(alpha: 0.12),
          child: Icon(icon, color: kPrimary),
        ),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w800, color: kInk),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('$status\n$body'),
        ),
        isThreeLine: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Permissions')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'SP Docs Pro asks for a permission only when you use the '
                  'feature that needs it. You can allow or remove permissions '
                  'here or in your phone settings at any time.',
                  style: TextStyle(color: kInk, height: 1.45),
                ),
              ),
            ),
            const SizedBox(height: 10),
            for (final kind in AppPermissionKind.values) ...[
              _permissionCard(kind),
              const SizedBox(height: 10),
            ],
            _infoCard(
              icon: Icons.description_outlined,
              title: 'Files & documents',
              status: 'Selected file only',
              body:
                  'When you open a PDF, PPT, Word or Excel file, Android lets '
                  'SP Docs Pro read only the file you select. The app does not '
                  'ask for access to all files on your phone.',
            ),
            const SizedBox(height: 10),
            ValueListenableBuilder<bool>(
              valueListenable: AppSettings.appLockOn,
              builder: (_, on, __) => _infoCard(
                icon: Icons.fingerprint,
                title: 'Fingerprint / phone PIN',
                status: on ? 'App lock is on' : 'App lock is off',
                body:
                    'Used only to unlock SP Docs Pro when App lock is turned on. '
                    'Your fingerprint never leaves your phone.',
              ),
            ),
            const SizedBox(height: 10),
            _infoCard(
              icon: Icons.block_outlined,
              title: 'Not used',
              status: 'Microphone, location, contacts and notifications',
              body:
                  'SP Docs Pro does not ask for these permissions. Read aloud '
                  'uses your phone text-to-speech voice and does not record you.',
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: openPhoneAppSettings,
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Open phone app settings'),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text(
                  'SP Docs Pro · SHUBHAM KUMAWAT',
                  style: TextStyle(
                    color: kMuted,
                    letterSpacing: 2,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
