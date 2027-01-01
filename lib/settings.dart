import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App settings, saved on the phone (offline). UI language is English.
class AppSettings {
  static const defaultWatermarkText = 'SHUBHAM KUMAWAT';
  static final watermarkOn = ValueNotifier<bool>(true);
  static final watermarkText = ValueNotifier<String>(defaultWatermarkText);
  static final soundOn = ValueNotifier<bool>(true);
  static final animationOn = ValueNotifier<bool>(true);

  /// Kept for compatibility; the UI is English-only, so this stays false
  /// and there is no language toggle in Settings.
  static final hindi = ValueNotifier<bool>(false);
  static final appLockOn = ValueNotifier<bool>(false);
  static final darkMode = ValueNotifier<bool>(false);
  static final festivalOn = ValueNotifier<bool>(true);
  static final festivalPreview = ValueNotifier<String?>(null);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      watermarkOn.value = p.getBool('watermark') ?? true;
      final wm = (p.getString('watermarkText') ?? '').trim();
      watermarkText.value = wm.isEmpty ? defaultWatermarkText : wm;
      soundOn.value = p.getBool('sound') ?? true;
      animationOn.value = p.getBool('animation') ?? true;
      hindi.value = false; // English UI (ignore any old saved value)
      appLockOn.value = p.getBool('appLock') ?? false;
      darkMode.value = p.getBool('darkMode') ?? false;
      festivalOn.value = p.getBool('festivalTheme') ?? true;
    } catch (_) {}
  }

  static Future<void> _save(String key, bool v) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(key, v);
    } catch (_) {}
  }

  static void setWatermark(bool v) { watermarkOn.value = v; _save('watermark', v); }
  static Future<void> setWatermarkText(String v) async {
    final text = v.trim().isEmpty ? defaultWatermarkText : v.trim();
    watermarkText.value = text;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('watermarkText', text);
    } catch (_) {}
  }
  static void setSound(bool v) { soundOn.value = v; _save('sound', v); }
  static void setAnimation(bool v) { animationOn.value = v; _save('animation', v); }
  static void setHindi(bool v) { hindi.value = false; _save('hindi', false); }
  static void setAppLock(bool v) { appLockOn.value = v; _save('appLock', v); }
  static void setDarkMode(bool v) { darkMode.value = v; _save('darkMode', v); }
  static void setFestival(bool v) { festivalOn.value = v; _save('festivalTheme', v); }
  static void setFestivalPreview(String? v) { festivalPreview.value = v; }

  /// English label (the Hindi argument is ignored; UI is English-only).
  static String t(String hi, String en) => en;
}
