// The home screen's brand layer: its colours, the moving backdrop, the
// mascot and the press motion of the two big buttons. Home only. The lobby
// and the game keep the felt colours of theme.dart, where red, green and
// gold carry game meaning.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'die_mark.dart';
import 'theme.dart';

/// Whether home's idle motion (the drifting backdrop, the mascot's bob and
/// wink) runs. Off by default so a widget test can settle; `main` turns it
/// on. Reduced motion keeps it off whatever this says.
bool homeIdleMotion = false;

/// Home's colours.
abstract final class HomeColors {
  static const Color skyTop = Color(0xFF6A2BE8);
  static const Color skyMid = Color(0xFF4312B4);
  static const Color skyBottom = Color(0xFF220A72);
  static const Color glow = Color(0xFFFF4FA0);

  /// Text and icons on the sky.
  static const Color onSky = Colors.white;

  /// The violet of controls on home's light sheets.
  static const Color violet = Color(0xFF5A1FD6);
  static const Color night = Color(0xFF1B0559);
  static const Color sheet = Color(0xFFFAF8FF);
  static const Color lilac = Color(0xFFCDB8FF);

  /// The primary button: face, its lower half and the lip it presses into.
  static const Color sunTop = Color(0xFFFFD84A);
  static const Color sunBottom = Color(0xFFFFAE0A);
  static const Color sunLip = Color(0xFFC46A00);

  /// The second button.
  static const Color aquaTop = Color(0xFF4DF0E0);
  static const Color aquaBottom = Color(0xFF12C2C9);
  static const Color aquaLip = Color(0xFF067A8C);

  /// The name-required line on the sky, 4.5:1 or better on every stop.
  static const Color refusalOnSky = Color(0xFFFFD0D8);
}

/// The wordmark's face (OFL, fonts/LilitaOne-OFL.txt).
const String kWordmarkFamily = 'Lilita One';

/// The app theme as home and its sheets wear it: the same shapes, sizes and
/// text, with the violet in the roles the felt teal has elsewhere.
ThemeData homeTheme(ThemeData base) {
  final ColorScheme scheme = base.colorScheme.copyWith(
    primary: HomeColors.violet,
    onPrimary: Colors.white,
    onSurface: HomeColors.night,
    surface: HomeColors.sheet,
    outline: HomeColors.violet,
    surfaceTint: HomeColors.violet,
  );
  return base.copyWith(
    colorScheme: scheme,
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: base.elevatedButtonTheme.style?.copyWith(
        backgroundColor: WidgetStateProperty.resolveWith(
          (Set<WidgetState> s) => s.contains(WidgetState.disabled)
              ? HomeColors.sheet
              : HomeColors.violet,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: base.outlinedButtonTheme.style?.copyWith(
        side: const WidgetStatePropertyAll<BorderSide>(
          BorderSide(color: HomeColors.violet, width: 1.4),
        ),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: HomeColors.violet,
    ),
  );
}

/// Runs one looping controller while idle motion is allowed, and hands its
/// value (0 to 1) to [builder]; a still 0 otherwise.
class HomeIdleLoop extends StatefulWidget {
  const HomeIdleLoop({
    super.key,
    required this.period,
    required this.builder,
    this.child,
  });

  final Duration period;
  final Widget Function(BuildContext, Animation<double>, Widget?) builder;
  final Widget? child;

  @override
  State<HomeIdleLoop> createState() => _HomeIdleLoopState();
}

class _HomeIdleLoopState extends State<HomeIdleLoop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: widget.period,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool run = homeIdleMotion && !MediaQuery.disableAnimationsOf(context);
    if (run && !_loop.isAnimating) {
      _loop.repeat();
    } else if (!run) {
      _loop
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _loop, widget.child);
}

/// The violet sky behind home, with dice and pawns drifting in it.
class HomeBackdrop extends StatelessWidget {
  const HomeBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                HomeColors.skyTop,
                HomeColors.skyMid,
                HomeColors.skyBottom,
              ],
            ),
          ),
        ),
        const RepaintBoundary(
          child: CustomPaint(painter: _StillPainter(), size: Size.infinite),
        ),
        RepaintBoundary(
          child: HomeIdleLoop(
            period: const Duration(seconds: 24),
            builder: (_, Animation<double> t, _) =>
                CustomPaint(painter: _SkyPainter(t), size: Size.infinite),
          ),
        ),
        child,
      ],
    );
  }
}

/// The glow and the board: drawn once, in a layer of their own.
class _StillPainter extends CustomPainter {
  const _StillPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Rect all = Offset.zero & size;
    canvas.drawRect(
      all,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, -0.42),
          radius: 0.8,
          colors: <Color>[
            HomeColors.glow.withValues(alpha: 0.34),
            HomeColors.glow.withValues(alpha: 0),
          ],
        ).createShader(all),
    );
    _board(canvas, size);
  }

  /// A Ludo board lying at the foot of the screen and running off it, seen
  /// from a chair. Still: only the pieces drift.
  void _board(Canvas canvas, Size size) {
    final double side = math.min(size.width * 1.02, size.height * 0.56);
    final double u = side / 15;
    // Laid back first, then seen in perspective about its own centre, then
    // put at the foot of the screen.
    final Matrix4 lens = Matrix4.identity()..setEntry(3, 2, -0.55 / side);
    final Matrix4 view =
        Matrix4.translationValues(size.width / 2, size.height + side * 0.02, 0)
          ..multiply(lens)
          ..multiply(Matrix4.rotationX(1.05));
    canvas
      ..save()
      ..transform(view.storage);
    final Rect slab = Rect.fromCenter(
      center: Offset.zero,
      width: side + u * 1.2,
      height: side + u * 1.2,
    );
    final Paint card = Paint()..color = HomeColors.sheet;
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(slab.inflate(u * 1.4), Radius.circular(u * 2)),
        Paint()
          ..color = HomeColors.glow.withValues(alpha: 0.30)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, u * 1.4),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(slab, Radius.circular(u * 1.4)),
        card,
      );
    // Seats clockwise from the far left corner.
    const List<int> order = <int>[0, 1, 3, 2];
    for (int i = 0; i < 4; i++) {
      canvas
        ..save()
        ..rotate(i * math.pi / 2);
      final Paint c = Paint()..color = LudoColors.seats[order[i]];
      canvas
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(-7.5 * u, -7.5 * u, 5.9 * u, 5.9 * u),
            Radius.circular(u),
          ),
          c,
        )
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(-6.5 * u, -6.5 * u, 3.9 * u, 3.9 * u),
            Radius.circular(u),
          ),
          card,
        );
      for (final Offset o in const <Offset>[
        Offset(-5.5, -5.5),
        Offset(-3.6, -5.5),
        Offset(-5.5, -3.6),
        Offset(-3.6, -3.6),
      ]) {
        canvas.drawCircle(o * u, u * 0.62, c);
      }
      // The arm of the cross, its middle column in the seat's colour.
      final Paint cell = Paint()
        ..color = HomeColors.lilac.withValues(alpha: 0.55);
      for (int col = -1; col <= 1; col++) {
        for (int row = 0; row < 6; row++) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                (col - 0.45) * u,
                (-7.45 + row) * u,
                u * 0.9,
                u * 0.9,
              ),
              Radius.circular(u * 0.2),
            ),
            col == 0 && row > 0 ? c : cell,
          );
        }
      }
      canvas
        ..drawPath(
          Path()
            ..lineTo(-1.5 * u, -1.5 * u)
            ..lineTo(1.5 * u, -1.5 * u)
            ..close(),
          c,
        )
        ..restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StillPainter oldDelegate) => false;
}

/// The drifting dice and pawns.
class _SkyPainter extends CustomPainter {
  _SkyPainter(this.t) : super(repaint: t);

  final Animation<double> t;

  // x and y as fractions of the screen, size in dp, die (0) or pawn (1).
  static const List<(double, double, double, int)> _bits =
      <(double, double, double, int)>[
        (0.07, 0.05, 30, 0),
        (0.08, 0.22, 46, 1),
        (0.93, 0.21, 40, 0),
        (0.90, 0.34, 30, 1),
        (0.12, 0.33, 22, 0),
        (0.07, 0.64, 34, 0),
        (0.92, 0.66, 44, 1),
      ];

  @override
  void paint(Canvas canvas, Size size) {
    for (int i = 0; i < _bits.length; i++) {
      final (double fx, double fy, double s, int kind) = _bits[i];
      final double a = 2 * math.pi * (t.value + i / _bits.length);
      canvas
        ..save()
        ..translate(
          fx * size.width + 6 * math.sin(a),
          fy * size.height + 12 * math.cos(a),
        )
        ..rotate(0.35 * math.sin(a + i) + (i.isEven ? 0.3 : -0.25));
      final Paint p = Paint()..color = HomeColors.lilac.withValues(alpha: 0.20);
      if (kind == 0) {
        _die(canvas, s, p);
      } else {
        _pawn(canvas, s, p);
      }
      canvas.restore();
    }
  }

  void _die(Canvas canvas, double s, Paint p) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: s, height: s),
        Radius.circular(s * 0.28),
      ),
      p,
    );
    final Paint pip = Paint()
      ..color = HomeColors.skyMid.withValues(alpha: 0.55);
    for (final Offset o in const <Offset>[
      Offset(-0.2, -0.2),
      Offset(0.2, 0.2),
      Offset.zero,
    ]) {
      canvas.drawCircle(o * s, s * 0.09, pip);
    }
  }

  void _pawn(Canvas canvas, double s, Paint p) {
    final Path skirt = Path()
      ..moveTo(-s * 0.13, -s * 0.16)
      ..quadraticBezierTo(-s * 0.15, s * 0.18, -s * 0.36, s * 0.34)
      ..quadraticBezierTo(-s * 0.42, s * 0.5, -s * 0.26, s * 0.5)
      ..lineTo(s * 0.26, s * 0.5)
      ..quadraticBezierTo(s * 0.42, s * 0.5, s * 0.36, s * 0.34)
      ..quadraticBezierTo(s * 0.15, s * 0.18, s * 0.13, -s * 0.16)
      ..close();
    final Path head = Path()
      ..addOval(
        Rect.fromCircle(center: Offset(0, -s * 0.30), radius: s * 0.21),
      );
    canvas.drawPath(Path.combine(PathOperation.union, skirt, head), p);
  }

  @override
  bool shouldRepaint(_SkyPainter oldDelegate) => oldDelegate.t != t;
}

/// The die that smiles with a check mark. It stands where the die mark stood
/// and takes the same box; the art is drawn larger than the box, into the
/// gaps around it.
class HomeMascot extends StatelessWidget {
  const HomeMascot({super.key, required this.size});

  final double size;

  static const double _art = 1.42;

  @override
  Widget build(BuildContext context) {
    final Widget face = _image('assets/brand/mascot_smirk.webp');
    final Widget wink = _image('assets/brand/mascot_wink.webp');
    return HomeIdleLoop(
      period: const Duration(seconds: 5),
      builder: (BuildContext context, Animation<double> t, _) =>
          AnimatedBuilder(
            animation: t,
            builder: (BuildContext context, _) {
              final double v = t.value;
              final bool winking = v > 0.62 && v < 0.74;
              final double bob = math.sin(v * 4 * math.pi);
              // A quick shimmy, like a die about to be thrown.
              final double shake = v > 0.60 && v < 0.78
                  ? math.sin((v - 0.60) / 0.18 * 4 * math.pi) * 0.09
                  : 0;
              return Transform.translate(
                offset: Offset(0, -3 * bob),
                child: Transform.rotate(
                  angle: shake,
                  child: DieMark(
                    size: size,
                    art: OverflowBox(
                      maxWidth: size * _art,
                      maxHeight: size * _art,
                      child: IndexedStack(
                        index: winking ? 1 : 0,
                        children: <Widget>[face, wink],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
    );
  }

  Widget _image(String asset) => Image.asset(
    asset,
    width: size * _art,
    height: size * _art,
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
}

/// Sinks its child a little while a finger is on it. It only watches the
/// pointer, so the button inside keeps its taps, its focus and its label.
class HomePressSink extends StatefulWidget {
  const HomePressSink({super.key, required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<HomePressSink> createState() => _HomePressSinkState();
}

class _HomePressSinkState extends State<HomePressSink> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down && (widget.enabled || !down)) {
      setState(() => _down = down);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 110),
        curve: Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}
