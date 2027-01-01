import 'dart:convert';
import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'theme.dart';
import 'settings.dart';

/// Har action ka apna animation + sound:
/// lock = taala band, unlock = taala khula, save = tick,
/// split = ek doc se do, merge = do doc ek, delete = kachra,
/// compress = dabna, rotate = ghoomna, add, select, tap, error, success.
enum FeedbackKind {
  tap,
  select,
  add,
  success,
  save,
  split,
  merge,
  lock,
  unlock,
  delete,
  compress,
  rotate,
  error,
  open,
  scan,
  sign,
  print,
  star,
  folder,
  importFile,
  recycle,
  text,
  image,
  convert,
  watermark,
  annotate,
  edit,
  page,
}


/// Ek feature ki apni sound setting: on/off, volume, pitch, tone.
class SoundChoice {
  bool enabled;
  double volume; // 0..1
  double pitch; // playback rate 0.5..2 (neechi..oonchi awaaz)
  String tone; // 'default' = us feature ki apni sound, warna asset naam
  SoundChoice({this.enabled = true, this.volume = 1, this.pitch = 1, this.tone = 'default'});
  SoundChoice copy() => SoundChoice(enabled: enabled, volume: volume, pitch: pitch, tone: tone);
}

/// Settings > Sound: har feature ka sound alag adjust, profiles ke saath.
/// Sab phone me save rehta hai (offline).
class SoundSettings {
  static final ValueNotifier<bool> muted = ValueNotifier<bool>(false);
  static final masterVolume = ValueNotifier<double>(1);
  static final profile = ValueNotifier<String>('Default');
  static final version = ValueNotifier<int>(0); // UI refresh ke liye
  static final Map<FeedbackKind, SoundChoice> _choices = {
    for (final k in FeedbackKind.values) k: SoundChoice()
  };
  static const profiles = ['Default', 'Soft', 'Loud', 'Deep', 'Bright', 'Minimal', 'Custom'];
  static const tones = <String, String>{
    'default': 'Apni sound (default)',
    'pop': 'Soft pop',
    'click': 'Click',
    'tap': 'Tap',
    'select': 'Select tick',
    'success': 'Success chime',
    'save': 'Save tick',
    'error': 'Error buzz',
    'open': 'Open whoosh',
    'star': 'Star sparkle',
    'lock': 'Lock click',
    'unlock': 'Unlock click',
  };
  static SoundChoice of(FeedbackKind k) => _choices[k]!;
  static String label(FeedbackKind k) => switch (k) {
        FeedbackKind.tap => 'Tap',
        FeedbackKind.select => 'Select',
        FeedbackKind.add => 'Add',
        FeedbackKind.success => 'Success / Done',
        FeedbackKind.save => 'Save',
        FeedbackKind.split => 'Split PDF',
        FeedbackKind.merge => 'Merge PDF',
        FeedbackKind.lock => 'Lock',
        FeedbackKind.unlock => 'Unlock',
        FeedbackKind.delete => 'Delete',
        FeedbackKind.compress => 'Compress',
        FeedbackKind.rotate => 'Rotate',
        FeedbackKind.error => 'Error',
        FeedbackKind.open => 'Open file',
        FeedbackKind.scan => 'Scan / OCR',
        FeedbackKind.sign => 'Sign',
        FeedbackKind.print => 'Print',
        FeedbackKind.star => 'Favorite star',
        FeedbackKind.folder => 'Folder',
        FeedbackKind.importFile => 'Import',
        FeedbackKind.recycle => 'Recycle bin',
        FeedbackKind.text => 'Text / Read aloud',
        FeedbackKind.image => 'Image',
        FeedbackKind.convert => 'Convert',
        FeedbackKind.watermark => 'Watermark',
        FeedbackKind.annotate => 'Annotate / Pen',
        FeedbackKind.edit => 'Edit',
        FeedbackKind.page => 'Page change',
      };

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('soundSettingsV1');
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      masterVolume.value = (j['master'] as num?)?.toDouble().clamp(0, 1) ?? 1;
      profile.value = (j['profile'] as String?) ?? 'Default';
      final kinds = (j['kinds'] as Map<String, dynamic>?) ?? {};
      for (final k in FeedbackKind.values) {
        final v = kinds[k.name];
        if (v is List && v.length >= 4) {
          _choices[k] = SoundChoice(
            enabled: v[0] == true,
            volume: (v[1] as num).toDouble().clamp(0, 1),
            pitch: (v[2] as num).toDouble().clamp(0.5, 2),
            tone: v[3].toString(),
          );
        }
      }
      version.value++;
    } catch (_) {}
  }

  static Future<void> _save() async {
    version.value++;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('soundSettingsV1', jsonEncode({
        'master': masterVolume.value,
        'profile': profile.value,
        'kinds': {
          for (final k in FeedbackKind.values)
            k.name: [of(k).enabled, of(k).volume, of(k).pitch, of(k).tone]
        },
      }));
    } catch (_) {}
  }

  static void setMaster(double v, {bool save = true}) {
    masterVolume.value = v.clamp(0, 1);
    if (save) _save();
  }
  static void update(FeedbackKind k, void Function(SoundChoice) fn,
      {bool save = true}) {
    fn(of(k));
    if (profile.value != 'Custom') profile.value = 'Custom';
    if (save) _save();
  }

  static void applyProfile(String name) {
    profile.value = name;
    const keepOn = {FeedbackKind.tap, FeedbackKind.select, FeedbackKind.save,
      FeedbackKind.success, FeedbackKind.error};
    for (final k in FeedbackKind.values) {
      final c = of(k);
      c.tone = 'default';
      switch (name) {
        case 'Soft': c.enabled = true; c.volume = 0.4; c.pitch = 0.9; masterVolume.value = 0.8;
        case 'Loud': c.enabled = true; c.volume = 1; c.pitch = 1.05; masterVolume.value = 1;
        case 'Deep': c.enabled = true; c.volume = 0.9; c.pitch = 0.65; masterVolume.value = 1;
        case 'Bright': c.enabled = true; c.volume = 0.85; c.pitch = 1.45; masterVolume.value = 0.95;
        case 'Minimal': c.enabled = keepOn.contains(k); c.volume = 0.5; c.pitch = 1; masterVolume.value = 0.8;
        default: c.enabled = true; c.volume = 1; c.pitch = 1; masterVolume.value = 1;
      }
    }
    _save();
  }

  static void resetAll() => applyProfile('Default');
}

final _player = AudioPlayer();

Future<void> playFeedbackSound(FeedbackKind kind, {bool preview = false}) async {
  final c = SoundSettings.of(kind);
  if (!preview && (SoundSettings.muted.value || !AppSettings.soundOn.value || !c.enabled)) return;
  try {
    final asset = c.tone != 'default'
        ? c.tone
        : (kind == FeedbackKind.importFile ? 'import' : kind.name);
    await _player.stop();
    await _player.setVolume((SoundSettings.masterVolume.value * c.volume).clamp(0, 1));
    await _player.setPlaybackRate(c.pitch.clamp(0.5, 2));
    await _player.play(AssetSource('sounds/$asset.ogg'));
  } catch (_) {
    // Sound na chale to app rukna nahi chahiye.
  }
}

/// Settings > Sound folder: tap karne par ye alag screen khulti hai,
/// saari sound settings isi ke andar hain (Settings list me inline nahi).
class SoundSettingsPage extends StatelessWidget {
  const SoundSettingsPage({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sound')),
      body: PastelBackground(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: AppSettings.soundOn,
              builder: (_, on, __) => Card(
                child: SwitchListTile(
                  secondary: const Icon(Icons.volume_up, color: kPrimary),
                  title: const Text('Sound',
                      style: TextStyle(
                          fontWeight: FontWeight.w700, color: kInk)),
                  subtitle: const Text('Light sound on every action'),
                  value: on,
                  onChanged: (x) {
                    AppSettings.setSound(x);
                    if (x) playFeedbackSound(FeedbackKind.tap, preview: true);
                  },
                ),
              ),
            ),
            const SoundSettingsSection(),
          ],
        ),
      ),
    );
  }
}

/// Sound screen ke andar ka poora section: profile, master volume, aur
/// har feature ke liye on/off + volume + pitch + tone + preview.
class SoundSettingsSection extends StatelessWidget {
  const SoundSettingsSection({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: SoundSettings.version,
      builder: (_, __, ___) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Row(children: [
              Icon(Icons.graphic_eq, color: kPrimary),
              SizedBox(width: 8),
              Text('Har feature ka sound', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: kInk)),
            ]),
            const SizedBox(height: 4),
            const Text('Har feature ka sound alag set karo: volume, pitch (neechi/oonchi awaaz), tone. Play dabakar sun lo.'),
            const SizedBox(height: 12),
            const Text('Profile', style: TextStyle(fontWeight: FontWeight.w700, color: kInk)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final name in SoundSettings.profiles)
                ChoiceChip(
                  label: Text(name),
                  selected: SoundSettings.profile.value == name,
                  onSelected: name == 'Custom'
                      ? null
                      : (_) {
                          SoundSettings.applyProfile(name);
                          playFeedbackSound(FeedbackKind.success, preview: true);
                        },
                ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              const Icon(Icons.volume_down, color: kMuted),
              Expanded(child: Slider(
                value: SoundSettings.masterVolume.value,
                onChanged: (v) => SoundSettings.setMaster(v, save: false),
                onChangeEnd: (_) { SoundSettings.setMaster(SoundSettings.masterVolume.value); playFeedbackSound(FeedbackKind.tap, preview: true); },
              )),
              const Icon(Icons.volume_up, color: kMuted),
              SizedBox(width: 44, child: Text('${(SoundSettings.masterVolume.value * 100).round()}%')),
            ]),
            const Text('Master volume (sab sounds par)', style: TextStyle(color: kMuted, fontSize: 12)),
            const Divider(height: 28),
            for (final k in FeedbackKind.values) _SoundRow(kind: k),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                SoundSettings.resetAll();
                playFeedbackSound(FeedbackKind.success, preview: true);
              },
              icon: const Icon(Icons.restart_alt),
              label: const Text('Sab sound reset karo'),
            ),
          ]),
        ),
      ),
    );
  }
}

class _SoundRow extends StatelessWidget {
  final FeedbackKind kind;
  const _SoundRow({required this.kind});
  @override
  Widget build(BuildContext context) {
    final c = SoundSettings.of(kind);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: IconButton(
        tooltip: 'Sun lo (preview)',
        icon: const Icon(Icons.play_circle_fill, color: kPrimary),
        onPressed: () => playFeedbackSound(kind, preview: true),
      ),
      title: Text(SoundSettings.label(kind),
          style: const TextStyle(fontWeight: FontWeight.w700, color: kInk)),
      subtitle: Text(c.enabled
          ? 'Volume ${(c.volume * 100).round()}% · Pitch ${c.pitch.toStringAsFixed(2)}x · ${SoundSettings.tones[c.tone] ?? c.tone}'
          : 'Band hai'),
      trailing: Switch(
        value: c.enabled,
        onChanged: (v) => SoundSettings.update(kind, (x) => x.enabled = v),
      ),
      children: [
        Row(children: [
          const SizedBox(width: 84, child: Text('Volume')),
          Expanded(child: Slider(
            value: c.volume,
            onChanged: (v) => SoundSettings.update(kind, (x) => x.volume = v, save: false),
            onChangeEnd: (_) { SoundSettings.update(kind, (_) {}); playFeedbackSound(kind, preview: true); },
          )),
          SizedBox(width: 44, child: Text('${(c.volume * 100).round()}%')),
        ]),
        Row(children: [
          const SizedBox(width: 84, child: Text('Pitch')),
          Expanded(child: Slider(
            value: c.pitch, min: 0.5, max: 2,
            onChanged: (v) => SoundSettings.update(kind, (x) => x.pitch = v, save: false),
            onChangeEnd: (_) { SoundSettings.update(kind, (_) {}); playFeedbackSound(kind, preview: true); },
          )),
          SizedBox(width: 44, child: Text('${c.pitch.toStringAsFixed(2)}x')),
        ]),
        Row(children: [
          const SizedBox(width: 84, child: Text('Tone')),
          Expanded(child: DropdownButton<String>(
            value: SoundSettings.tones.containsKey(c.tone) ? c.tone : 'default',
            isExpanded: true,
            items: [
              for (final e in SoundSettings.tones.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) {
              if (v == null) return;
              SoundSettings.update(kind, (x) => x.tone = v);
              playFeedbackSound(kind, preview: true);
            },
          )),
        ]),
        const SizedBox(height: 6),
      ],
    );
  }
}


class _Spec {
  final IconData icon;
  final Color color;
  final String label;
  const _Spec(this.icon, this.color, this.label);
}

const _specs = <FeedbackKind, _Spec>{
  FeedbackKind.tap: _Spec(Icons.touch_app, Color(0xFF066CFF), ''),
  FeedbackKind.select: _Spec(Icons.check_circle, Color(0xFF00B4A2), 'Selected'),
  FeedbackKind.add: _Spec(Icons.add_circle, Color(0xFF00B4A2), 'Added'),
  FeedbackKind.success: _Spec(Icons.celebration, Color(0xFF9B5DE5), 'Done!'),
  FeedbackKind.save: _Spec(Icons.check_circle, Color(0xFF2EBA6B), 'Saved'),
  FeedbackKind.split: _Spec(Icons.call_split, Color(0xFF066CFF), 'Split done'),
  FeedbackKind.merge: _Spec(Icons.merge, Color(0xFF9B5DE5), 'Merged'),
  FeedbackKind.lock: _Spec(Icons.lock, Color(0xFFF15BB5), 'Locked'),
  FeedbackKind.unlock: _Spec(Icons.lock_open, Color(0xFF00B4A2), 'Unlocked'),
  FeedbackKind.delete: _Spec(Icons.delete, Color(0xFFF15BB5), 'Removed'),
  FeedbackKind.compress: _Spec(Icons.compress, Color(0xFFFF8A3D), 'Compressed'),
  FeedbackKind.rotate: _Spec(Icons.rotate_right, Color(0xFF5B8DEF), 'Rotated'),
  FeedbackKind.error: _Spec(Icons.error, Color(0xFFE63946), 'Something went wrong'),
  FeedbackKind.open: _Spec(Icons.folder_open, Color(0xFF066CFF), 'Opening'),
  FeedbackKind.scan: _Spec(Icons.document_scanner, Color(0xFF00B4A2), 'Scan'),
  FeedbackKind.sign: _Spec(Icons.gesture, Color(0xFFF15BB5), 'Sign'),
  FeedbackKind.print: _Spec(Icons.print, Color(0xFF5B8DEF), 'Print'),
  FeedbackKind.star: _Spec(Icons.star, Color(0xFFFFB703), 'Favorite'),
  FeedbackKind.folder: _Spec(Icons.folder, Color(0xFFFFB703), 'Folder'),
  FeedbackKind.importFile: _Spec(Icons.file_download, Color(0xFF00B4A2), 'Import'),
  FeedbackKind.recycle: _Spec(Icons.recycling, Color(0xFF2EBA6B), 'Recycle bin'),
  FeedbackKind.text: _Spec(Icons.text_fields, Color(0xFFFF8A3D), 'Text'),
  FeedbackKind.image: _Spec(Icons.image, Color(0xFF2EBA6B), 'Image'),
  FeedbackKind.convert: _Spec(Icons.swap_horiz, Color(0xFF9B5DE5), 'Convert'),
  FeedbackKind.watermark: _Spec(Icons.water_drop, Color(0xFF00A8E8), 'Watermark'),
  FeedbackKind.annotate: _Spec(Icons.draw, Color(0xFF9B5DE5), 'Annotate'),
  FeedbackKind.edit: _Spec(Icons.edit, Color(0xFF066CFF), 'Edit'),
  FeedbackKind.page: _Spec(Icons.description, Color(0xFF5B8DEF), 'Pages'),
};

/// Chhota animated overlay dikhata hai aur usi style ki sound bajata hai.
/// [big] false = sirf sound (tap/select jaisi chhoti cheezon ke liye).
void showActionFeedback(
  BuildContext context,
  FeedbackKind kind, {
  String? message,
  bool big = true,
}) {
  playFeedbackSound(kind);
  if (!big || !AppSettings.animationOn.value) return;
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) return;
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _FeedbackOverlay(
      kind: kind,
      message: message ?? _specs[kind]!.label,
      onDone: () => entry.remove(),
    ),
  );
  overlay.insert(entry);
}

class _FeedbackOverlay extends StatefulWidget {
  final FeedbackKind kind;
  final String message;
  final VoidCallback onDone;
  const _FeedbackOverlay({
    required this.kind,
    required this.message,
    required this.onDone,
  });

  @override
  State<_FeedbackOverlay> createState() => _FeedbackOverlayState();
}

class _FeedbackOverlayState extends State<_FeedbackOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 560),
    )..forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = _specs[widget.kind]!;
    return IgnorePointer(
      child: Center(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = _c.value;
            // Aana: elastic bounce, jaana: fade.
            final appear = Curves.elasticOut.transform(math.min(t / 0.55, 1.0));
            final fade = t < 0.75 ? 1.0 : 1.0 - (t - 0.75) / 0.25;
            double rotation = 0;
            double squeezeX = 1, squeezeY = 1;
            double dx = 0, dy = 0;
            switch (widget.kind) {
              case FeedbackKind.rotate:
                rotation = t * math.pi * 2;
                break;
              case FeedbackKind.unlock:
                rotation = -0.35 * math.sin(t * math.pi);
                break;
              case FeedbackKind.lock:
                dy = 10 * (1 - Curves.bounceOut.transform(t));
                break;
              case FeedbackKind.compress:
                squeezeX = 1 - 0.35 * math.sin(t * math.pi);
                squeezeY = 1 - 0.2 * math.sin(t * math.pi);
                break;
              case FeedbackKind.delete:
                dy = 26 * t * t;
                rotation = 0.25 * t;
                break;
              case FeedbackKind.error:
                dx = 8 * math.sin(t * math.pi * 6) * (1 - t);
                break;
              case FeedbackKind.split:
                dx = 0; // do doc alag hote hue neeche dikhte hain
                break;
              default:
                break;
            }
            return Opacity(
              opacity: fade.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(dx, dy),
                child: Transform.scale(
                  scale: 0.4 + 0.6 * appear,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 26, vertical: 20),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.95),
                      borderRadius: BorderRadius.circular(26),
                      boxShadow: [
                        BoxShadow(
                          color: spec.color.withValues(alpha: 0.35),
                          blurRadius: 24,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.kind == FeedbackKind.split ||
                            widget.kind == FeedbackKind.merge)
                          _TwoDocs(
                            color: spec.color,
                            t: t,
                            apart: widget.kind == FeedbackKind.split,
                          )
                        else
                          Transform.rotate(
                            angle: rotation,
                            child: Transform.scale(
                              scaleX: squeezeX,
                              scaleY: squeezeY,
                              child: Container(
                                width: 72,
                                height: 72,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(colors: [
                                    spec.color,
                                    spec.color.withValues(alpha: 0.55),
                                  ]),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(spec.icon,
                                    color: Colors.white, size: 40),
                              ),
                            ),
                          ),
                        if (widget.message.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Text(
                            widget.message,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF2D2440),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Split: do doc alag hote hue. Merge: do doc milte hue.
class _TwoDocs extends StatelessWidget {
  final Color color;
  final double t;
  final bool apart;
  const _TwoDocs({required this.color, required this.t, required this.apart});

  @override
  Widget build(BuildContext context) {
    final p = Curves.easeOut.transform(t.clamp(0.0, 1.0));
    final gap = apart ? 4 + 26 * p : 30 - 26 * p;
    Widget doc() => Container(
          width: 34,
          height: 46,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: color, width: 2.5),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Center(
            child: Text('PDF',
                style: TextStyle(
                    fontSize: 9, fontWeight: FontWeight.w900, color: color)),
          ),
        );
    return SizedBox(
      width: 110,
      height: 56,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.translate(
              offset: Offset(-gap / 2 - 10, 0),
              child: Transform.rotate(angle: -0.12 * p, child: doc())),
          Transform.translate(
              offset: Offset(gap / 2 + 10, 0),
              child: Transform.rotate(angle: 0.12 * p, child: doc())),
        ],
      ),
    );
  }
}
