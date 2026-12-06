import 'package:flutter/material.dart';

/// The Google "G" mark, drawn in code with the four brand colours so the app
/// carries no asset and no extra dependency.
class GoogleMark extends StatelessWidget {
  const GoogleMark({super.key, this.size = 24});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: const CustomPaint(painter: GoogleMarkPainter()),
    );
  }
}

class GoogleMarkPainter extends CustomPainter {
  const GoogleMarkPainter();

  static const Color blue = Color(0xFF4285F4);
  static const Color red = Color(0xFFEA4335);
  static const Color yellow = Color(0xFFFBBC05);
  static const Color green = Color(0xFF34A853);

  @override
  void paint(Canvas canvas, Size size) {
    final double d = size.shortestSide;
    final double stroke = d * 0.2;
    final Offset c = Offset(size.width / 2, size.height / 2);
    final double r = d / 2 - stroke / 2;
    final Rect arcRect = Rect.fromCircle(center: c, radius: r);
    final Paint ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;
    const double deg = 3.141592653589793 / 180;
    // Angles run clockwise from 3 o'clock. The ring opens on the right.
    void arc(Color color, double start, double sweep) {
      ring.color = color;
      canvas.drawArc(arcRect, start * deg, sweep * deg, false, ring);
    }

    arc(red, -135, 90);
    arc(yellow, 135, 90);
    arc(green, 45, 90);
    arc(blue, 0, 45);
    // The blue bar that closes the G on the right.
    final Paint bar = Paint()
      ..color = blue
      ..style = PaintingStyle.fill;
    canvas.drawRect(
      Rect.fromLTRB(
        c.dx - 0.02 * d,
        c.dy - stroke / 2,
        c.dx + d / 2,
        c.dy + stroke / 2,
      ),
      bar,
    );
  }

  @override
  bool shouldRepaint(GoogleMarkPainter oldDelegate) => false;
}
