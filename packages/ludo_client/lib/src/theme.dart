import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Brand colours for ProveFair Ludo. Felt-table teal and cool mint paper: not the
/// Material 3 default purple, not cream-and-terracotta, not a dark theme.
abstract final class LudoColors {
  static const Color feltDeep = Color(0xFF0A3D38);
  static const Color feltMid = Color(0xFF14665C);
  static const Color feltLight = Color(0xFF2A8F82);

  /// Cool mint paper. Deliberately off the warm-cream #F4F1EA cliché.
  static const Color paper = Color(0xFFEEF6F3);
  static const Color paperElevated = Color(0xFFF7FBFA);

  static const Color ink = Color(0xFF0A2A27);
  static const Color inkMuted = Color(0xFF3D5F5A);

  static const Color dieFace = Color(0xFFFAF7F0);
  static const Color dieEdge = Color(0xFF0A2A27);

  static const Color action = Color(0xFF0F6B5F);
  static const Color actionOn = Color(0xFFF7FBFA);

  /// Status / feedback. Material error red, named once for the paintbox.
  static const Color error = Color(0xFFB3261E);

  /// A legal-move ring on the board (the green pulse a tappable token
  /// carries). Distinct from any seat colour so it reads as a status, not a
  /// fifth player.
  static const Color success = Color(0xFF00C853);

  /// Soft mint washes behind the home felt composition (not flat paper).
  static const Color paperWashTop = Color(0xFFD8EEE8);
  static const Color paperWashBottom = Color(0xFFD2E8E2);

  /// C-243: warm gold for the winner's end-card title and celebration only.
  /// Never a seat colour and never used for anything but "you won".
  static const Color gold = Color(0xFFD4AF37);

  /// C-609: the outline under gold text (the winner's end-card title), the
  /// same hue as [gold] at HSL lightness 0.25, 6.88:1 on [paperElevated].
  /// Derived from [gold] so the palette stays one gold. Never a fill and
  /// never a seat colour.
  static final Color goldInk = HSLColor.fromColor(gold)
      .withLightness(0.25)
      .toColor();

  /// Seat colours: single source for board yards/tokens and the brand die.
  static const List<Color> seats = <Color>[
    Color(0xFFD32F2F),
    Color(0xFF388E3C),
    Color(0xFFFBC02D),
    Color(0xFF1976D2),
  ];
}

/// WCAG contrast ratio of two colours, the larger luminance over the
/// smaller, both offset by 0.05 per the standard formula.
double contrastRatio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double lighter = math.max(la, lb);
  final double darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

/// [seat] as text ink on [surface]. Returned unchanged when it already reaches
/// the 3:1 large-text floor; otherwise the same hue and saturation with the
/// HSL lightness lowered in small steps until the ratio first reaches 3.0.
/// Only text uses this; seat colours on the board, tokens and discs stay raw.
Color readableSeatInk(Color seat, Color surface) {
  const double floor = 3.0;
  if (contrastRatio(seat, surface) >= floor) {
    return seat;
  }
  final HSLColor hsl = HSLColor.fromColor(seat);
  Color ink = seat;
  for (double l = hsl.lightness - 0.01; l >= 0.0; l -= 0.01) {
    ink = hsl.withLightness(l).toColor();
    if (contrastRatio(ink, surface) >= floor) {
      return ink;
    }
  }
  return ink;
}

/// Whichever of [LudoColors.actionOn] (this paintbox's existing near-white,
/// the ink every action-coloured surface already sits on) or [LudoColors.ink]
/// contrasts more against [background] -- C-248 rule 1's "contrasting ink",
/// with no new literal white: the order's "use an existing colour" applies
/// here even though actionOn needs no opacity change to read.
Color contrastingInk(Color background) {
  final double lightContrast = contrastRatio(background, LudoColors.actionOn);
  final double darkContrast = contrastRatio(background, LudoColors.ink);
  return lightContrast >= darkContrast ? LudoColors.actionOn : LudoColors.ink;
}

/// Dark-mode brand colours. Sample ink/paper and action/paper pairs meet
/// WCAG AA (at least 4.5:1). Wired for stubs and future dark ThemeData.
abstract final class LudoColorsDark {
  static const Color paper = Color(0xFF0A1F1C);
  static const Color paperElevated = Color(0xFF12302B);
  static const Color ink = Color(0xFFEEF6F3);
  static const Color inkMuted = Color(0xFF9BB5B0);
  static const Color action = Color(0xFF5CDBB8);
  static const Color actionOn = Color(0xFF0A1F1C);
  static const Color felt = Color(0xFF14665C);
}

/// Latin UI face. Arabic falls back to Noto Sans Arabic via [fontFamilyFallback].
const String kLudoFontFamily = 'Poppins';
const List<String> kLudoFontFallbacks = <String>['Noto Sans Arabic'];

/// Named type-token sizes. Screens and themes reference these, not literals.
const double kTypeTitle = 18;
const double kTypeLabel = 16;
const double kTypeCode = 13;

/// The smallest size the app draws running text at (the fairness line on home).
const double kTypeNote = 12;

/// Motion duration tokens: short UI at most 300ms, long transitions at most 500ms.
const Duration kMotionShort = Duration(milliseconds: 200);
const Duration kMotionLong = Duration(milliseconds: 400);

/// Single control radius role used across buttons, inputs, chips, snackbars.
const double kRadiusControl = 12;

/// Named spacing tokens for EdgeInsets. 4 / 8 / 12 / 16 / 20 / 24 / 32 on
/// the 4/8 scale (tokens.md space-1 through space-7).
const double kSpace1 = 4;
const double kSpace2 = 8;
const double kSpace3 = 12;
const double kSpace4 = 16;
const double kSpace5 = 20;
const double kSpace6 = 24;
const double kSpace7 = 32;

/// Tighter than [kSpace1]: the vertical padding inside a compact in-card
/// badge (the lobby seat card's "You" chip), where the card's own padding
/// already carries the larger spacing around the badge itself.
const double kSpaceTight = 2;

/// Brand colours and motion readable from [Theme.of] via ThemeExtension.
@immutable
class LudoBrand extends ThemeExtension<LudoBrand> {
  const LudoBrand({
    required this.action,
    required this.ink,
    required this.paper,
    required this.felt,
    required this.motionShort,
    required this.motionLong,
  });

  final Color action;
  final Color ink;
  final Color paper;
  final Color felt;
  final Duration motionShort;
  final Duration motionLong;

  static const LudoBrand light = LudoBrand(
    action: LudoColors.action,
    ink: LudoColors.ink,
    paper: LudoColors.paper,
    felt: LudoColors.feltDeep,
    motionShort: kMotionShort,
    motionLong: kMotionLong,
  );

  static const LudoBrand dark = LudoBrand(
    action: LudoColorsDark.action,
    ink: LudoColorsDark.ink,
    paper: LudoColorsDark.paper,
    felt: LudoColorsDark.felt,
    motionShort: kMotionShort,
    motionLong: kMotionLong,
  );

  @override
  LudoBrand copyWith({
    Color? action,
    Color? ink,
    Color? paper,
    Color? felt,
    Duration? motionShort,
    Duration? motionLong,
  }) {
    return LudoBrand(
      action: action ?? this.action,
      ink: ink ?? this.ink,
      paper: paper ?? this.paper,
      felt: felt ?? this.felt,
      motionShort: motionShort ?? this.motionShort,
      motionLong: motionLong ?? this.motionLong,
    );
  }

  @override
  LudoBrand lerp(ThemeExtension<LudoBrand>? other, double t) {
    if (other is! LudoBrand) {
      return this;
    }
    return LudoBrand(
      action: Color.lerp(action, other.action, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      paper: Color.lerp(paper, other.paper, t)!,
      felt: Color.lerp(felt, other.felt, t)!,
      motionShort: t < 0.5 ? motionShort : other.motionShort,
      motionLong: t < 0.5 ? motionLong : other.motionLong,
    );
  }
}

TextTheme _ludoTextTheme(TextTheme base) {
  TextStyle face(TextStyle? s) => (s ?? const TextStyle()).copyWith(
    fontFamily: kLudoFontFamily,
    fontFamilyFallback: kLudoFontFallbacks,
  );

  return base.copyWith(
    displayLarge: face(base.displayLarge),
    displayMedium: face(base.displayMedium),
    displaySmall: face(base.displaySmall),
    headlineLarge: face(base.headlineLarge)
        .copyWith(fontWeight: FontWeight.w700),
    headlineMedium: face(base.headlineMedium)
        .copyWith(fontWeight: FontWeight.w700),
    headlineSmall: face(base.headlineSmall)
        .copyWith(fontWeight: FontWeight.w600),
    titleLarge: face(base.titleLarge).copyWith(fontWeight: FontWeight.w600),
    titleMedium: face(base.titleMedium),
    titleSmall: face(base.titleSmall),
    bodyLarge: face(base.bodyLarge),
    bodyMedium: face(base.bodyMedium),
    bodySmall: face(base.bodySmall),
    labelLarge: face(base.labelLarge).copyWith(fontWeight: FontWeight.w600),
    labelMedium: face(base.labelMedium),
    labelSmall: face(base.labelSmall),
  );
}

/// Shared Material theme. Hand-built [ColorScheme] from [LudoColors] only:
/// no seed-derived slots, so every role is a brand or seat token.
ThemeData buildAppTheme() {
  const ColorScheme scheme = ColorScheme(
    brightness: Brightness.light,
    primary: LudoColors.action,
    onPrimary: LudoColors.actionOn,
    primaryContainer: LudoColors.feltLight,
    onPrimaryContainer: LudoColors.ink,
    secondary: LudoColors.feltMid,
    onSecondary: LudoColors.actionOn,
    secondaryContainer: LudoColors.paperWashTop,
    onSecondaryContainer: LudoColors.ink,
    tertiary: LudoColors.feltDeep,
    onTertiary: LudoColors.actionOn,
    tertiaryContainer: LudoColors.paperWashBottom,
    onTertiaryContainer: LudoColors.ink,
    error: LudoColors.error,
    onError: LudoColors.actionOn,
    errorContainer: LudoColors.paperWashTop,
    onErrorContainer: LudoColors.ink,
    surface: LudoColors.paperElevated,
    onSurface: LudoColors.ink,
    surfaceDim: LudoColors.paperWashBottom,
    surfaceBright: LudoColors.paperElevated,
    surfaceContainerLowest: LudoColors.dieFace,
    surfaceContainerLow: LudoColors.paper,
    surfaceContainer: LudoColors.paperWashTop,
    surfaceContainerHigh: LudoColors.paperWashBottom,
    surfaceContainerHighest: LudoColors.paperWashBottom,
    onSurfaceVariant: LudoColors.inkMuted,
    outline: LudoColors.feltMid,
    outlineVariant: LudoColors.feltLight,
    shadow: LudoColors.ink,
    scrim: LudoColors.feltDeep,
    inverseSurface: LudoColors.feltDeep,
    onInverseSurface: LudoColors.paper,
    inversePrimary: LudoColors.feltLight,
    surfaceTint: LudoColors.action,
  );

  final ThemeData base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: LudoColors.paper,
    fontFamily: kLudoFontFamily,
    fontFamilyFallback: kLudoFontFallbacks,
    extensions: const <ThemeExtension<dynamic>>[LudoBrand.light],
  );

  return base.copyWith(
    textTheme: _ludoTextTheme(base.textTheme),
    primaryTextTheme: _ludoTextTheme(base.primaryTextTheme),
    appBarTheme: AppBarTheme(
      backgroundColor: LudoColors.paperElevated,
      foregroundColor: LudoColors.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        fontFamily: kLudoFontFamily,
        fontFamilyFallback: kLudoFontFallbacks,
        fontWeight: FontWeight.w600,
        fontSize: kTypeTitle,
        color: LudoColors.ink,
      ),
    ),
    // AppBar only threads foreground into IconTheme / IconButtonTheme, never
    // TextButtonTheme — so a locale toggle TextButton must be set here once.
    // Disabled inkMuted keeps secondary actions AA on paper/surface.
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: scheme.onSurface,
        disabledForegroundColor: LudoColors.inkMuted,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: LudoColors.action,
        foregroundColor: LudoColors.actionOn,
        // Explicit disabled ink so host Start waiting-reason stays ≥4.5:1
        // on paper/surface (Material's default 0.38 onSurface does not).
        disabledForegroundColor: LudoColors.inkMuted,
        disabledBackgroundColor: LudoColors.paperElevated,
        elevation: 0,
        padding: const EdgeInsets.symmetric(
          horizontal: kSpace5,
          vertical: kSpace3,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kRadiusControl),
        ),
        textStyle: const TextStyle(
          fontFamily: kLudoFontFamily,
          fontFamilyFallback: kLudoFontFallbacks,
          fontWeight: FontWeight.w600,
          fontSize: kTypeLabel,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: LudoColors.ink,
        disabledForegroundColor: LudoColors.inkMuted,
        side: const BorderSide(color: LudoColors.feltMid, width: 1.2),
        padding: const EdgeInsets.symmetric(
          horizontal: kSpace4,
          vertical: kSpace3,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kRadiusControl),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: LudoColors.paperElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusControl),
        borderSide: const BorderSide(color: LudoColors.feltLight),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusControl),
        borderSide: BorderSide(
          color: LudoColors.feltLight.withValues(alpha: 0.7),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusControl),
        borderSide: const BorderSide(color: LudoColors.action, width: 1.6),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(kRadiusControl),
        borderSide: BorderSide(color: scheme.error),
      ),
      labelStyle: const TextStyle(color: LudoColors.inkMuted),
      hintStyle: TextStyle(color: LudoColors.inkMuted.withValues(alpha: 0.7)),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.comfortable,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kRadiusControl),
          ),
        ),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return LudoColors.actionOn;
          }
          return LudoColors.ink;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return LudoColors.action;
          }
          return LudoColors.paperElevated;
        }),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: LudoColors.action,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: LudoColors.feltDeep,
      contentTextStyle: const TextStyle(
        fontFamily: kLudoFontFamily,
        fontFamilyFallback: kLudoFontFallbacks,
        color: LudoColors.actionOn,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusControl),
      ),
    ),
  );
}

/// Full-bleed felt atmosphere used behind the home composition. A soft
/// vertical wash plus a soft radial light so the screen does not read as a
/// flat fill, without competing with the die mark. No straight lines: a
/// ruled pattern reads as graph paper.
class FeltBackdrop extends StatelessWidget {
  const FeltBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            LudoColors.paperWashTop,
            LudoColors.paper,
            LudoColors.paperWashBottom,
          ],
          stops: <double>[0.0, 0.45, 1.0],
        ),
      ),
      child: CustomPaint(painter: const _FeltGrainPainter(), child: child),
    );
  }
}

class _FeltGrainPainter extends CustomPainter {
  const _FeltGrainPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final Paint wash = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0, -0.35),
        radius: 1.05,
        colors: <Color>[
          LudoColors.feltLight.withValues(alpha: 0.18),
          Colors.transparent,
        ],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, wash);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
