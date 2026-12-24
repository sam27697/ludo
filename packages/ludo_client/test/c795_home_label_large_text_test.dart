// Work order 795: the labels of Home's three play buttons stay whole at large
// text on a 360x640 phone, in English and Arabic.
//
// Font loading, the textScaler override through MaterialApp.builder and the
// HomeScreen harness follow test/large_text_home_test.dart. Home runs
// animations, so the mount pumps fixed durations and never settles.
//
// "Whole" is judged on what is painted: one line scaled down and a wrap onto
// several lines both pass, an ellipsis or a clipped line fails. The painted
// line height and the button height are read through every transform.
//
// A scale 2.0 case mounts scale 1.0 first to take its own baseline, so no case
// depends on another having run.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

const Size _phone = Size(360, 640);
const List<double> _scales = <double>[1.0, 1.3, 2.0];
const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];
const double _minButtonHeight = 48;
const double _tolerance = 0.5;

typedef _Label = String Function(AppLocalizations loc);

final Map<String, _Label> _buttons = <String, _Label>{
  'home-random-button': (AppLocalizations loc) => loc.homeRandomGameButton,
  'home-friends-button': (AppLocalizations loc) => loc.homeFriendsButton,
  'home-computer-button': (AppLocalizations loc) => loc.homeComputerButton,
};

/// What one mount painted for one button.
class _Painted {
  _Painted({
    required this.button,
    required this.label,
    required this.lineHeight,
    required this.faults,
  });

  final Rect button;
  final Rect label;
  final double lineHeight;

  /// Every way the label is not whole; empty when it is.
  final List<String> faults;
}

RoomController _unusedController() {
  return RoomController(
    serverUrl: Uri.parse('wss://c795-home-label-test.invalid/ws'),
    connect: (Uri url) async {
      throw StateError('c795: the connector must not open a transport');
    },
  );
}

Widget _harness({required Locale locale, required double textScale}) {
  return MaterialApp(
    theme: buildAppTheme(),
    locale: locale,
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    builder: (BuildContext context, Widget? child) {
      final MediaQueryData data = MediaQuery.of(context);
      return MediaQuery(
        data: data.copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
    },
    home: HomeScreen(
      onToggleLocale: () {},
      controllerFactory: _unusedController,
      appNoticeFetcher: () async => null,
    ),
  );
}

Future<void> _loadAppFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();

  final FontLoader poppins = FontLoader('Poppins');
  for (final String asset in const <String>[
    'fonts/Poppins-Regular.ttf',
    'fonts/Poppins-Medium.ttf',
    'fonts/Poppins-SemiBold.ttf',
    'fonts/Poppins-Bold.ttf',
  ]) {
    poppins.addFont(rootBundle.load(asset));
  }
  await poppins.load();

  final FontLoader notoSansArabic = FontLoader('Noto Sans Arabic');
  for (final String asset in const <String>[
    'fonts/NotoSansArabic-Regular.ttf',
    'fonts/NotoSansArabic-Bold.ttf',
  ]) {
    notoSansArabic.addFont(rootBundle.load(asset));
  }
  await notoSansArabic.load();
}

/// Lays the paragraph's own text out again with no line limit and no ellipsis,
/// at the painted width, and reports what the painted box does not hold.
_Painted _measure(WidgetTester tester, String key, String text) {
  final Finder button = find.byKey(Key(key));
  final Finder label = find.descendant(of: button, matching: find.text(text));
  expect(
    label,
    findsOneWidget,
    reason: '$key: expected the full label "$text" inside the button',
  );
  final Finder rich = find.descendant(
    of: label,
    matching: find.byType(RichText),
  );
  final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(rich);
  final Size box = paragraph.size;
  final Rect painted = tester.getRect(rich);

  final TextPainter whole =
      TextPainter(
        text: paragraph.text,
        textAlign: paragraph.textAlign,
        textDirection: paragraph.textDirection,
        textScaler: paragraph.textScaler,
        locale: paragraph.locale,
        strutStyle: paragraph.strutStyle,
        textWidthBasis: paragraph.textWidthBasis,
        textHeightBehavior: paragraph.textHeightBehavior,
      )..layout(
        maxWidth: paragraph.softWrap ? box.width + _tolerance : double.infinity,
      );
  final double neededWidth = whole.computeLineMetrics().fold<double>(
    0,
    (double widest, line) => math.max(widest, line.width),
  );
  final double neededHeight = whole.height;
  final int neededLines = whole.computeLineMetrics().length;
  whole.dispose();

  final List<String> faults = <String>[
    if (paragraph.text.toPlainText() != text)
      'painted string is "${paragraph.text.toPlainText()}"',
    if (paragraph.didExceedMaxLines)
      'didExceedMaxLines is true (maxLines ${paragraph.maxLines}, '
          'overflow ${paragraph.overflow.name})',
    if (neededWidth > box.width + _tolerance)
      'needs ${neededWidth.toStringAsFixed(1)} px of width, has '
          '${box.width.toStringAsFixed(1)}',
    if (neededHeight > box.height + _tolerance)
      'needs $neededLines line(s), ${neededHeight.toStringAsFixed(1)} px of '
          'height, has ${box.height.toStringAsFixed(1)}',
  ];
  final int paintedLines = math.max(
    1,
    math.min(neededLines, paragraph.maxLines ?? neededLines),
  );
  return _Painted(
    button: tester.getRect(button),
    label: painted,
    lineHeight: painted.height / paintedLines,
    faults: faults,
  );
}

/// Mounts a fresh Home, checks all three play buttons are there, measures the
/// one under [key] and unmounts. FlutterErrors land in [errors].
Future<_Painted> _mountAndMeasure(
  WidgetTester tester, {
  required Locale locale,
  required double textScale,
  required String key,
  required List<String> errors,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  currentAppNotice.value = AppNotice.defaults;
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  final FlutterExceptionHandler? previous = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    errors.add('scale $textScale: ${details.exceptionAsString()}');
  };
  try {
    await tester.pumpWidget(_harness(locale: locale, textScale: textScale));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 1));
    FlutterError.onError = previous;

    for (final String each in _buttons.keys) {
      expect(
        find.byKey(Key(each)),
        findsOneWidget,
        reason:
            '${locale.languageCode} scale $textScale: expected $each on home '
            'with the default notice and empty preferences',
      );
    }
    final AppLocalizations loc = await AppLocalizations.delegate.load(locale);
    final _Painted result = _measure(tester, key, _buttons[key]!(loc));

    FlutterError.onError = (FlutterErrorDetails details) {
      errors.add('scale $textScale unmount: ${details.exceptionAsString()}');
    };
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    return result;
  } finally {
    FlutterError.onError = previous;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  }
}

void main() {
  setUpAll(_loadAppFonts);

  for (final Locale locale in _locales) {
    for (final double scale in _scales) {
      for (final String key in _buttons.keys) {
        final String scenario =
            '${_phone.width.toInt()}x${_phone.height.toInt()} '
            '${locale.languageCode} scale ${scale.toStringAsFixed(1)} $key';

        testWidgets('$scenario: the label is whole', (tester) async {
          final List<String> errors = <String>[];
          final _Painted? normal = scale == 2.0
              ? await _mountAndMeasure(
                  tester,
                  locale: locale,
                  textScale: 1.0,
                  key: key,
                  errors: errors,
                )
              : null;
          final _Painted now = await _mountAndMeasure(
            tester,
            locale: locale,
            textScale: scale,
            key: key,
            errors: errors,
          );

          final List<String> reds = <String>[
            for (final String error in errors)
              'expected no FlutterError, got $error',
            for (final String fault in now.faults)
              'expected the whole label, $fault',
            if (now.label.left < now.button.left - _tolerance ||
                now.label.top < now.button.top - _tolerance ||
                now.label.right > now.button.right + _tolerance ||
                now.label.bottom > now.button.bottom + _tolerance)
              'expected the painted label inside the button, label '
                  '${now.label}, button ${now.button}',
            if (now.button.height < _minButtonHeight - _tolerance)
              'expected a button at least $_minButtonHeight px high, got '
                  '${now.button.height}',
            if (normal != null &&
                now.button.height < normal.button.height - _tolerance)
              'expected a button no lower than at scale 1.0 '
                  '(${normal.button.height}), got ${now.button.height}',
            if (normal != null &&
                now.lineHeight < normal.lineHeight - _tolerance)
              'expected a painted line no smaller than at scale 1.0 '
                  '(${normal.lineHeight.toStringAsFixed(1)} px), got '
                  '${now.lineHeight.toStringAsFixed(1)} px',
          ];
          expect(
            reds,
            isEmpty,
            reason: reds.map((String red) => '$scenario: $red').join('\n'),
          );
        });
      }
    }
  }
}
