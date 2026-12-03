// X227: the small country flag beside a seat's name. Drawn as two
// regional-indicator characters, so it costs no asset and no network; the
// device's colour emoji font paints it. Decoration only: it is left out of
// semantics and never replaces a name, a colour or a mark.

import 'package:flutter/widgets.dart';

/// The first regional-indicator code point, the one `A` maps to.
const int _kRegionalA = 0x1F1E6;

/// The two regional-indicator characters for [code], or null when [code] is
/// not exactly two ASCII letters (case-insensitive). Null, empty, a short or
/// long string, a digit or a non-ASCII letter all give null: the seat then
/// shows no flag at all.
String? countryFlagEmoji(String? code) {
  if (code == null || code.length != 2) {
    return null;
  }
  final List<int> points = <int>[];
  for (final int unit in code.toUpperCase().codeUnits) {
    if (unit < 0x41 || unit > 0x5A) {
      return null;
    }
    points.add(_kRegionalA + (unit - 0x41));
  }
  return String.fromCharCodes(points);
}

/// Width factor of the flag's box against its own painted size. A flag is a
/// little wider than the em square it is set in.
const double kCountryFlagWidthFactor = 1.5;

/// The gap callers leave between a flag and the name beside it.
const double kCountryFlagGap = 4;

/// The width [CountryFlag] takes for a name set at [fontSize] under
/// [textScaler], so a caller that fits a name can take it out of the width
/// the name gets.
double countryFlagBoxWidth(double fontSize, TextScaler textScaler) {
  return textScaler.scale(fontSize) * kCountryFlagWidthFactor;
}

/// One flag. Callers build it only when `countryFlagEmoji(code) != null`; a
/// code that is not valid paints nothing and takes no room, as a guard.
class CountryFlag extends StatelessWidget {
  const CountryFlag({
    super.key,
    required this.code,
    required this.fontSize,
    this.scaled = true,
  });

  final String code;

  /// The font size of the name text this flag sits beside, before the text
  /// scale is applied.
  final double fontSize;

  /// False for board art, which is painted at the board's own measure and
  /// never follows the system text scale.
  final bool scaled;

  @override
  Widget build(BuildContext context) {
    final String? emoji = countryFlagEmoji(code);
    if (emoji == null) {
      return const SizedBox.shrink();
    }
    final double size = scaled
        ? MediaQuery.textScalerOf(context).scale(fontSize)
        : fontSize;
    return ExcludeSemantics(
      child: SizedBox(
        width: size * kCountryFlagWidthFactor,
        height: size * 1.2,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            emoji,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(fontSize: size, height: 1),
          ),
        ),
      ),
    );
  }
}
