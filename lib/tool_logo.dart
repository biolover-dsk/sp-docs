import 'package:flutter/material.dart';

/// Har tool ka apna logo: chhoti document drawing + badge + nishan.
/// Split = ek PDF se do PDF, Merge = do PDF se ek PDF, aise hi sab.
enum LogoKind {
  wordToPdf, pdfToWord, imageToPdf, scan, textToPdf, pdfToImage, longImage,
  excelToPdf, editText, addText, annotate, sign, watermark, pageNumbers,
  rotate, split, merge, managePages, deletePages, compress, lock, unlock,
  recent, favorite, folder, importFile, recycle, printDoc,
  ocr, readAloud, batch, privateFolder, settings,
}

class ToolLogo extends StatelessWidget {
  final LogoKind kind;
  final Color color;
  const ToolLogo({super.key, required this.kind, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withValues(alpha: .95), color.withValues(alpha: .55)],
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(color: color.withValues(alpha: .35), blurRadius: 8, offset: const Offset(0, 3)),
        ],
      ),
      child: CustomPaint(painter: _LogoPainter(kind, color)),
    );
  }
}

class _LogoPainter extends CustomPainter {
  final LogoKind kind;
  final Color color;
  _LogoPainter(this.kind, this.color);

  void doc(Canvas c, Rect r, String label, Color labelColor) {
    final paint = Paint()..color = Colors.white;
    final path = Path()
      ..moveTo(r.left, r.top)
      ..lineTo(r.right - 7, r.top)
      ..lineTo(r.right, r.top + 7)
      ..lineTo(r.right, r.bottom)
      ..lineTo(r.left, r.bottom)
      ..close();
    c.drawPath(path, paint);
    // folded corner
    final fold = Path()
      ..moveTo(r.right - 7, r.top)
      ..lineTo(r.right, r.top + 7)
      ..lineTo(r.right - 7, r.top + 7)
      ..close();
    c.drawPath(fold, Paint()..color = Colors.black26);
    // lines
    final line = Paint()
      ..color = Colors.black26
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i < 3; i++) {
      final y = r.top + 11 + i * 4.5;
      if (y < r.bottom - 9) {
        c.drawLine(Offset(r.left + 3.5, y), Offset(r.right - 3.5, y), line);
      }
    }
    // label badge
    final badge = RRect.fromRectAndRadius(
      Rect.fromLTWH(r.left + 2, r.bottom - 9, r.width - 4, 7.5),
      const Radius.circular(2),
    );
    c.drawRRect(badge, Paint()..color = labelColor);
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(color: Colors.white, fontSize: 5.2, fontWeight: FontWeight.w800, height: 1),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, Offset(r.center.dx - tp.width / 2, r.bottom - 8.2));
  }

  void arrow(Canvas c, Offset a, Offset b) {
    final p = Paint()
      ..color = Colors.white
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    c.drawLine(a, b, p);
    final dir = (b - a);
    final len = dir.distance;
    final u = dir / len;
    final n = Offset(-u.dy, u.dx);
    c.drawLine(b, b - u * 5 + n * 3.2, p);
    c.drawLine(b, b - u * 5 - n * 3.2, p);
  }

  void icon(Canvas c, IconData ic, Offset center, double size, [Color col = Colors.white]) {
    final tp = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(ic.codePoint),
        style: TextStyle(fontFamily: ic.fontFamily, package: ic.fontPackage, fontSize: size, color: col),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, center - Offset(tp.width / 2, tp.height / 2));
  }

  @override
  void paint(Canvas c, Size s) {
    const red = Color(0xFFE53935);
    const blue = Color(0xFF1565C0);
    const green = Color(0xFF2E7D32);
    switch (kind) {
      case LogoKind.split:
        // Ek PDF (upar) -> do PDF (neeche)
        doc(c, const Rect.fromLTWH(19, 4, 18, 22), 'PDF', red);
        arrow(c, const Offset(24, 28), const Offset(14, 36));
        arrow(c, const Offset(32, 28), const Offset(42, 36));
        doc(c, const Rect.fromLTWH(4, 36, 16, 17), 'PDF', red);
        doc(c, const Rect.fromLTWH(36, 36, 16, 17), 'PDF', red);
      case LogoKind.merge:
        // Do PDF (upar) -> ek PDF (neeche)
        doc(c, const Rect.fromLTWH(4, 3, 16, 17), 'PDF', red);
        doc(c, const Rect.fromLTWH(36, 3, 16, 17), 'PDF', red);
        arrow(c, const Offset(14, 22), const Offset(24, 30));
        arrow(c, const Offset(42, 22), const Offset(32, 30));
        doc(c, const Rect.fromLTWH(19, 31, 18, 22), 'PDF', red);
      case LogoKind.wordToPdf:
        doc(c, const Rect.fromLTWH(5, 12, 19, 26), 'W', blue);
        arrow(c, const Offset(26, 25), const Offset(33, 25));
        doc(c, const Rect.fromLTWH(35, 12, 17, 26), 'PDF', red);
      case LogoKind.pdfToWord:
        doc(c, const Rect.fromLTWH(5, 12, 17, 26), 'PDF', red);
        arrow(c, const Offset(24, 25), const Offset(31, 25));
        doc(c, const Rect.fromLTWH(33, 12, 19, 26), 'W', blue);
      case LogoKind.excelToPdf:
        doc(c, const Rect.fromLTWH(5, 12, 19, 26), 'X', green);
        arrow(c, const Offset(26, 25), const Offset(33, 25));
        doc(c, const Rect.fromLTWH(35, 12, 17, 26), 'PDF', red);
      case LogoKind.imageToPdf:
        // Photo -> PDF
        c.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(4, 14, 22, 20), const Radius.circular(3)),
          Paint()..color = Colors.white,
        );
        c.drawCircle(const Offset(11, 20), 2.6, Paint()..color = Colors.orange);
        final mtn = Path()
          ..moveTo(5, 33)..lineTo(13, 24)..lineTo(18, 29)..lineTo(21, 26)..lineTo(25, 33)..close();
        c.drawPath(mtn, Paint()..color = green);
        arrow(c, const Offset(28, 25), const Offset(34, 25));
        doc(c, const Rect.fromLTWH(36, 12, 17, 26), 'PDF', red);
      case LogoKind.pdfToImage:
        doc(c, const Rect.fromLTWH(4, 12, 17, 26), 'PDF', red);
        arrow(c, const Offset(23, 25), const Offset(29, 25));
        c.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(31, 14, 22, 20), const Radius.circular(3)),
          Paint()..color = Colors.white,
        );
        c.drawCircle(const Offset(38, 20), 2.6, Paint()..color = Colors.orange);
        final mtn = Path()
          ..moveTo(32, 33)..lineTo(40, 24)..lineTo(45, 29)..lineTo(48, 26)..lineTo(52, 33)..close();
        c.drawPath(mtn, Paint()..color = green);
      case LogoKind.longImage:
        doc(c, const Rect.fromLTWH(8, 6, 16, 24), 'PDF', red);
        arrow(c, const Offset(27, 18), const Offset(33, 18));
        c.drawRRect(
          RRect.fromRectAndRadius(const Rect.fromLTWH(37, 4, 13, 48), const Radius.circular(3)),
          Paint()..color = Colors.white,
        );
        c.drawCircle(const Offset(43.5, 12), 2.4, Paint()..color = Colors.orange);
        final mtn = Path()
          ..moveTo(38, 30)..lineTo(43, 20)..lineTo(49, 30)..close();
        c.drawPath(mtn, Paint()..color = green);
      case LogoKind.scan:
        doc(c, const Rect.fromLTWH(18, 10, 20, 30), 'PDF', red);
        final p = Paint()
          ..color = Colors.white
          ..strokeWidth = 2.6
          ..style = PaintingStyle.stroke;
        for (final corner in [
          [const Offset(8, 16), const Offset(8, 8), const Offset(16, 8)],
          [const Offset(40, 8), const Offset(48, 8), const Offset(48, 16)],
          [const Offset(48, 40), const Offset(48, 48), const Offset(40, 48)],
          [const Offset(16, 48), const Offset(8, 48), const Offset(8, 40)],
        ]) {
          final path = Path()..moveTo(corner[0].dx, corner[0].dy);
          path.lineTo(corner[1].dx, corner[1].dy);
          path.lineTo(corner[2].dx, corner[2].dy);
          c.drawPath(path, p);
        }
        c.drawLine(const Offset(12, 28), const Offset(44, 28),
            Paint()..color = Colors.lightGreenAccent..strokeWidth = 2);
      case LogoKind.textToPdf:
        icon(c, Icons.text_fields, const Offset(15, 25), 24);
        arrow(c, const Offset(27, 25), const Offset(33, 25));
        doc(c, const Rect.fromLTWH(35, 12, 17, 26), 'PDF', red);
      case LogoKind.editText:
        doc(c, const Rect.fromLTWH(12, 8, 24, 34), 'PDF', red);
        icon(c, Icons.edit, const Offset(42, 40), 22, Colors.amber);
      case LogoKind.addText:
        doc(c, const Rect.fromLTWH(10, 8, 24, 34), 'PDF', red);
        icon(c, Icons.text_fields, const Offset(43, 22), 20);
        icon(c, Icons.add_circle, const Offset(43, 40), 18, Colors.lightGreenAccent);
      case LogoKind.annotate:
        doc(c, const Rect.fromLTWH(10, 8, 24, 34), 'PDF', red);
        icon(c, Icons.draw, const Offset(42, 38), 24, Colors.amber);
      case LogoKind.sign:
        doc(c, const Rect.fromLTWH(12, 6, 26, 36), 'PDF', red);
        final sig = Path()
          ..moveTo(16, 34)
          ..cubicTo(20, 26, 24, 40, 28, 32)
          ..cubicTo(31, 27, 33, 36, 37, 33);
        c.drawPath(sig, Paint()
          ..color = blue..strokeWidth = 2..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
        icon(c, Icons.gesture, const Offset(45, 44), 16, Colors.pinkAccent);
      case LogoKind.watermark:
        doc(c, const Rect.fromLTWH(14, 7, 28, 38), 'PDF', red);
        c.save();
        c.translate(28, 26);
        c.rotate(-0.6);
        final tp = TextPainter(
          text: const TextSpan(
            text: 'SHUBHAM',
            style: TextStyle(color: Colors.black38, fontSize: 7, fontWeight: FontWeight.w900),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(c, Offset(-tp.width / 2, -tp.height / 2));
        c.restore();
        icon(c, Icons.water_drop, const Offset(46, 12), 16, Colors.cyanAccent);
      case LogoKind.pageNumbers:
        doc(c, const Rect.fromLTWH(14, 7, 28, 38), 'PDF', red);
        c.drawCircle(const Offset(42, 42), 9, Paint()..color = Colors.orange);
        final tp = TextPainter(
          text: const TextSpan(text: '1', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(c, Offset(42 - tp.width / 2, 42 - tp.height / 2));
      case LogoKind.rotate:
        doc(c, const Rect.fromLTWH(17, 13, 22, 30), 'PDF', red);
        icon(c, Icons.rotate_right, const Offset(44, 14), 20, Colors.amber);
      case LogoKind.managePages:
        doc(c, const Rect.fromLTWH(6, 8, 17, 22), 'PDF', red);
        doc(c, const Rect.fromLTWH(27, 8, 17, 22), 'PDF', red);
        doc(c, const Rect.fromLTWH(6, 33, 17, 20), 'PDF', red);
        doc(c, const Rect.fromLTWH(27, 33, 17, 20), 'PDF', red);
      case LogoKind.deletePages:
        doc(c, const Rect.fromLTWH(12, 8, 24, 34), 'PDF', red);
        icon(c, Icons.delete, const Offset(43, 40), 22, Colors.redAccent);
      case LogoKind.compress:
        doc(c, const Rect.fromLTWH(17, 10, 22, 32), 'PDF', red);
        arrow(c, const Offset(6, 16), const Offset(14, 23));
        arrow(c, const Offset(50, 16), const Offset(42, 23));
        arrow(c, const Offset(6, 40), const Offset(14, 33));
        arrow(c, const Offset(50, 40), const Offset(42, 33));
      case LogoKind.lock:
        doc(c, const Rect.fromLTWH(10, 8, 24, 34), 'PDF', red);
        icon(c, Icons.lock, const Offset(42, 38), 24, Colors.amber);
      case LogoKind.unlock:
        doc(c, const Rect.fromLTWH(10, 8, 24, 34), 'PDF', red);
        icon(c, Icons.lock_open, const Offset(42, 38), 24, Colors.lightGreenAccent);
      case LogoKind.recent:
        doc(c, const Rect.fromLTWH(10, 10, 24, 32), 'PDF', red);
        icon(c, Icons.history, const Offset(42, 38), 24, Colors.lightBlueAccent);
      case LogoKind.favorite:
        doc(c, const Rect.fromLTWH(10, 10, 24, 32), 'PDF', red);
        icon(c, Icons.favorite, const Offset(42, 38), 24, Colors.pinkAccent);
      case LogoKind.folder:
        icon(c, Icons.folder, const Offset(28, 28), 44, Colors.amber);
        final tp = TextPainter(
          text: const TextSpan(text: 'PDF', style: TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w900)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(c, Offset(28 - tp.width / 2, 30));
      case LogoKind.importFile:
        doc(c, const Rect.fromLTWH(18, 22, 20, 28), 'PDF', red);
        arrow(c, const Offset(28, 4), const Offset(28, 18));
      case LogoKind.recycle:
        icon(c, Icons.recycling, const Offset(28, 24), 34, Colors.lightGreenAccent);
        doc(c, const Rect.fromLTWH(19, 34, 18, 18), 'PDF', red);
      case LogoKind.printDoc:
        icon(c, Icons.print, const Offset(28, 24), 36);
        doc(c, const Rect.fromLTWH(18, 34, 20, 18), 'PDF', red);
      case LogoKind.ocr:
        doc(c, const Rect.fromLTWH(8, 8, 26, 36), 'TXT', green);
        icon(c, Icons.document_scanner, const Offset(43, 38), 24, Colors.cyanAccent);
      case LogoKind.readAloud:
        doc(c, const Rect.fromLTWH(8, 10, 24, 34), 'PDF', red);
        icon(c, Icons.volume_up, const Offset(43, 30), 26, Colors.amber);
      case LogoKind.batch:
        doc(c, const Rect.fromLTWH(4, 14, 16, 24), 'PDF', red);
        doc(c, const Rect.fromLTWH(20, 10, 16, 24), 'PDF', red);
        doc(c, const Rect.fromLTWH(36, 14, 16, 24), 'PDF', red);
        icon(c, Icons.bolt, const Offset(28, 46), 18, Colors.amber);
      case LogoKind.privateFolder:
        icon(c, Icons.folder, const Offset(26, 26), 42, Colors.amber);
        icon(c, Icons.lock, const Offset(43, 40), 20, Colors.pinkAccent);
      case LogoKind.settings:
        icon(c, Icons.settings, const Offset(28, 28), 42);
    }
  }

  @override
  bool shouldRepaint(covariant _LogoPainter old) => old.kind != kind || old.color != color;
}
