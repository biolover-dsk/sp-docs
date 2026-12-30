import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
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

class SoundSettings {
  static final ValueNotifier<bool> muted = ValueNotifier<bool>(false);
}

final _player = AudioPlayer();

Future<void> playFeedbackSound(FeedbackKind kind) async {
  if (SoundSettings.muted.value || !AppSettings.soundOn.value) return;
  try {
    await _player.stop();
    await _player.play(AssetSource('sounds/${kind == FeedbackKind.importFile ? 'import' : kind.name}.wav'));
  } catch (_) {
    // Sound na chale to app rukna nahi chahiye.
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
  FeedbackKind.select: _Spec(Icons.check_circle, Color(0xFF00B4A2), 'Chuna gaya'),
  FeedbackKind.add: _Spec(Icons.add_circle, Color(0xFF00B4A2), 'Add ho gaya'),
  FeedbackKind.success: _Spec(Icons.celebration, Color(0xFF9B5DE5), 'Ho gaya!'),
  FeedbackKind.save: _Spec(Icons.check_circle, Color(0xFF2EBA6B), 'Save ho gaya'),
  FeedbackKind.split: _Spec(Icons.call_split, Color(0xFF066CFF), 'Split ho gaya'),
  FeedbackKind.merge: _Spec(Icons.merge, Color(0xFF9B5DE5), 'Merge ho gaya'),
  FeedbackKind.lock: _Spec(Icons.lock, Color(0xFFF15BB5), 'Lock ho gaya'),
  FeedbackKind.unlock: _Spec(Icons.lock_open, Color(0xFF00B4A2), 'Unlock ho gaya'),
  FeedbackKind.delete: _Spec(Icons.delete, Color(0xFFF15BB5), 'Hata diya'),
  FeedbackKind.compress: _Spec(Icons.compress, Color(0xFFFF8A3D), 'Compress ho gaya'),
  FeedbackKind.rotate: _Spec(Icons.rotate_right, Color(0xFF5B8DEF), 'Rotate ho gaya'),
  FeedbackKind.error: _Spec(Icons.error, Color(0xFFE63946), 'Kuch gadbad hui'),
  FeedbackKind.open: _Spec(Icons.folder_open, Color(0xFF066CFF), 'Khul raha hai'),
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
