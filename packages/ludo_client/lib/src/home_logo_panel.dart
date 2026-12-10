// The wordmark at the top of home, drawn in code: the name in the wordmark
// face, the four seat colours as pips either side of it.

import 'package:flutter/material.dart';

import '../l10n/gen/app_localizations.dart';
import 'home_brand.dart';
import 'theme.dart';

class HomeLogoPanel extends StatelessWidget {
  const HomeLogoPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Semantics(
      label: loc.appTitle,
      child: ExcludeSemantics(
        child: Padding(
          key: const Key('home-logo-panel'),
          padding: const EdgeInsetsDirectional.only(
            start: kSpace4,
            end: kSpace4,
            top: kSpace2,
            bottom: kSpace1,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              const _PipPair(first: 0, second: 1),
              const SizedBox(width: kSpace3),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _Wordmark(
                    text: loc.appTitle,
                    size: textTheme.headlineMedium?.fontSize ?? 28,
                  ),
                ),
              ),
              const SizedBox(width: kSpace3),
              const _PipPair(first: 2, second: 3),
            ],
          ),
        ),
      ),
    );
  }
}

/// The name in the wordmark face: white on a thick night outline that drops
/// lower than it rises, so the letters read as solid. The outline is painted
/// under the fill and takes no layout space.
class _Wordmark extends StatelessWidget {
  const _Wordmark({required this.text, required this.size});

  final String text;
  final double size;

  @override
  Widget build(BuildContext context) {
    final TextStyle face = TextStyle(
      fontFamily: kWordmarkFamily,
      fontFamilyFallback: kLudoFontFallbacks,
      fontSize: size * 1.22,
      letterSpacing: 0.5,
      height: 1.02,
    );
    return CustomPaint(
      painter: _WordmarkOutline(
        text: text,
        style: face,
        direction: Directionality.of(context),
        scaler: MediaQuery.textScalerOf(context),
      ),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        style: face.copyWith(color: HomeColors.onSky),
      ),
    );
  }
}

class _WordmarkOutline extends CustomPainter {
  const _WordmarkOutline({
    required this.text,
    required this.style,
    required this.direction,
    required this.scaler,
  });

  final String text;
  final TextStyle style;
  final TextDirection direction;
  final TextScaler scaler;

  @override
  void paint(Canvas canvas, Size size) {
    final TextPainter line = TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 8
            ..strokeJoin = StrokeJoin.round
            ..color = HomeColors.night,
        ),
      ),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    line
      ..paint(canvas, const Offset(0, 3))
      ..paint(canvas, Offset.zero)
      ..dispose();
  }

  @override
  bool shouldRepaint(_WordmarkOutline old) =>
      old.text != text ||
      old.style != style ||
      old.direction != direction ||
      old.scaler != scaler;
}

class _PipPair extends StatelessWidget {
  const _PipPair({required this.first, required this.second});

  final int first;
  final int second;

  @override
  Widget build(BuildContext context) {
    Widget pip(int seat) => Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: LudoColors.seats[seat],
        shape: BoxShape.circle,
        border: Border.all(color: LudoColors.dieFace, width: 1),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[pip(first), const SizedBox(height: 4), pip(second)],
    );
  }
}
