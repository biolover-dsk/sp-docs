import 'dart:async';
import 'package:flutter/material.dart';
import 'fast/native_bridge.dart';
import 'home.dart';
import 'reader.dart';
import 'shell.dart';
import 'feedback.dart';
import 'festival.dart';
import 'part8.dart';
import 'settings.dart';
import 'theme.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Widget _externalScreen(PdfInput input) {
  final reader = ReaderScreen(
    initialExternalUri: input.uri,
    initialFilePath: input.path,
    initialFileSize: input.size > 0 ? input.size : null,
    initialName: input.name,
    initialMime: input.mime,
    originalPath: input.uri ?? input.path,
  );
  return LockGate.sessionUnlocked ? reader : LockGate(child: reader);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = 96 << 20;
  PaintingBinding.instance.imageCache.maximumSize = 120;
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };

  Native.onExternalOpen = (input) {
    navigatorKey.currentState?.push(
      PageRouteBuilder<void>(
        pageBuilder: (_, __, ___) => _externalScreen(input),
        transitionDuration: Duration.zero,
      ),
    );
  };

  PdfInput? external;
  try {
    external = await Native.initialExternal();
  } catch (_) {
    external = null;
  }

  runZonedGuarded(
    () => runApp(PdfToolsApp(external: external)),
    (error, stack) {
      debugPrint('SP Docs Pro error: $error');
    },
  );

  unawaited(AppSettings.load());
  unawaited(SoundSettings.load());
}

class PdfToolsApp extends StatelessWidget {
  final PdfInput? external;
  const PdfToolsApp({super.key, this.external});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppSettings.darkMode,
      builder: (_, dark, __) => ValueListenableBuilder<bool>(
        valueListenable: AppSettings.festivalOn,
        builder: (_, ___, ____) => ValueListenableBuilder<FestivalKind?>(
          valueListenable: festivalPreview,
          builder: (_, _____, ______) => MaterialApp(
            navigatorKey: navigatorKey,
            title: 'SP Docs Pro',
            debugShowCheckedModeBanner: false,
            theme: appTheme,
            darkTheme: appDarkTheme,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            builder: (context, child) => DefaultTextStyle.merge(
              style: const TextStyle(
                  fontFamilyFallback: kFontFallback, letterSpacing: 0),
              child: child ?? const SizedBox.shrink(),
            ),
            home: external != null
                ? _externalScreen(external!)
                : const LockGate(
                    child: FestivalGate(child: MainShell(tools: Home()))),
          ),
        ),
      ),
    );
  }
}
