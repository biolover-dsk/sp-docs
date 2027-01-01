import 'dart:async';
import 'package:flutter/material.dart';
import 'home.dart';
import 'shell.dart';
import 'feedback.dart';
import 'festival.dart';
import 'part8.dart';
import 'settings.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap decoded-image memory: big PDF page bitmaps are the main OOM
  // risk on low-RAM phones. 48 MB is plenty for visible pages.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 96 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 120;
  await AppSettings.load();
  await SoundSettings.load();
  // Galti ho to app band na ho, aasan message dikhe.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  runZonedGuarded(
    () => runApp(const PdfToolsApp()),
    (error, stack) {
      debugPrint('SP Docs Pro error: $error');
    },
  );
}

class PdfToolsApp extends StatelessWidget {
  const PdfToolsApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppSettings.darkMode,
      builder: (_, dark, __) => ValueListenableBuilder<bool>(
      valueListenable: AppSettings.festivalOn,
      builder: (_, ___, ____) => ValueListenableBuilder<String?>(
      valueListenable: AppSettings.festivalPreview,
      builder: (_, _____, ______) => MaterialApp(
      title: 'SP Docs Pro',
      debugShowCheckedModeBanner: false,
      theme: festivalTheme(appTheme, activeFestival()),
      darkTheme: festivalTheme(appDarkTheme, activeFestival()),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      // Hindi/Devanagari fallback for every screen, dialogs included.
      builder: (context, child) => DefaultTextStyle.merge(
        style: const TextStyle(
            fontFamilyFallback: kFontFallback, letterSpacing: 0),
        child: child ?? const SizedBox.shrink(),
      ),
      home: const LockGate(child: FestivalGate(child: MainShell(tools: Home()))),
      ),
      ),
      ),
    );
  }
}
