import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'feedback.dart';
import 'festival.dart'
    show activeFestival, festivalPreview, festivalReaderHomeActive, festivalTheme;
import 'large_file.dart';
import 'office_reader.dart';
import 'phone_save.dart';
import 'part6.dart' show Library;
import 'part8.dart';
import 'permissions.dart';
import 'reader.dart';
import 'resume.dart';
import 'settings.dart';
import 'theme.dart';

/// Small celebration (animation + sound) for shell actions such as
/// switching tabs or tapping a drawer item.
///
/// This wraps the app-wide [showActionFeedback] system in feedback.dart,
/// so it automatically respects the user's sound/animation settings.
void _celebrateShell(
  BuildContext context, {
  String? message,
  FeedbackKind kind = FeedbackKind.success,
  bool big = true,
}) {
  showActionFeedback(context, kind, message: message, big: big);
}

/// Main app shell: two bottom-navigation tabs (Reader first, then Tools),
/// a top AppBar titled "SP Docs Pro", and an end drawer with Account,
/// Private Folder, Settings, and Support.
///
/// The Tools tab body is injected by the caller so this shell does not
/// depend on how home.dart is structured:
///
/// ```dart
/// const MainShell(tools: Home()) // Home = tools-only grid body
/// ```
class MainShell extends StatefulWidget {
  /// Body of the Tools tab (the tools grid from home.dart).
  final Widget tools;

  const MainShell({super.key, required this.tools});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const _nicknameKey = 'account_nickname';
  static const _photoPathKey = 'account_photo_path';
  static const _defaultNickname = 'SHUBHAM KUMAWAT';

  static const _instagramUrl = 'https://ig.me/m/shubham.kumawat__';
  static const _supportEmail = 'Shubhamkmwt68@gmail.com';

  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 0 = Reader (default), 1 = Tools.
  int _tab = 0;
  bool _toolsBuilt = false;
  String _nickname = _defaultNickname;
  String? _photoPath;

  static const _openWithChannel = MethodChannel('pdftools/openwith');

  @override
  bool _incomingOpened = false;

  void initState() {
    super.initState();
    _loadAccount();
    _initOpenWith();
    _maybeResumePopup();
  }

  /// On app reopen: "Continue previous file or open new?"
  Future<void> _maybeResumePopup() async {
    await Future<void>.delayed(const Duration(milliseconds: 2600));
    if (!mounted || _incomingOpened) return;
    final info = await ResumeStore.load();
    if (!mounted || info == null || _incomingOpened) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Text('Continue reading?'),
        content: Text(
            'Continue previous file or open new?\n\n${info.name}\nPage ${info.page + 1}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'new'),
            child: const Text('Open new file'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(130, 48)),
            onPressed: () => Navigator.pop(ctx, 'continue'),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == 'cancel') return;
    if (choice == 'new') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ReaderScreen()),
      );
      return;
    }
    try {
      await _openResume(info);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Previous file could not be opened. It may have been moved or deleted.')));
      }
    }
  }

  Future<List<int>> _headerForPath(String? path) async {
    if (path == null || path.isEmpty) return const [];
    try {
      final chunks = await File(path).openRead(0, 8192).toList();
      return [for (final chunk in chunks) ...chunk];
    } catch (_) {
      return const [];
    }
  }

  /// Route a picker/Open With/Resume payload without ever turning
  /// a large file back into whole-file bytes.
  Future<void> _openPayload(
    PickedDocument doc, {
    int? initialPage,
  }) async {
    final header = doc.hasBytes
        ? doc.bytes!.take(8192).toList()
        : await _headerForPath(doc.path);
    final route = documentOpenRoute(
      name: doc.name,
      size: doc.size,
      mime: doc.mime,
      header: header,
      hasBytes: doc.hasBytes,
      hasPath: doc.hasPath,
    );
    if (!mounted) return;
    switch (route) {
      case DocumentOpenRoute.pdfFile:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(
              initialFilePath: doc.path,
              initialFileSize: doc.size,
              initialName: doc.name,
              initialPage: initialPage,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
      case DocumentOpenRoute.pdfBytes:
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(
              initialBytes: doc.bytes,
              initialName: doc.name,
              initialPage: initialPage,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
      case DocumentOpenRoute.largeOfficeBlocked:
        await showLargeOfficeMessage(context, doc.name);
      case DocumentOpenRoute.officeBytes:
      case DocumentOpenRoute.officeFileSmall:
        final bytes = doc.bytes ?? await File(doc.path!).readAsBytes();
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => OfficeReaderScreen(
              bytes: bytes,
              name: doc.name,
              initialPage: initialPage,
              originalPath: doc.uri.isNotEmpty ? doc.uri : doc.path,
            ),
          ),
        );
    }
  }

  Future<void> _openResume(ResumeInfo info) async {
    final file = info.file;
    if (file != null) {
      final size = info.size > 0 ? info.size : await file.length();
      await _openPayload(
        PickedDocument(
          name: info.name,
          uri: info.uri ?? '',
          path: file.path,
          size: size,
        ),
        initialPage: info.page,
      );
      return;
    }
    if (info.hasUri) {
      final doc = await readUriDocument(info.uri!);
      await _openPayload(doc, initialPage: info.page);
      return;
    }
    throw 'Previous file source is unavailable';
  }

  /// PDFs opened with SP Docs Pro from other apps (Android VIEW intent).
  /// Native side sends small files as bytes and large files as a
  /// streamed cache-file path: once via getInitialPdf on cold
  /// start, then via onPdfOpened while running.
  Future<void> _initOpenWith() async {
    _openWithChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPdfOpened') _openIncomingPdf(call.arguments);
      return null;
    });
    try {
      final initial =
          await _openWithChannel.invokeMethod<dynamic>('getInitialPdf');
      if (initial != null) _openIncomingPdf(initial);
    } catch (_) {
      // Channel absent (e.g. tests): normal startup.
    }
  }

  void _openIncomingPdf(dynamic data) {
    if (!mounted || data is! Map) return;
    final PickedDocument doc;
    try {
      doc = PickedDocument.fromMap(data);
    } catch (_) {
      return;
    }
    _incomingOpened = true;
    // Post-frame: getInitialPdf can reply before the first frame on
    // cold start, when pushing a route would be unsafe.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (doc.uri.startsWith('content://')) {
        await Library.rememberExternal(
          doc.name,
          doc.uri,
          doc.size,
          doc.isLarge ? null : doc.bytes,
        );
      }
      if (mounted) await _openPayload(doc);
    });
  }

  Future<void> _loadAccount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nickname = prefs.getString(_nicknameKey)?.trim();
      final photoPath = prefs.getString(_photoPathKey);
      if (!mounted) return;
      setState(() {
        if (nickname != null && nickname.isNotEmpty) _nickname = nickname;
        // Ignore a saved path whose file no longer exists.
        _photoPath =
            (photoPath != null && File(photoPath).existsSync())
                ? photoPath
                : null;
      });
    } catch (_) {
      // Defaults are fine if preferences cannot be read.
    }
  }

  ImageProvider? get _avatarImage {
    final path = _photoPath;
    if (path == null) return null;
    return FileImage(File(path));
  }

  Widget _avatar({double radius = 34}) {
    return CircleAvatar(
      radius: radius,
      backgroundColor: const Color(0xFFE9E2FF),
      backgroundImage: _avatarImage,
      child: _avatarImage == null
          ? Icon(Icons.person, size: radius, color: kPrimary)
          : null,
    );
  }

  void _selectTab(int index) {
    if (index == _tab) return;
    setState(() { _tab = index; if (index == 1) _toolsBuilt = true; });
    festivalReaderHomeActive.value = index == 0; // festival: Reader home tab only
    _celebrateShell(
      context,
      kind: index == 0 ? FeedbackKind.open : FeedbackKind.tap,
      message: index == 0 ? 'Reader' : 'Tools',
      big: false,
    );
  }

  Future<void> _pickPhoto() async {
    try {
      final picked = await pickImageWithPermission(
        context,
        source: ImageSource.gallery,
        imageQuality: 90,
      );
      if (picked == null || !mounted) return; // User cancelled.

      // Copy into app storage so the photo survives cache clean-ups;
      // the gallery original may not stay readable forever.
      final docs = await getApplicationDocumentsDirectory();
      final ext = picked.path.contains('.')
          ? picked.path.split('.').last.toLowerCase()
          : 'jpg';
      final dest = File('${docs.path}/account_avatar.$ext');
      await File(picked.path).copy(dest.path);
      // Evict any cached copy of a previous photo at the same path.
      await FileImage(dest).evict();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_photoPathKey, dest.path);
      if (!mounted) return;
      setState(() => _photoPath = dest.path);
      _celebrateShell(context, message: 'Photo updated');
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not set that photo. Try again.')),
      );
    }
  }

  Future<void> _removePhoto() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_photoPathKey);
      final path = _photoPath;
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
    } catch (_) {
      // Clearing the preference is what matters most.
    }
    if (!mounted) return;
    setState(() => _photoPath = null);
    _celebrateShell(context, kind: FeedbackKind.delete, message: 'Photo removed');
  }

  Future<void> _editNickname() async {
    final controller = TextEditingController(text: _nickname);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit nickname'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            labelText: 'Nickname',
            hintText: _defaultNickname,
          ),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    // Dispose after the dialog's exit animation finishes.
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    if (result == null || !mounted) return;
    final nickname = result.trim().isEmpty ? _defaultNickname : result.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_nicknameKey, nickname);
    } catch (_) {
      // Still show the new name for this session.
    }
    if (!mounted) return;
    setState(() => _nickname = nickname);
    _celebrateShell(context, kind: FeedbackKind.save, message: 'Nickname saved');
  }

  /// One pencil (top corner of the account box) opens all account
  /// editing inside: photo edit/delete + name edit.
  Future<void> _accountEditSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Edit account',
                  style: TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800, color: kInk)),
              const SizedBox(height: 10),
              ListTile(
                leading: const Icon(Icons.photo_library, color: kPrimary),
                title: const Text('Edit photo'),
                onTap: () => Navigator.pop(ctx, 'photo'),
              ),
              if (_photoPath != null)
                ListTile(
                  leading: const Icon(Icons.delete_outline,
                      color: Color(0xFFE63946)),
                  title: const Text('Delete photo'),
                  onTap: () => Navigator.pop(ctx, 'delete'),
                ),
              ListTile(
                leading: const Icon(Icons.edit, color: kPrimary),
                title: const Text('Edit name'),
                subtitle: Text(_nickname),
                onTap: () => Navigator.pop(ctx, 'name'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'photo') await _pickPhoto();
    if (choice == 'delete') await _removePhoto();
    if (choice == 'name') await _editNickname();
  }

  Future<void> _openPage(Widget page, FeedbackKind kind, String label) async {
    Navigator.of(context).pop(); // Close the end drawer.
    _celebrateShell(context, kind: kind, message: label);
    await Future<void>.delayed(const Duration(milliseconds: 380));
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => page),
    );
  }

  /// Support link opens directly in Instagram (or browser).
  Future<void> _openSupportLink(String name, String url) async {
    Navigator.of(context).pop(); // Close the end drawer.
    _celebrateShell(context, kind: FeedbackKind.select, message: name, big: false);
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      ok = false;
    }
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $name. Link: $url')),
      );
    }
  }

  Widget _drawerTile({
    required IconData icon,
    required Color color,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      child: ListTile(
        leading: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: color),
        ),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w700, color: kInk),
        ),
        subtitle: subtitle == null
            ? null
            : Text(subtitle, style: const TextStyle(color: kMuted)),
        trailing: const Icon(Icons.chevron_right, color: kMuted),
        onTap: onTap,
      ),
    );
  }

  Widget _drawerSection(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.2,
          color: kMuted,
        ),
      ),
    );
  }

  Widget _buildEndDrawer() {
    return Drawer(
      backgroundColor: kBg,
      child: PastelBackground(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              // Account: ONE box, photo + name together. A single
              // small pencil in the top corner opens editing inside.
              Container(
                margin: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFDCE9FF), Color(0xFFF1EAFE)],
                  ),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Stack(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                        children: [
                          _avatar(radius: 40),
                          const SizedBox(height: 10),
                          Text(
                            _nickname,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: kInk,
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'SP Docs Pro account',
                            style: TextStyle(color: kMuted),
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      right: 6,
                      top: 6,
                      child: IconButton(
                        tooltip: 'Edit account',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.edit,
                            size: 18, color: kPrimary),
                        onPressed: _accountEditSheet,
                      ),
                    ),
                  ],
                ),
              ),
              _drawerSection('APP'),
              _drawerTile(
                icon: Icons.lock,
                color: const Color(0xFF9B5DE5),
                title: 'Private Folder',
                subtitle: 'Files hidden inside the app',
                onTap: () => _openPage(
                  const PrivateFolderTool(),
                  FeedbackKind.lock,
                  'Private Folder',
                ),
              ),
              _drawerTile(
                icon: Icons.settings,
                color: const Color(0xFF5B8DEF),
                title: 'Settings',
                subtitle: 'Sound, animation, app lock and more',
                onTap: () => _openPage(
                  const SettingsPage(),
                  FeedbackKind.tap,
                  'Settings',
                ),
              ),
              _drawerSection('SUPPORT'),
              _drawerTile(
                icon: Icons.play_circle_outline,
                color: const Color(0xFFFF0000),
                title: 'Watch demo video',
                subtitle: '1-minute feature tour on YouTube',
                onTap: () => _openSupportLink(
                    'YouTube', 'https://youtube.com/shorts/D3V2ThAAchE'),
              ),
              _drawerTile(
                icon: Icons.camera_alt,
                color: const Color(0xFFF15BB5),
                title: 'Instagram support',
                subtitle: '@shubham.kumawat__',
                onTap: () => _openSupportLink('Instagram', _instagramUrl),
              ),
              _drawerTile(
                icon: Icons.email_outlined,
                color: const Color(0xFF00A884),
                title: 'Email support',
                subtitle: _supportEmail,
                onTap: () => _openSupportLink(
                  'Email',
                  'mailto:$_supportEmail?subject=SP%20Docs%20Pro%20support',
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  // Drawer footer fixed hai — watermark setting se nahi badlega.
                  child: Text(
                    'SP Docs Pro · SHUBHAM KUMAWAT',
                    style: const TextStyle(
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        // Top-left dark / light theme toggle (choice is saved).
        leading: ValueListenableBuilder<bool>(
          valueListenable: AppSettings.darkMode,
          builder: (_, dark, __) => IconButton(
            tooltip: dark ? 'Light theme' : 'Dark theme',
            icon: Icon(dark ? Icons.light_mode : Icons.dark_mode),
            onPressed: () {
              AppSettings.setDarkMode(!dark);
              _celebrateShell(context,
                  kind: FeedbackKind.tap,
                  message: dark ? 'Light theme' : 'Dark theme',
                  big: false);
            },
          ),
        ),
        title: const Text('SP Docs Pro'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: InkWell(
              onTap: () {
                _celebrateShell(
                  context,
                  kind: FeedbackKind.tap,
                  message: 'Account',
                  big: false,
                );
                _scaffoldKey.currentState?.openEndDrawer();
              },
              customBorder: const CircleBorder(),
              child: Tooltip(
                message: 'Account and menu',
                child: _avatar(radius: 19),
              ),
            ),
          ),
        ],
      ),
      endDrawer: _buildEndDrawer(),
      body: PastelBackground(
        child: IndexedStack(
          index: _tab,
          children: [
            // Reader is the default tab. Tools builds lazily on first
            // visit so cold start / WhatsApp open stays fast.
            // Festival theme rang sirf Reader home tab par; baki sab plain.
            ValueListenableBuilder<bool>(
              valueListenable: AppSettings.festivalOn,
              builder: (_, __, ___) => ValueListenableBuilder(
                valueListenable: festivalPreview,
                builder: (_, ____, _____) => Theme(
                  data: festivalTheme(Theme.of(context), activeFestival()),
                  child: ReaderDashboard(),
                ),
              ),
            ),
            if (_tab == 1 || _toolsBuilt) widget.tools else const SizedBox.shrink(),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: _selectTab,
        backgroundColor: Colors.white.withValues(alpha: 0.92),
        indicatorColor: const Color(0xFFE9E2FF),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book, color: kPrimary),
            label: 'Reader',
          ),
          NavigationDestination(
            icon: Icon(Icons.grid_view_outlined),
            selectedIcon: Icon(Icons.grid_view, color: kPrimary),
            label: 'Tools',
          ),
        ],
      ),
    );
  }
}
