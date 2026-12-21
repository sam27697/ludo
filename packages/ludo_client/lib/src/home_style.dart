// The one family of home surfaces. Every framed control on home and on its
// sheets goes through [HomeGoldFrame], and [HomeTone] says which it is: a
// candy button on the sky, a pane of glass on the sky, a card on the sky, or
// the quiet frame of a light sheet.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'home_brand.dart';
import 'theme.dart';

/// Pill radius used for the round top buttons.
const double kHomeRadiusPill = 24;

/// What a [HomeGoldFrame] is drawn as.
enum HomeTone {
  /// The quiet violet frame of a light sheet.
  sheet,

  /// Translucent lilac on the sky: the round top buttons, the tagline.
  glass,

  /// A solid light card on the sky, for dark text.
  card,

  /// The thick yellow button: create.
  primary,

  /// The thick aqua button: join.
  secondary,

  /// A thick paper button, for the game table's quiet controls (the chat
  /// button, the microphone while it is off): the table's own paper and
  /// ink, standing on a muted lip.
  quiet,
}

/// How far a candy button's face stands above its lip.
const double kHomeButtonLip = 5;

/// Draws the tinted fill and the fading border behind its child.
///
/// [strong] is the heavier tint for the primary action. The border keeps
/// its darkest stretch at the top edge and falls off to almost nothing at
/// the bottom, so the frame reads as light catching a rim, not as a ruled
/// box.
class HomeGoldFrame extends StatelessWidget {
  const HomeGoldFrame({
    super.key,
    required this.child,
    this.radius = kRadiusControl,
    this.strong = false,
    this.tone = HomeTone.sheet,
  });

  final Widget child;
  final double radius;
  final bool strong;
  final HomeTone tone;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: HomeGoldFramePainter(radius: radius, strong: strong, tone: tone),
      child: child,
    );
  }
}

class HomeGoldFramePainter extends CustomPainter {
  const HomeGoldFramePainter({
    required this.radius,
    required this.strong,
    this.tone = HomeTone.sheet,
  });

  final double radius;
  final bool strong;
  final HomeTone tone;

  static const double stroke = 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Offset.zero & size;
    switch (tone) {
      case HomeTone.primary:
        _candy(
          canvas,
          rect,
          HomeColors.sunTop,
          HomeColors.sunBottom,
          HomeColors.sunLip,
        );
      case HomeTone.secondary:
        _candy(
          canvas,
          rect,
          HomeColors.aquaTop,
          HomeColors.aquaBottom,
          HomeColors.aquaLip,
        );
      case HomeTone.quiet:
        _candy(
          canvas,
          rect,
          LudoColors.paperElevated,
          LudoColors.paper,
          LudoColors.inkMuted,
        );
        final double r = math.min(radius, rect.height / 2);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.deflate(stroke / 2), Radius.circular(r)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..color = LudoColors.inkMuted.withValues(alpha: 0.5),
        );
      case HomeTone.card:
        _pane(canvas, rect, HomeColors.lilac, 1.0, 0.94, 0.0);
      case HomeTone.glass:
        _pane(canvas, rect, HomeColors.lilac, 0.30, 0.14, 0.5);
      case HomeTone.sheet:
        _pane(
          canvas,
          rect,
          HomeColors.violet,
          strong ? 0.22 : 0.12,
          strong ? 0.10 : 0.04,
          0.7,
        );
    }
  }

  /// A fill fading downward from [top] to [bottom] alpha, under a rim that
  /// is brightest at the top edge.
  void _pane(
    Canvas canvas,
    Rect rect,
    Color color,
    double top,
    double bottom,
    double rim,
  ) {
    LinearGradient fade(double a, double b) => LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[
        color.withValues(alpha: a),
        color.withValues(alpha: b),
      ],
    );
    final RRect body = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas.drawRRect(
      body,
      Paint()..shader = fade(top, bottom).createShader(rect),
    );
    if (rim > 0) {
      canvas.drawRRect(
        body.deflate(stroke / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..shader = fade(rim, rim * 0.2).createShader(rect),
      );
    }
  }

  /// A thick button: a dark lip, a bright face standing on it and a soft
  /// shine across the top of the face.
  void _candy(Canvas canvas, Rect rect, Color top, Color bottom, Color lip) {
    final Radius r = Radius.circular(math.min(radius, rect.height / 2));
    canvas.drawRRect(RRect.fromRectAndRadius(rect, r), Paint()..color = lip);
    final Rect face = Rect.fromLTRB(
      rect.left,
      rect.top,
      rect.right,
      rect.bottom - kHomeButtonLip,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(face, r),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[top, bottom],
        ).createShader(face),
    );
    final Rect shine = Rect.fromLTRB(
      face.left + 8,
      face.top + 4,
      face.right - 8,
      face.top + face.height * 0.5,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(shine, r),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            LudoColors.dieFace.withValues(alpha: 0.50),
            LudoColors.dieFace.withValues(alpha: 0),
          ],
        ).createShader(shine),
    );
  }

  @override
  bool shouldRepaint(HomeGoldFramePainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.strong != strong ||
      oldDelegate.tone != tone;
}

/// Button style that lets [HomeGoldFrame] show through: no fill of its own,
/// no border, ink text. The frame supplies the look; this keeps the Material
/// ink splash and the 48 dp hit box.
ButtonStyle homeGoldButtonStyle({
  double radius = kRadiusControl,
  Size minimumSize = const Size(48, 48),
  Color foreground = HomeColors.night,
}) {
  return ButtonStyle(
    backgroundColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    shadowColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    elevation: const WidgetStatePropertyAll<double>(0),
    foregroundColor: WidgetStatePropertyAll<Color>(foreground),
    side: const WidgetStatePropertyAll<BorderSide>(BorderSide.none),
    minimumSize: WidgetStatePropertyAll<Size>(minimumSize),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
  );
}

/// The frame plus [homeGoldButtonStyle] for the round icon buttons at the top
/// of home.
ButtonStyle homeGoldIconStyle() {
  return homeGoldButtonStyle(
    radius: kHomeRadiusPill,
    foreground: HomeColors.onSky,
  ).copyWith(
    fixedSize: const WidgetStatePropertyAll<Size>(Size(48, 48)),
    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.zero),
  );
}

/// The top corner radius of every sheet home opens, the same as the kick
/// sheet's.
const double kHomeSheetRadius = 28;

/// The least height of a sheet tile (C-701): a thumb-sized square, never a
/// row of text.
const double kHomeSheetTileMinHeight = 96;

/// Opens a home sheet in the app's own surface: paper, a rounded top, the ink
/// scrim. [dismissible] false keeps it up against back and outside taps (the
/// waiting window); the sheet itself then decides when it closes. [drag]
/// false keeps a dismissible sheet from being dragged away, for a sheet whose
/// own back handling decides when a back or outside tap may close it (drag
/// does not ask it). The sheet sizes to its content and rises with the
/// keyboard.
Future<T?> showHomeSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool dismissible = true,
  bool drag = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: dismissible,
    enableDrag: dismissible && drag,
    backgroundColor: HomeColors.sheet,
    barrierColor: HomeColors.night.withValues(alpha: 0.45),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(kHomeSheetRadius),
      ),
    ),
    builder: (BuildContext sheetContext) {
      final Widget sheet = Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: Theme(
          data: homeTheme(Theme.of(sheetContext)),
          child: Builder(builder: builder),
        ),
      );
      if (dismissible) {
        return sheet;
      }
      return PopScope<T>(canPop: false, child: sheet);
    },
  );
}

/// Fades its child in once, when it first appears; give it a new key to fade
/// in new content. The child's size is final from the first frame, so a home
/// sheet takes the new height at once while the new content fades in, and a
/// control that fades in is already where it will rest. With reduced motion the child shows at once.
class HomeSheetFadeIn extends StatelessWidget {
  const HomeSheetFadeIn({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: kMotionShort,
      curve: Curves.easeOut,
      builder: (BuildContext context, double value, Widget? child) =>
          Opacity(opacity: value, child: child),
      child: child,
    );
  }
}

/// The grab mark and the title every home sheet opens with.
class HomeSheetHeader extends StatelessWidget {
  const HomeSheetHeader({super.key, required this.title, this.leading});

  final String title;

  /// A control at the start edge of the title (the computer choice's back
  /// arrow). The title stays centred either way.
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: LudoColors.inkMuted.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: kSpace3),
        Row(
          children: <Widget>[
            SizedBox(width: 48, child: leading),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: textTheme.titleLarge?.copyWith(
                    color: HomeColors.night,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 48),
          ],
        ),
      ],
    );
  }
}

/// One large square tile of a home sheet: a picture above one word. The
/// [emphasised] tile is the default choice and wears the action fill; the
/// other is the quiet gold frame. A press sinks the tile a little, so the tap
/// is seen as well as felt; the caller plays the tick.
class HomeSheetTile extends StatefulWidget {
  const HomeSheetTile({
    super.key,
    required this.picture,
    required this.semanticLabel,
    required this.onTap,
    this.word,
    this.emphasised = false,
  });

  /// What the tile shows above its word: an icon, a numeral with pawns.
  final Widget picture;

  /// The one word under the picture, or none.
  final String? word;

  /// What TalkBack reads for the whole tile.
  final String semanticLabel;
  final VoidCallback onTap;
  final bool emphasised;

  @override
  State<HomeSheetTile> createState() => _HomeSheetTileState();
}

class _HomeSheetTileState extends State<HomeSheetTile> {
  bool _down = false;

  void _setDown(bool down) {
    if (_down != down) {
      setState(() {
        _down = down;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    final Color ink = widget.emphasised
        ? LudoColors.actionOn
        : HomeColors.night;
    final String? word = widget.word;
    final Widget face = IconTheme.merge(
      data: IconThemeData(color: ink, size: 40),
      child: Padding(
        padding: const EdgeInsets.all(kSpace3),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Flexible(
              child: FittedBox(fit: BoxFit.scaleDown, child: widget.picture),
            ),
            if (word != null) ...<Widget>[
              const SizedBox(height: kSpace2),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  word,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: textTheme.titleMedium?.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    final BorderRadius radius = BorderRadius.circular(kRadiusControl * 1.5);
    final Widget surface = widget.emphasised
        ? DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[HomeColors.skyTop, HomeColors.violet],
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: HomeColors.night.withValues(alpha: 0.35),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: face,
          )
        : HomeGoldFrame(radius: kRadiusControl * 1.5, child: face);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double side = constraints.maxWidth.isFinite
            ? constraints.maxWidth.clamp(kHomeSheetTileMinHeight, 148)
            : kHomeSheetTileMinHeight;
        return Semantics(
          button: true,
          label: widget.semanticLabel,
          excludeSemantics: true,
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _down ? 0.95 : 1,
            duration: reduce ? Duration.zero : kMotionShort,
            curve: Curves.easeOut,
            child: SizedBox(
              height: side,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: radius,
                  onTap: widget.onTap,
                  onTapDown: (_) => _setDown(true),
                  onTapUp: (_) => _setDown(false),
                  onTapCancel: () => _setDown(false),
                  child: surface,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Two [HomeSheetTile]s side by side, equal width, the gap between them
/// following the reading direction.
class HomeSheetTilePair extends StatelessWidget {
  const HomeSheetTilePair({
    super.key,
    required this.first,
    required this.second,
  });

  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(child: first),
        const SizedBox(width: kSpace3),
        Expanded(child: second),
      ],
    );
  }
}
