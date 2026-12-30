import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// App ki saari settings, phone me save rehti hain (offline).
class AppSettings {
  static final watermarkOn = ValueNotifier<bool>(true);
  static final soundOn = ValueNotifier<bool>(true);
  static final animationOn = ValueNotifier<bool>(true);
  static final hindi = ValueNotifier<bool>(true);
  static final appLockOn = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      watermarkOn.value = p.getBool('watermark') ?? true;
      soundOn.value = p.getBool('sound') ?? true;
      animationOn.value = p.getBool('animation') ?? true;
      hindi.value = p.getBool('hindi') ?? true;
      appLockOn.value = p.getBool('appLock') ?? false;
    } catch (_) {}
  }

  static Future<void> _save(String key, bool v) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(key, v);
    } catch (_) {}
  }

  static void setWatermark(bool v) { watermarkOn.value = v; _save('watermark', v); }
  static void setSound(bool v) { soundOn.value = v; _save('sound', v); }
  static void setAnimation(bool v) { animationOn.value = v; _save('animation', v); }
  static void setHindi(bool v) { hindi.value = v; _save('hindi', v); }
  static void setAppLock(bool v) { appLockOn.value = v; _save('appLock', v); }

  /// Hindi / English label.
  static String t(String hi, String en) => hindi.value ? hi : en;
}
