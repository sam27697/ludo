// In-game visual and haptic effects for board and die moments:
//  * capture impact (shockwave ring, capturer recoil, victim flight arc and
//    yard landing bump),
//  * yard gate launch (seat-colour burst and pop-in scale onto the entry cell),
//  * home crown snap (crown shape, short glow and home count tick),
//  * six flare (star flare behind the die face on a six),
//  * timer urgency (outer urgency pulse ring on my own last 10 seconds).
//
// Every effect lasts at most 900 ms, paints under IgnorePointer and
// ExcludeSemantics, uses flat fills and strokes with no blur shaders, carries
// a clear geometric shape so meaning never rests on colour alone, and shows a
// static reduced-motion mark for the same duration when animations are off.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'feedback.dart';
import 'theme.dart';

/// Duration of the capture shockwave ring on the struck square.
const Duration kCaptureShockwaveDuration = Duration(milliseconds: 420);

/// Duration of the one-frame recoil and spring recovery on the capturing token.
const Duration kCaptureRecoilDuration = Duration(milliseconds: 160);

/// Duration of the captured token's small landing bump in its yard well.
const Duration kYardLandingBumpDuration = Duration(milliseconds: 220);

/// Duration of the yard gate launch burst and pop-in scale.
const Duration kYardLaunchDuration = Duration(milliseconds: 360);

/// Duration of the home crown snap and short glow on finish.
const Duration kHomeCrownDuration = Duration(milliseconds: 650);

/// Duration of the home count tick ring around the finished-count badge.
const Duration kHomeCountTickDuration = Duration(milliseconds: 420);

/// Duration of the star flare behind my own die when it lands on a six.
const Duration kSixFlareDuration = Duration(milliseconds: 520);

/// Runs [haptic] only when the in-app haptics switch is enabled. Uses
/// [BuildContext.getInheritedWidgetOfExactType] so it is safe to call from
/// timer callbacks and update hooks without registering a build dependency.
void triggerEffectHaptic(
  BuildContext context,
  Future<void> Function() haptic,
) {
  final FeedbackScope? scope = context
      .getInheritedWidgetOfExactType<FeedbackScope>();
  final bool enabled = scope?.notifier?.haptics ?? true;
  if (!enabled) {
    return;
  }
  unawaited(_runHaptic(haptic));
}

Future<void> _runHaptic(Future<void> Function() haptic) async {
  try {
    await haptic();
  } catch (_) {
    // Ignore platform errors on devices or tests without haptics.
  }
}

/// Computes the parabolic arc position for a captured token travelling from
/// [from] to [to] at normalised progress [t] (0..1). Returns [from] at t=0 and
/// [to] at t=1. When [reduced] is true, travels in a straight line with no arc.
/// If an upward arc would push the token above the top edge of the board, the
/// arc curves downward instead so it stays visible inside the board bounds.
Offset captureArcOffset({
  required Offset from,
  required Offset to,
  required double t,
  required double cellSize,
  required bool reduced,
}) {
  final double clamped = t.clamp(0.0, 1.0);
  final Offset linear = Offset.lerp(from, to, clamped)!;
  if (reduced) {
    return linear;
  }
  final double distance = (to - from).distance;
  final double peak = (distance * 0.24).clamp(cellSize * 0.75, cellSize * 1.6);
  final double midY = (from.dy + to.dy) / 2;
  final double direction = midY - peak < 0 ? 1.0 : -1.0;
  final double lift = math.sin(clamped * math.pi) * peak * direction;
  return Offset(linear.dx, linear.dy + lift);
}

/// Slight scale lift along the capture flight arc. Always 1.0 under reduced
/// motion and at t=0 and t=1.
double captureArcScale(double t, {required bool reduced}) {
  if (reduced) {
    return 1.0;
  }
  final double clamped = t.clamp(0.0, 1.0);
  return 1.0 + 0.16 * math.sin(clamped * math.pi);
}

/// One-frame recoil scale for the capturing token: snaps to 0.84 on impact
/// (t=0), rebounds lightly past 1.0, and settles at 1.0 by t=1.
double captureRecoilScale(double t) {
  final double clamped = t.clamp(0.0, 1.0);
  if (clamped >= 1.0) {
    return 1.0;
  }
  if (clamped < 0.15) {
    return 0.84;
  }
  if (clamped < 0.65) {
    final double u = Curves.easeOut.transform((clamped - 0.15) / 0.50);
    return 0.84 + (1.08 - 0.84) * u;
  }
  final double u = Curves.easeInOut.transform((clamped - 0.65) / 0.35);
  return 1.08 - 0.08 * u;
}

/// Small damped bump scale when a captured token lands back in its yard well.
double yardLandingBumpScale(double t) {
  final double clamped = t.clamp(0.0, 1.0);
  if (clamped <= 0.0 || clamped >= 1.0) {
    return 1.0;
  }
  if (clamped < 0.35) {
    final double u = Curves.easeOut.transform(clamped / 0.35);
    return 1.0 + 0.16 * u;
  }
  if (clamped < 0.70) {
    final double u = Curves.easeInOut.transform((clamped - 0.35) / 0.35);
    return 1.16 - 0.24 * u;
  }
  final double u = Curves.easeOut.transform((clamped - 0.70) / 0.30);
  return 0.92 + 0.08 * u;
}

/// Pop-in scale for a token launching from its yard onto its start square:
/// rises from 0.6 to a light 1.12 overshoot and settles cleanly at 1.0.
double yardLaunchScale(double t) {
  final double clamped = t.clamp(0.0, 1.0);
  if (clamped <= 0.0) {
    return 0.6;
  }
  if (clamped >= 1.0) {
    return 1.0;
  }
  if (clamped < 0.65) {
    final double u = Curves.easeOutCubic.transform(clamped / 0.65);
    return 0.6 + (1.12 - 0.6) * u;
  }
  final double u = Curves.easeInOut.transform((clamped - 0.65) / 0.35);
  return 1.12 - 0.12 * u;
}

/// Drives either an [AnimationController] (full motion) or a static [Timer]
/// (reduced motion) for the exact same [duration], restarting whenever
/// [restart] changes and calling [onDone] once when finished.
mixin _TimedEffectMixin<T extends StatefulWidget>
    on SingleTickerProviderStateMixin<T> {
  late final AnimationController effectController;
  Timer? _reducedTimer;
  bool _effectStarted = false;
  bool _effectReduced = false;

  Duration get effectDuration;
  int get effectRestart;
  VoidCallback get effectOnDone;

  bool get isEffectReduced => _effectReduced;

  void initTimedEffect() {
    effectController = AnimationController(vsync: this, duration: effectDuration)
      ..addStatusListener(_onEffectStatus);
  }

  void startTimedEffectOnDependencies() {
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (!_effectStarted) {
      _effectStarted = true;
      _effectReduced = reduced;
      _launchEffect();
      return;
    }
    if (reduced != _effectReduced) {
      _effectReduced = reduced;
      if (reduced) {
        effectController.stop();
        _reducedTimer?.cancel();
        _reducedTimer = Timer(effectDuration, _fireDone);
      }
    }
  }

  void restartTimedEffectIfNeeded(int oldRestart) {
    if (oldRestart != effectRestart) {
      _effectReduced = MediaQuery.disableAnimationsOf(context);
      _launchEffect();
    }
  }

  void _launchEffect() {
    _reducedTimer?.cancel();
    _reducedTimer = null;
    if (_effectReduced) {
      effectController.stop();
      effectController.value = 0.5;
      _reducedTimer = Timer(effectDuration, _fireDone);
    } else {
      effectController.duration = effectDuration;
      effectController.forward(from: 0);
    }
  }

  void _onEffectStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_effectReduced) {
      _fireDone();
    }
  }

  void _fireDone() {
    _reducedTimer = null;
    if (!mounted) {
      return;
    }
    effectOnDone();
  }

  void disposeTimedEffect() {
    _reducedTimer?.cancel();
    _reducedTimer = null;
    effectController.removeStatusListener(_onEffectStatus);
    effectController.dispose();
  }
}

/// Shockwave ring and outward impact ticks on the square where a capture
/// lands, in the capturer's seat colour. Under reduced motion, shows a static
/// double ring and impact ticks for the same duration with no movement.
class CaptureShockwave extends StatefulWidget {
  const CaptureShockwave({
    super.key,
    required this.size,
    required this.seatColor,
    required this.restart,
    required this.onDone,
  });

  final double size;
  final Color seatColor;
  final int restart;
  final VoidCallback onDone;

  @override
  State<CaptureShockwave> createState() => _CaptureShockwaveState();
}

class _CaptureShockwaveState extends State<CaptureShockwave>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<CaptureShockwave> {
  @override
  Duration get effectDuration => kCaptureShockwaveDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant CaptureShockwave oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: effectController,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: CaptureShockwavePainter(
                t: isEffectReduced ? 0.55 : effectController.value,
                seatColor: widget.seatColor,
                reduced: isEffectReduced,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the capture shockwave ring and 8 outward impact ticks. Public so
/// tests can inspect [t] and [reduced].
class CaptureShockwavePainter extends CustomPainter {
  const CaptureShockwavePainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  static const int ticks = 8;

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);
    final double eased = reduced
        ? 0.62
        : Curves.easeOutCubic.transform(clamped);
    final double alpha = reduced
        ? 0.92
        : (1.0 - Curves.easeIn.transform(clamped)).clamp(0.0, 1.0);
    if (alpha <= 0) {
      return;
    }

    final double radius = half * (0.28 + 0.66 * eased);
    final double stroke = math.max(2.5, half * 0.10 * (1.0 - 0.35 * eased));

    // Light outer halo so the seat-coloured shockwave stays clear on any cell.
    canvas.drawCircle(
      c,
      radius,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha * 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke + 2.5,
    );
    canvas.drawCircle(
      c,
      radius,
      Paint()
        ..color = seatColor.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );

    // Crisp inner ink ring for high contrast on yellow and light surfaces.
    canvas.drawCircle(
      c,
      radius * 0.76,
      Paint()
        ..color = LudoColors.ink.withValues(alpha: alpha * 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.2, half * 0.03),
    );

    final double tickStart = radius + stroke * 0.5;
    final double tickLen = half * (reduced ? 0.16 : 0.20 * (1.0 - 0.4 * eased));
    for (int i = 0; i < ticks; i++) {
      final double angle = 2 * math.pi * i / ticks;
      final Offset dir = Offset(math.cos(angle), math.sin(angle));
      final Offset p0 = c + dir * tickStart;
      final Offset p1 = c + dir * (tickStart + tickLen);
      canvas.drawLine(
        p0,
        p1,
        Paint()
          ..color = LudoColors.paperElevated.withValues(alpha: alpha * 0.85)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = math.max(2.0, stroke * 0.85) + 1.5,
      );
      canvas.drawLine(
        p0,
        p1,
        Paint()
          ..color = (i.isEven ? seatColor : LudoColors.ink).withValues(
            alpha: alpha,
          )
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = math.max(1.8, stroke * 0.72),
      );
    }
  }

  @override
  bool shouldRepaint(covariant CaptureShockwavePainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// One-frame recoil wrapper for the capturing token. Scales around the token's
/// centre so layout and hit boxes do not shift. Under reduced motion, holds
/// scale at 1.0 and draws a static impact ring for the same duration.
class CaptureRecoil extends StatefulWidget {
  const CaptureRecoil({
    super.key,
    required this.seatColor,
    required this.restart,
    required this.onDone,
    required this.child,
  });

  final Color seatColor;
  final int restart;
  final VoidCallback onDone;
  final Widget child;

  @override
  State<CaptureRecoil> createState() => _CaptureRecoilState();
}

class _CaptureRecoilState extends State<CaptureRecoil>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<CaptureRecoil> {
  @override
  Duration get effectDuration => kCaptureRecoilDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant CaptureRecoil oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isEffectReduced) {
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: <Widget>[
          widget.child,
          IgnorePointer(
            child: ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: LudoColors.paperElevated,
                    width: 2.5,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return AnimatedBuilder(
      animation: effectController,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        return Transform.scale(
          scale: captureRecoilScale(effectController.value),
          child: child,
        );
      },
    );
  }
}

/// Small bump and settling ring when a captured token lands back in its yard.
/// Under reduced motion, keeps scale at 1.0 and draws a static ring mark for
/// the same duration.
class YardLandingBump extends StatefulWidget {
  const YardLandingBump({
    super.key,
    required this.seatColor,
    required this.restart,
    required this.onDone,
    required this.child,
  });

  final Color seatColor;
  final int restart;
  final VoidCallback onDone;
  final Widget child;

  @override
  State<YardLandingBump> createState() => _YardLandingBumpState();
}

class _YardLandingBumpState extends State<YardLandingBump>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<YardLandingBump> {
  @override
  Duration get effectDuration => kYardLandingBumpDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant YardLandingBump oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          left: -8,
          top: -8,
          right: -8,
          bottom: -8,
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: AnimatedBuilder(
                animation: effectController,
                builder: (BuildContext context, Widget? _) => CustomPaint(
                  painter: YardLandingBumpPainter(
                    t: isEffectReduced ? 0.5 : effectController.value,
                    seatColor: widget.seatColor,
                    reduced: isEffectReduced,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (isEffectReduced)
          widget.child
        else
          AnimatedBuilder(
            animation: effectController,
            child: widget.child,
            builder: (BuildContext context, Widget? child) {
              return Transform.scale(
                scale: yardLandingBumpScale(effectController.value),
                child: child,
              );
            },
          ),
      ],
    );
  }
}

/// Paints the small settling ring around a captured token landing in its yard.
class YardLandingBumpPainter extends CustomPainter {
  const YardLandingBumpPainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);
    final double eased = reduced ? 0.65 : Curves.easeOut.transform(clamped);
    final double alpha = reduced ? 0.85 : (1.0 - clamped).clamp(0.0, 1.0);
    if (alpha <= 0) {
      return;
    }
    final double r = half * (0.52 + 0.42 * eased);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha * 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5,
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = seatColor.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
  }

  @override
  bool shouldRepaint(covariant YardLandingBumpPainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// Pop-in scale wrapper (0.6 to 1.0 with light overshoot) for a token leaving
/// its yard onto its start square. Holds scale 1.0 under reduced motion for
/// the same duration.
class YardLaunchPop extends StatefulWidget {
  const YardLaunchPop({
    super.key,
    required this.restart,
    required this.onDone,
    required this.child,
  });

  final int restart;
  final VoidCallback onDone;
  final Widget child;

  @override
  State<YardLaunchPop> createState() => _YardLaunchPopState();
}

class _YardLaunchPopState extends State<YardLaunchPop>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<YardLaunchPop> {
  @override
  Duration get effectDuration => kYardLaunchDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant YardLaunchPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isEffectReduced) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: effectController,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        return Transform.scale(
          scale: yardLaunchScale(effectController.value),
          child: child,
        );
      },
    );
  }
}

/// Small seat-colour burst on the start square when a token leaves its yard.
/// Under reduced motion, draws a static burst mark for the same duration.
class YardLaunchBurst extends StatefulWidget {
  const YardLaunchBurst({
    super.key,
    required this.size,
    required this.seatColor,
    required this.restart,
    required this.onDone,
  });

  final double size;
  final Color seatColor;
  final int restart;
  final VoidCallback onDone;

  @override
  State<YardLaunchBurst> createState() => _YardLaunchBurstState();
}

class _YardLaunchBurstState extends State<YardLaunchBurst>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<YardLaunchBurst> {
  @override
  Duration get effectDuration => kYardLaunchDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant YardLaunchBurst oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: effectController,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: YardLaunchBurstPainter(
                t: isEffectReduced ? 0.5 : effectController.value,
                seatColor: widget.seatColor,
                reduced: isEffectReduced,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the yard gate launch burst: a crisp ring and 6 diamond petals in the
/// seat colour with a light outline so the shape reads clearly over the entry
/// square.
class YardLaunchBurstPainter extends CustomPainter {
  const YardLaunchBurstPainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  static const int petals = 6;

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);
    final double eased = reduced
        ? 0.58
        : Curves.easeOutCubic.transform(clamped);
    final double alpha = reduced
        ? 0.90
        : (1.0 - Curves.easeIn.transform(clamped)).clamp(0.0, 1.0);
    if (alpha <= 0) {
      return;
    }

    final double ringR = half * (0.28 + 0.54 * eased);
    final double ringW = math.max(2.0, half * 0.08);
    canvas.drawCircle(
      c,
      ringR,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringW + 2.0,
    );
    canvas.drawCircle(
      c,
      ringR,
      Paint()
        ..color = seatColor.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringW,
    );

    final double dist = half * (0.40 + 0.48 * eased);
    final double len = half * (reduced ? 0.16 : 0.18 * (1.0 - 0.35 * eased));
    final double wid = len * 0.48;
    for (int i = 0; i < petals; i++) {
      final double angle = -math.pi / 2 + 2 * math.pi * i / petals;
      final Offset dir = Offset(math.cos(angle), math.sin(angle));
      final Offset perp = Offset(-dir.dy, dir.dx);
      final Offset centre = c + dir * dist;
      final Path diamond = Path()
        ..moveTo(centre.dx + dir.dx * len, centre.dy + dir.dy * len)
        ..lineTo(centre.dx + perp.dx * wid, centre.dy + perp.dy * wid)
        ..lineTo(centre.dx - dir.dx * len * 0.7, centre.dy - dir.dy * len * 0.7)
        ..lineTo(centre.dx - perp.dx * wid, centre.dy - perp.dy * wid)
        ..close();
      canvas.drawPath(
        diamond,
        Paint()
          ..color = LudoColors.paperElevated.withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      canvas.drawPath(
        diamond,
        Paint()..color = seatColor.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(covariant YardLaunchBurstPainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// Crown shape snap and short glow drawn above a token reaching finish (57).
/// Under reduced motion, draws a static crown and glow ring for the same
/// duration with no movement.
class HomeCrownSnap extends StatefulWidget {
  const HomeCrownSnap({
    super.key,
    required this.size,
    required this.seatColor,
    required this.restart,
    required this.onDone,
  });

  final double size;
  final Color seatColor;
  final int restart;
  final VoidCallback onDone;

  @override
  State<HomeCrownSnap> createState() => _HomeCrownSnapState();
}

class _HomeCrownSnapState extends State<HomeCrownSnap>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<HomeCrownSnap> {
  @override
  Duration get effectDuration => kHomeCrownDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant HomeCrownSnap oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: effectController,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: HomeCrownSnapPainter(
                t: isEffectReduced ? 0.5 : effectController.value,
                seatColor: widget.seatColor,
                reduced: isEffectReduced,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the short golden glow and 3-peak crown above the finished token.
class HomeCrownSnapPainter extends CustomPainter {
  const HomeCrownSnapPainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.shortestSide;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);

    final double alpha;
    final double crownScale;
    final double lift;
    if (reduced) {
      alpha = 1.0;
      crownScale = 1.0;
      lift = 0.0;
    } else {
      if (clamped < 0.30) {
        final double u = Curves.easeOutBack.transform(clamped / 0.30);
        crownScale = 0.45 + 0.65 * u;
        alpha = (clamped / 0.15).clamp(0.0, 1.0);
        lift = (1.0 - u) * s * 0.06;
      } else if (clamped < 0.72) {
        final double u = (clamped - 0.30) / 0.42;
        crownScale = 1.10 - 0.10 * Curves.easeOut.transform(u);
        alpha = 1.0;
        lift = 0.0;
      } else {
        final double u = (clamped - 0.72) / 0.28;
        crownScale = 1.0;
        alpha = (1.0 - Curves.easeIn.transform(u)).clamp(0.0, 1.0);
        lift = -u * s * 0.06;
      }
    }
    if (alpha <= 0) {
      return;
    }

    // Short flat-fill layered glow centred on the finished token.
    final double glowR = s * (reduced ? 0.34 : 0.26 + 0.16 * clamped);
    canvas.drawCircle(
      c,
      glowR,
      Paint()..color = LudoColors.gold.withValues(alpha: alpha * 0.28),
    );
    canvas.drawCircle(
      c,
      glowR * 0.70,
      Paint()..color = LudoColors.paperElevated.withValues(alpha: alpha * 0.32),
    );

    // Three-peak crown snapped just above the token centre.
    final Offset crownCenter = Offset(c.dx, c.dy - s * 0.28 + lift);
    final double w = s * 0.44 * crownScale;
    final double h = s * 0.30 * crownScale;
    final double left = crownCenter.dx - w / 2;
    final double top = crownCenter.dy - h / 2;
    final double bottom = crownCenter.dy + h / 2;

    final Path crown = Path()
      ..moveTo(left + w * 0.08, bottom)
      ..lineTo(left, top + h * 0.22)
      ..lineTo(left + w * 0.28, top + h * 0.56)
      ..lineTo(crownCenter.dx, top)
      ..lineTo(left + w * 0.72, top + h * 0.56)
      ..lineTo(left + w, top + h * 0.22)
      ..lineTo(left + w * 0.92, bottom)
      ..close();

    canvas.drawPath(
      crown,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = math.max(2.6, s * 0.06),
    );
    canvas.drawPath(
      crown,
      Paint()..color = LudoColors.gold.withValues(alpha: alpha),
    );
    canvas.drawPath(
      crown,
      Paint()
        ..color = LudoColors.goldInk.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = math.max(1.4, s * 0.03),
    );
  }

  @override
  bool shouldRepaint(covariant HomeCrownSnapPainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// Brief tick ring around a seat's finished-count badge when a token finishes.
/// Under reduced motion, shows a static ring and four ticks for the same time.
class HomeCountTick extends StatefulWidget {
  const HomeCountTick({
    super.key,
    required this.size,
    required this.seatColor,
    required this.restart,
    required this.onDone,
  });

  final double size;
  final Color seatColor;
  final int restart;
  final VoidCallback onDone;

  @override
  State<HomeCountTick> createState() => _HomeCountTickState();
}

class _HomeCountTickState extends State<HomeCountTick>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<HomeCountTick> {
  @override
  Duration get effectDuration => kHomeCountTickDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant HomeCountTick oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: effectController,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: HomeCountTickPainter(
                t: isEffectReduced ? 0.5 : effectController.value,
                seatColor: widget.seatColor,
                reduced: isEffectReduced,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the gold-and-white tick ring and four cardinal ticks around a
/// finished-count badge.
class HomeCountTickPainter extends CustomPainter {
  const HomeCountTickPainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);
    final double eased = reduced
        ? 0.55
        : Curves.easeOutCubic.transform(clamped);
    final double alpha = reduced
        ? 0.92
        : (1.0 - Curves.easeIn.transform(clamped)).clamp(0.0, 1.0);
    if (alpha <= 0) {
      return;
    }
    final double r = half * (0.48 + 0.42 * eased);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5,
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = LudoColors.gold.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
    for (int i = 0; i < 4; i++) {
      final double angle = i * math.pi / 2;
      final Offset dir = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        c + dir * (r + 1.5),
        c + dir * (r + half * 0.16),
        Paint()
          ..color = LudoColors.goldInk.withValues(alpha: alpha)
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 2.0,
      );
    }
  }

  @override
  bool shouldRepaint(covariant HomeCountTickPainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// Star flare painted behind the viewer's own die face when it lands on a six.
/// Under reduced motion, draws a static 8-point star behind the die for the
/// same duration with no movement.
class SixStarFlare extends StatefulWidget {
  const SixStarFlare({
    super.key,
    required this.size,
    required this.seatColor,
    required this.restart,
    required this.onDone,
  });

  final double size;
  final Color seatColor;
  final int restart;
  final VoidCallback onDone;

  @override
  State<SixStarFlare> createState() => _SixStarFlareState();
}

class _SixStarFlareState extends State<SixStarFlare>
    with SingleTickerProviderStateMixin, _TimedEffectMixin<SixStarFlare> {
  @override
  Duration get effectDuration => kSixFlareDuration;

  @override
  int get effectRestart => widget.restart;

  @override
  VoidCallback get effectOnDone => widget.onDone;

  @override
  void initState() {
    super.initState();
    initTimedEffect();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    startTimedEffectOnDependencies();
  }

  @override
  void didUpdateWidget(covariant SixStarFlare oldWidget) {
    super.didUpdateWidget(oldWidget);
    restartTimedEffectIfNeeded(oldWidget.restart);
  }

  @override
  void dispose() {
    disposeTimedEffect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: AnimatedBuilder(
            animation: effectController,
            builder: (BuildContext context, Widget? _) => CustomPaint(
              painter: SixStarFlarePainter(
                t: isEffectReduced ? 0.5 : effectController.value,
                seatColor: widget.seatColor,
                reduced: isEffectReduced,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints an 8-point star burst behind the die face on a six, carrying a clear
/// star silhouette rather than colour alone.
class SixStarFlarePainter extends CustomPainter {
  const SixStarFlarePainter({
    required this.t,
    required this.seatColor,
    required this.reduced,
  });

  static const int points = 8;

  final double t;
  final Color seatColor;
  final bool reduced;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    final double clamped = t.clamp(0.0, 1.0);

    final double scale;
    final double rotation;
    final double alpha;
    if (reduced) {
      scale = 0.96;
      rotation = 0.0;
      alpha = 0.95;
    } else {
      final double rise = Curves.easeOutCubic.transform(
        (clamped / 0.45).clamp(0.0, 1.0),
      );
      scale = 0.58 + 0.46 * rise;
      rotation = 0.22 * Curves.easeOut.transform(clamped);
      alpha = clamped < 0.50
          ? 1.0
          : (1.0 - Curves.easeIn.transform((clamped - 0.50) / 0.50)).clamp(
              0.0,
              1.0,
            );
    }
    if (alpha <= 0) {
      return;
    }

    final double outerR = half * scale;
    final double innerR = outerR * 0.56;
    final Path star = Path();
    for (int i = 0; i < points * 2; i++) {
      final double r = i.isEven ? outerR : innerR;
      final double angle = -math.pi / 2 + rotation + i * math.pi / points;
      final double x = c.dx + r * math.cos(angle);
      final double y = c.dy + r * math.sin(angle);
      if (i == 0) {
        star.moveTo(x, y);
      } else {
        star.lineTo(x, y);
      }
    }
    star.close();

    canvas.drawPath(
      star,
      Paint()..color = LudoColors.gold.withValues(alpha: alpha * 0.92),
    );
    canvas.drawPath(
      star,
      Paint()
        ..color = LudoColors.goldInk.withValues(alpha: alpha * 0.85)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.0,
    );
  }

  @override
  bool shouldRepaint(covariant SixStarFlarePainter oldDelegate) =>
      oldDelegate.t != t ||
      oldDelegate.seatColor != seatColor ||
      oldDelegate.reduced != reduced;
}

/// Outer urgency pulse painted behind my own countdown ring during the last 10
/// seconds (or last 3 seconds of a 10s segment). Driven by the same beat
/// animation as the countdown warning; under reduced motion, paints a static
/// outer warning ring with four cardinal tick marks and no movement.
class TimerUrgencyPulse extends StatelessWidget {
  const TimerUrgencyPulse({
    super.key,
    required this.animation,
    required this.reduced,
  });

  final Animation<double> animation;
  final bool reduced;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: CustomPaint(
          painter: TimerUrgencyPulsePainter(
            animation: animation,
            reduced: reduced,
          ),
        ),
      ),
    );
  }
}

/// Paints the expanding urgency halo and four cardinal tick marks around my
/// own countdown ring. Public so tests can read [reduced] and [progress].
class TimerUrgencyPulsePainter extends CustomPainter {
  TimerUrgencyPulsePainter({required this.animation, required this.reduced})
    : super(repaint: animation);

  final Animation<double> animation;
  final bool reduced;

  double get progress => reduced ? 0.0 : animation.value;

  @override
  void paint(Canvas canvas, Size size) {
    final double half = size.shortestSide / 2;
    final Offset c = size.center(Offset.zero);
    if (reduced) {
      final double r = half + 3.0;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = LudoColors.error.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
      _paintCardinalTicks(canvas, c, r, 4.0, 0.9);
      return;
    }

    final double t = animation.value.clamp(0.0, 1.0);
    if (t <= 0.0 || t >= 1.0) {
      return;
    }
    final double eased = Curves.easeOutCubic.transform(t);
    final double alpha = (1.0 - Curves.easeIn.transform(t)).clamp(0.0, 1.0);
    final double r = half + 1.5 + 6.5 * eased;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = LudoColors.paperElevated.withValues(alpha: alpha * 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5,
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = LudoColors.error.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
    _paintCardinalTicks(canvas, c, r, 3.5, alpha);
  }

  void _paintCardinalTicks(
    Canvas canvas,
    Offset center,
    double radius,
    double length,
    double alpha,
  ) {
    final Paint tickPaint = Paint()
      ..color = LudoColors.error.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.0;
    for (int i = 0; i < 4; i++) {
      final double angle = i * math.pi / 2;
      final Offset dir = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        center + dir * (radius + 0.5),
        center + dir * (radius + length),
        tickPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant TimerUrgencyPulsePainter oldDelegate) =>
      oldDelegate.reduced != reduced || oldDelegate.animation != animation;
}
