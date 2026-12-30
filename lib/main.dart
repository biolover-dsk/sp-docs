import 'dart:async';
import 'package:flutter/material.dart';
import 'home.dart';
import 'shell.dart';
import 'part8.dart';
import 'settings.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppSettings.load();
  // Galti ho to app band na ho, aasan message dikhe.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  runZonedGuarded(
    () => runApp(const PdfToolsApp()),
    (error, stack) {
      debugPrint('SP Docs error: $error');
    },
  );
}

class PdfToolsApp extends StatelessWidget {
  const PdfToolsApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SP Docs',
      debugShowCheckedModeBanner: false,
      theme: appTheme,
      home: const LockGate(child: MainShell(tools: Home())),
    );
  }
}
