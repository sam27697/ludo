// A frame around any avatar that shows the player's level (docs/PROTOCOL.md
// section 44: `level` on the profile frame and on each friend). The ring is
// drawn in code and grows richer by tier; a small badge carries the number,
// so the ring's look is never the only sign of the level. Display only: the
// level comes from the server and nothing here computes or changes it.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'home_brand.dart';
import 'theme.dart';

/// How long the jewelled tier's sheen takes to sweep round once when the
/// frame first shows. Reduced motion skips the sweep.
const Duration kLevelFrameSheen = Duration(milliseconds: 1200);

/// The frame's looks, from the first level up.
enum LevelFrameTier {
  /// Levels 1 and 2: a thin lilac ring.
  plain,

  /// Levels 3 and 4: a bronze ring.
  bronze,

  /// Levels 5 and 6: a silver ring.
  silver,

  /// Levels 7 to 9: a broad gold ring with a darker rim.
  gold,

  /// Level 10 and up: the gold ring set with stones, and a sheen that sweeps
  /// round once when it first shows.
  jewelled;

  /// The tier for [level]. Anything below 1 (never sent, but a bad frame
  /// must not break the screen) reads as the first tier.
  static LevelFrameTier forLevel(int level) {
    if (level >= 10) {
      return LevelFrameTier.jewelled;
    }
    if (level >= 7) {
      return LevelFrameTier.gold;
    }
    if (level >= 5) {
      return LevelFrameTier.silver;
    }
    if (level >= 3) {
      return LevelFrameTier.bronze;
    }
    return LevelFrameTier.plain;
  }

  /// The ring's colours, run round it as a sweep.
  List<Color> get colors => switch (this) {
    LevelFrameTier.plain => const <Color>[HomeColors.lilac, HomeColors.lilac],
    LevelFrameTier.bronze => const <Color>[
      HomeColors.sunBottom,
      HomeColors.sunLip,
      HomeColors.sunBottom,
    ],
    LevelFrameTier.silver => const <Color>[
      LudoColors.paper,
      LudoColorsDark.inkMuted,
      LudoColors.paper,
    ],
    LevelFrameTier.gold || LevelFrameTier.jewelled => const <Color>[
      HomeColors.sunTop,
      LudoColors.gold,
      HomeColors.sunBottom,
      HomeColors.sunTop,
    ],
  };

  /// The ring's width as a share of the frame's diameter.
  double get strokeShare => switch (this) {
    LevelFrameTier.plain => 0.05,
    LevelFrameTier.bronze || LevelFrameTier.silver => 0.07,
    LevelFrameTier.gold || LevelFrameTier.jewelled => 0.09,
  };

  /// Whether a darker rim lines the ring's outer edge.
  bool get rimmed =>
      this == LevelFrameTier.gold || this == LevelFrameTier.jewelled;

  /// How many stones are set in the ring.
  int get stones => this == LevelFrameTier.jewelled ? 6 : 0;
}

/// Wraps [child] (an avatar of [avatarSize] across) in the ring for [level],
/// with a badge showing the number at the bottom end corner (bottom right in
/// English, bottom left in Arabic).
///
/// It reads "Level 5" to TalkBack and hides the child and badge from it. A
/// place that already speaks the level next to the avatar sets
/// [excludeSemantics] so it is not said twice.
class LevelAvatarFrame extends StatefulWidget {
  const LevelAvatarFrame({
    super.key,
    required this.level,
    required this.avatarSize,
    required this.child,
    this.excludeSemantics = false,
  });

  final int level;

  /// The child's diameter; the ring sits just outside it.
  final double avatarSize;
  final Widget child;
  final bool excludeSemantics;

  @override
  State<LevelAvatarFrame> createState() => _LevelAvatarFrameState();
}

class _LevelAvatarFrameState extends State<LevelAvatarFrame>
    with SingleTickerProviderStateMixin {
  AnimationController? _sheen;

  LevelFrameTier get _tier => LevelFrameTier.forLevel(widget.level);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSheen();
  }

  @override
  void didUpdateWidget(LevelAvatarFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSheen();
  }

  /// Starts the one sweep the first time a jewelled frame shows with motion
  /// on, and drops it under reduced motion or a lower tier.
  void _syncSheen() {
    final bool wanted =
        _tier == LevelFrameTier.jewelled &&
        !MediaQuery.disableAnimationsOf(context);
    if (!wanted) {
      _sheen?.dispose();
      _sheen = null;
      return;
    }
    if (_sheen == null) {
      _sheen = AnimationController(vsync: this, duration: kLevelFrameSheen);
      _sheen!.forward();
    }
  }

  @override
  void dispose() {
    _sheen?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final LevelFrameTier tier = _tier;
    final double ring = widget.avatarSize * tier.strokeShare;
    final double gap = math.max(2, widget.avatarSize * 0.04);
    final double outer = widget.avatarSize + 2 * (ring + gap);
    final double badge = math.max(18, widget.avatarSize * 0.42);

    Widget painted(double sheen) => CustomPaint(
      key: const Key('level-frame-ring'),
      painter: LevelFramePainter(tier: tier, stroke: ring, sheen: sheen),
      child: SizedBox(
        width: outer,
        height: outer,
        child: Center(
          child: SizedBox(
            width: widget.avatarSize,
            height: widget.avatarSize,
            child: ClipOval(child: widget.child),
          ),
        ),
      ),
    );

    final AnimationController? sheen = _sheen;
    final Widget ringed = sheen == null
        ? painted(0)
        : AnimatedBuilder(
            animation: sheen,
            builder: (BuildContext context, Widget? _) =>
                painted(sheen.isAnimating ? sheen.value : 0),
          );

    final Widget framed = SizedBox(
      width: outer,
      height: outer,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          ringed,
          PositionedDirectional(
            end: -badge * 0.1,
            bottom: -badge * 0.1,
            child: _LevelBadge(
              text: loc.levelFrameBadge(widget.level),
              tier: tier,
              size: badge,
            ),
          ),
        ],
      ),
    );

    if (widget.excludeSemantics) {
      return ExcludeSemantics(child: framed);
    }
    return Semantics(
      key: const Key('level-frame'),
      label: loc.levelFrameLabel(widget.level),
      image: true,
      excludeSemantics: true,
      child: framed,
    );
  }
}

/// The number on a light disc edged in the tier's colour: dark text on a
/// light fill whatever the tier, so it reads the same on every ring.
class _LevelBadge extends StatelessWidget {
  const _LevelBadge({
    required this.text,
    required this.tier,
    required this.size,
  });

  final String text;
  final LevelFrameTier tier;
  final double size;

  @override
  Widget build(BuildContext context) {
    final Color edge = tier == LevelFrameTier.plain
        ? HomeColors.violet
        : tier.colors[1];
    return Container(
      key: const Key('level-frame-badge'),
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      padding: const EdgeInsets.symmetric(horizontal: kSpaceTight),
      decoration: BoxDecoration(
        color: HomeColors.sheet,
        borderRadius: BorderRadius.circular(size / 2),
        border: Border.all(color: edge, width: math.max(1.5, size * 0.1)),
      ),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          text,
          maxLines: 1,
          textScaler: TextScaler.noScaling,
          style: const TextStyle(
            color: HomeColors.night,
            fontSize: kTypeNote,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// Paints the ring for [tier]: a sweep of the tier's colours, a darker rim
/// on the gold tiers, stones on the jewelled one, and while [sheen] runs
/// (0 to 1, above 0 only during the first sweep) a bright arc travelling
/// round it.
class LevelFramePainter extends CustomPainter {
  const LevelFramePainter({
    required this.tier,
    required this.stroke,
    this.sheen = 0,
  });

  final LevelFrameTier tier;
  final double stroke;
  final double sheen;

  static const double _turn = 2 * math.pi;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset centre = size.center(Offset.zero);
    final double radius = math.min(size.width, size.height) / 2 - stroke / 2;
    final Rect rect = Rect.fromCircle(center: centre, radius: radius);

    final Paint band = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..shader = SweepGradient(
        colors: tier.colors,
        transform: const GradientRotation(-math.pi / 2),
      ).createShader(rect);
    canvas.drawCircle(centre, radius, band);

    if (tier.rimmed) {
      final Paint rim = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1, stroke * 0.18)
        ..color = HomeColors.sunLip;
      canvas.drawCircle(centre, radius + stroke / 2, rim);
      canvas.drawCircle(centre, radius - stroke / 2, rim);
    }

    if (tier.stones > 0) {
      const List<Color> gems = <Color>[
        HomeColors.glow,
        HomeColors.aquaTop,
        HomeColors.violet,
      ];
      final double gemRadius = stroke * 0.42;
      for (int i = 0; i < tier.stones; i++) {
        // Starts at the top; the stones are symmetric so the text direction
        // does not matter.
        final double angle = -math.pi / 2 + _turn * i / tier.stones;
        final Offset at =
            centre + Offset(math.cos(angle), math.sin(angle)) * radius;
        canvas.drawCircle(
          at,
          gemRadius + math.max(0.75, stroke * 0.1),
          Paint()..color = HomeColors.sunLip,
        );
        canvas.drawCircle(at, gemRadius, Paint()..color = gems[i % 3]);
      }
    }

    if (sheen > 0 && sheen < 1) {
      final Paint light = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke * 0.6
        ..strokeCap = StrokeCap.round
        ..color = HomeColors.sheet.withValues(alpha: 0.85 * (1 - sheen));
      canvas.drawArc(
        rect,
        -math.pi / 2 + _turn * sheen,
        _turn / 10,
        false,
        light,
      );
    }
  }

  @override
  bool shouldRepaint(LevelFramePainter oldDelegate) =>
      oldDelegate.tier != tier ||
      oldDelegate.stroke != stroke ||
      oldDelegate.sheen != sheen;
}
