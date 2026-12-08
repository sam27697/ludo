import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How long a refused control shakes, and how far it travels either side.
const Duration kRefusedShakeDuration = Duration(milliseconds: 350);
const double kRefusedShakeAmplitude = 6;

/// How long the update banner pulses after a refused tap, and its peak scale.
const Duration kRefusedPulseDuration = Duration(milliseconds: 400);
const double kRefusedPulseScale = 1.04;

/// The owner's handle on one [RefusedMotion]: [fire] plays it once, from the
/// tap itself, so the motion starts on the very next frame.
class RefusedMotionTrigger extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// Plays one motion each time [trigger] fires. At rest the nearest
/// [Transform] below this widget is the identity, so the child never moves
/// unless a refused tap asked for it. Under reduced motion nothing plays: the
/// cue and the on-screen wording carry the meaning.
class RefusedMotion extends StatefulWidget {
  const RefusedMotion({
    super.key,
    required this.trigger,
    required this.child,
    this.pulse = false,
  });

  /// Fired by the owner on every refused tap.
  final RefusedMotionTrigger trigger;

  /// A scale pulse instead of a horizontal shake.
  final bool pulse;

  final Widget child;

  @override
  State<RefusedMotion> createState() => _RefusedMotionState();
}

class _RefusedMotionState extends State<RefusedMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.pulse ? kRefusedPulseDuration : kRefusedShakeDuration,
  );

  @override
  void initState() {
    super.initState();
    widget.trigger.addListener(_onFired);
  }

  @override
  void didUpdateWidget(RefusedMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trigger != oldWidget.trigger) {
      oldWidget.trigger.removeListener(_onFired);
      widget.trigger.addListener(_onFired);
    }
  }

  void _onFired() {
    if (!MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    widget.trigger.removeListener(_onFired);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double t = _controller.value;
        if (widget.pulse) {
          final double s = 1 + (kRefusedPulseScale - 1) * math.sin(math.pi * t);
          return Transform.scale(scale: s, child: child);
        }
        final double dx =
            kRefusedShakeAmplitude * (1 - t) * math.sin(t * math.pi * 4);
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
    );
  }
}
