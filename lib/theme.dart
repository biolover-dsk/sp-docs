import 'package:flutter/material.dart';

/// Halka pastel theme — black & white nahi, soft cream + lavender + rang.
const kBg = Color(0xFFFFF6EC);
const kBgLavender = Color(0xFFF1EAFE);
const kCard = Color(0xFFFFFFFF);
const kPrimary = Color(0xFF066CFF);
const kInk = Color(0xFF2D2440);
const kMuted = Color(0xFF7A7390);

/// Bundled Hindi font: Devanagari must never show as boxes/tofu,
/// even where the phone font lacks conjuncts (extracted Hindi text,
/// AI MCQ/summary, reflow, OCR results).
const kFontFallback = <String>['NotoSansDevanagari'];

final appTheme = ThemeData(
  useMaterial3: true,
  fontFamilyFallback: kFontFallback,
  // Every text style carries the Devanagari fallback; letterSpacing
  // stays 0 so matras/conjuncts are never pulled apart.
  textTheme: ThemeData.light().textTheme.apply(
        fontFamilyFallback: kFontFallback,
      ),
  brightness: Brightness.light,
  colorScheme: const ColorScheme.light(
    primary: kPrimary,
    secondary: Color(0xFF9B5DE5),
    tertiary: Color(0xFF00B4A2),
    surface: kCard,
    onSurface: kInk,
  ),
  scaffoldBackgroundColor: kBg,
  appBarTheme: const AppBarTheme(
    backgroundColor: Colors.transparent,
    foregroundColor: kInk,
    elevation: 0,
    titleTextStyle: TextStyle(
      fontFamilyFallback: kFontFallback,
      color: kInk,
      fontSize: 21,
      fontWeight: FontWeight.w800,
    ),
  ),
  cardTheme: CardThemeData(
    color: kCard,
    elevation: 2,
    shadowColor: const Color(0xFFE8DFF5),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      backgroundColor: kPrimary,
      foregroundColor: Colors.white,
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFamilyFallback: kFontFallback),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      foregroundColor: kPrimary,
      backgroundColor: const Color(0xFFEAF2FF),
      minimumSize: const Size.fromHeight(52),
      side: const BorderSide(color: Color(0xFFBFD7FF)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  ),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: const Color(0xFFF7F2FF),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    ),
  ),
  snackBarTheme: SnackBarThemeData(
    backgroundColor: const Color(0xFF3B2F5E),
    contentTextStyle: const TextStyle(color: Colors.white, fontFamilyFallback: kFontFallback),
    behavior: SnackBarBehavior.floating,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  ),
);

/// Dark theme: deep backdrop, light pastel cards stay readable
/// everywhere (no dark-on-dark text), reader pages stay white.
final appDarkTheme = appTheme.copyWith(
  brightness: Brightness.dark,
  scaffoldBackgroundColor: const Color(0xFF17131F),
  colorScheme: const ColorScheme.dark(
    primary: kPrimary,
    secondary: Color(0xFF9B5DE5),
    tertiary: Color(0xFF00B4A2),
    surface: Color(0xFFF4EFFA),
    onSurface: kInk,
  ),
  appBarTheme: const AppBarTheme(
    backgroundColor: Colors.transparent,
    foregroundColor: Colors.white,
    elevation: 0,
    titleTextStyle: TextStyle(
      fontFamilyFallback: kFontFallback,
      color: Colors.white,
      fontSize: 21,
      fontWeight: FontWeight.w800,
    ),
  ),
  textTheme: appTheme.textTheme.apply(bodyColor: kInk, displayColor: kInk),
);

/// Page ke peeche halka gradient (cream -> lavender -> mint).
class PastelBackground extends StatelessWidget {
  final Widget child;
  const PastelBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF17131F), Color(0xFF241C38), Color(0xFF12271F)]
              : const [
                  Color(0xFFFFF6EC),
                  Color(0xFFF1EAFE),
                  Color(0xFFE6FBF3)
                ],
        ),
      ),
      child: child,
    );
  }
}
