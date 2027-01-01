// Order 803 ruling 3 (X318, as respecified): the name on home is one line at
// the system text size, at scale 1.0, 1.3 and 2.0 on a 360x640 phone, in
// English and Arabic, as a guest and signed in with the level frame. A chip
// that has no room beside the icons stands under them at the start side. Only
// a name too long for that whole line ends in an ellipsis.
//
// Real fonts and the app theme. The server offers sign-in, so a guest has the
// Google icon in the top row, and a signed-in player has the account and
// record icons: both are the crowded rows. Home animates, so the mount pumps
// fixed durations and never settles.

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/account_key_store.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/end_card_chat_harness.dart' show loadAppFonts;

const String kKey = 'KEY-c803-home-name-0123456789abcdefghij';
const Size kPhone = Size(360, 640);

/// The chip's name at scale 1.0.
const double kNameSize = 14;

/// Side margin of the top row, and the gap between its children.
const double kEdge = 8;

/// What the pencil and its gap add to the chip.
const double kPencilRoom = 22;
const Key kChip = Key('home-name-chip');
const Key kChipSemantics = Key('home-name-chip-semantics');
const Key kText = Key('home-name-chip-text');

const List<String> kNames = <String>['Maximilian', 'عبدالرحمن'];
const List<double> kScales = <double>[1.0, 1.3, 2.0];
const List<String> kLangs = <String>['en', 'ar'];

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/c803_home_name_whole_test.dart '
    '(pass the failing test name to --plain-name)';

class _Google implements GoogleIdTokenSource {
  @override
  Future<String?> idToken(String serverClientId) async => 'tok';

  @override
  Future<void> signOut() async {}
}

class _Server {
  _Server(this.name);

  final String name;

  Future<({int status, String body})> call(
    String method,
    Uri url, {
    String? jsonBody,
    String? bearer,
  }) async {
    switch (url.path) {
      case '/auth/config':
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{'google_client_id': 'web-id'}),
        );
      case '/auth/google':
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{
            'name': name,
            'account_key': kKey,
          }),
        );
      case '/account/profile':
        return (
          status: 200,
          body: jsonEncode(<String, Object?>{
            'name': name,
            'friend_code': 'K7M2Q9XA',
            'level': 27,
            'points': 33800,
            'next_level_points': 36450,
            'wins': 3,
            'losses': 1,
            'games': 4,
            'history': <Object?>[],
          }),
        );
      default:
        return (status: 404, body: '{"code":"NOT_FOUND"}');
    }
  }
}

/// Mounts home and returns every FlutterError it raised.
Future<List<String>> mount(
  WidgetTester tester, {
  required String name,
  required String lang,
  required double scale,
  required bool signedIn,
  Size size = kPhone,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'session.lastName': name,
    'player_rules_agreed': true,
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final AccountService service = AccountService(
    origin: Uri.parse('https://c803.invalid'),
    google: _Google(),
    http: _Server(name).call,
    keys: MemoryAccountKeyStore(),
  );
  await tester.runAsync(() async {
    await service.load();
    if (signedIn) await service.signIn();
  });
  debugAccountServiceOverride = service;
  addTearDown(() => debugAccountServiceOverride = null);
  final List<String> errors = <String>[];
  final FlutterExceptionHandler? before = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails d) =>
      errors.add(d.exceptionAsString());
  try {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: Locale(lang),
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: HomeScreen(
          onToggleLocale: () {},
          controllerFactory: () => RoomController(
            serverUrl: Uri.parse('wss://c803.invalid/ws'),
            connect: (Uri url) async =>
                throw StateError('c803: no transport in this file'),
          ),
          appNoticeFetcher: () async => null,
        ),
      ),
    );
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  } finally {
    FlutterError.onError = before;
  }
  return errors;
}

/// The name as it is painted.
class Drawn {
  Drawn(this.paragraph, this.rect)
    : factor = rect.height / paragraph.size.height;

  final RenderParagraph paragraph;
  final Rect rect;

  /// Shrink applied by transforms above the paragraph.
  final double factor;

  double get fontSize =>
      paragraph.textScaler.scale(paragraph.text.style!.fontSize!) * factor;

  int get lines => paragraph
      .getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: paragraph.text.toPlainText().length,
        ),
      )
      .map((TextBox b) => b.top.round())
      .toSet()
      .length;
}

Drawn drawnName(WidgetTester tester) {
  final Finder rich = find.descendant(
    of: find.byKey(kText),
    matching: find.byType(RichText),
    matchRoot: true,
  );
  expect(rich, findsOneWidget, reason: repro('home-name-chip-text'));
  return Drawn(
    tester.renderObject<RenderParagraph>(rich),
    tester.getRect(rich),
  );
}

Finder pencil() => find.descendant(
  of: find.byKey(kChip),
  matching: find.byIcon(Icons.edit_outlined),
);

String _ltwh(Rect r) => <double>[
  r.left,
  r.top,
  r.width,
  r.height,
].map((double v) => v.toStringAsFixed(1)).join(',');

const Map<String, String> kPinned = <String, String>{
  'Al en guest scale 1.0':
      '8.0,8.0,96.6,48.0 56.0,22.0,14.6,20.0 74.6,23.0,18.0,18.0',
  'Al en signed in scale 1.0': '8.0,8.0,78.0,48.0 59.4,22.0,14.6,20.0',
  'Maximilian en guest scale 1.0':
      '8.0,8.0,163.9,48.0 56.0,22.0,81.9,20.0 141.9,23.0,18.0,18.0',
  'Al ar guest scale 1.0':
      '255.4,8.0,96.6,48.0 289.4,22.0,14.6,20.0 267.4,23.0,18.0,18.0',
  'Al ar signed in scale 1.0': '274.0,8.0,78.0,48.0 286.0,22.0,14.6,20.0',
  'Maximilian ar guest scale 1.0':
      '188.1,8.0,163.9,48.0 222.1,22.0,81.9,20.0 200.1,23.0,18.0,18.0',
};

const List<Key> kTopIcons = <Key>[
  Key('home-google-sign-in'),
  Key('home-account-chip'),
  Key('home-profile'),
  Key('home-sound-toggle'),
  Key('locale-toggle-button'),
];

/// The icon row of the tree before this order, from the start side: distance
/// of each icon's start edge from the start of the screen, and its top.
const Map<String, List<double>> kIconPlaces = <String, List<double>>{
  'guest': <double>[192, 8, 248, 8, 304, 8],
  'signed in': <double>[136, 8, 192, 8, 248, 8, 304, 8],
};

double startOf(Rect r, String lang) =>
    lang == 'ar' ? kPhone.width - r.right : r.left;

/// The icons are where they were, whatever the name does, and the chip is
/// either beside them or directly under them at the start side.
void expectTopRow(
  WidgetTester tester,
  String lang,
  bool signedIn,
  String what, {
  bool orderOfGiving = false,
}) {
  final Rect chip = tester.getRect(find.byKey(kChip));
  final List<Rect> icons = <Rect>[];
  for (final Key key in kTopIcons) {
    final bool wanted = switch (key) {
      const Key('home-google-sign-in') => !signedIn,
      const Key('home-account-chip') => signedIn,
      const Key('home-profile') => signedIn,
      _ => true,
    };
    expect(
      find.byKey(key),
      wanted ? findsOneWidget : findsNothing,
      reason: repro('$what: $key present $wanted'),
    );
    if (!wanted) continue;
    final Rect r = tester.getRect(find.byKey(key));
    icons.add(r);
    expect(
      r.width >= 48 && r.height >= 48,
      isTrue,
      reason: repro('$what: $key stays 48 dp, got ${r.size}'),
    );
    expect(
      r.overlaps(chip),
      isFalse,
      reason: repro('$what: the name chip does not cover $key'),
    );
  }
  final List<double> places = <double>[
    for (final Rect r in icons) ...<double>[startOf(r, lang), r.top],
  ];
  final List<double> before = kIconPlaces[signedIn ? 'signed in' : 'guest']!;
  for (int i = 0; i < before.length; i++) {
    expect(
      places[i],
      closeTo(before[i], 0.5),
      reason: repro(
        '$what: the icons keep their places, expected $before got $places',
      ),
    );
  }
  expect(
    startOf(chip, lang),
    closeTo(kEdge, 0.5),
    reason: repro('$what: chip at the start side, got $chip'),
  );
  final double rowBottom = icons.map((Rect r) => r.bottom).reduce(math.max);
  final double rowTop = icons.map((Rect r) => r.top).reduce(math.min);
  // From the start margin to the first icon, less the gap before it.
  final double beside =
      icons.map((Rect r) => startOf(r, lang)).reduce(math.min) - 2 * kEdge;
  final bool inRow = chip.top < rowBottom && chip.bottom > rowTop;
  if (inRow) {
    expect(
      chip.width,
      lessThanOrEqualTo(beside + 0.5),
      reason: repro('$what: chip in the icon row, $chip, room $beside'),
    );
  } else {
    expect(
      chip.top - rowBottom,
      inInclusiveRange(-0.5, 12),
      reason: repro(
        '$what: chip directly under the icon row, chip $chip, row ends at '
        '$rowBottom',
      ),
    );
  }
  if (!orderOfGiving) return;
  final bool hasPencil = pencil().evaluate().isNotEmpty;
  final double bare = chip.width - (hasPencil ? kPencilRoom : 0);
  if (inRow && !hasPencil) {
    expect(
      bare + kPencilRoom,
      greaterThan(beside - 0.5),
      reason: repro(
        '$what: the pencil went although $bare plus the pencil fits in '
        '$beside',
      ),
    );
  }
  if (!inRow) {
    expect(
      bare,
      greaterThan(beside - 0.5),
      reason: repro(
        '$what: chip left the icon row although $bare fits in $beside',
      ),
    );
    if (!hasPencil) {
      expect(
        bare + kPencilRoom,
        greaterThan(kPhone.width - 2 * kEdge - 0.5),
        reason: repro('$what: on its own line the pencil fits, and is gone'),
      );
    }
  }
}

/// One line, at the system text size, not shrunk.
void expectSystemSize(Drawn d, double scale, String what) {
  expect(d.lines, 1, reason: repro('$what: one line, got ${d.lines}'));
  expect(
    d.factor,
    closeTo(1, 0.01),
    reason: repro('$what: no shrink, painted at factor ${d.factor}'),
  );
  expect(
    d.fontSize,
    closeTo(kNameSize * scale, 0.1),
    reason: repro('$what: system text size, drawn at ${d.fontSize} dp'),
  );
}

void main() {
  setUpAll(loadAppFonts);

  group('a ten letter name is whole on home', () {
    for (final String name in kNames) {
      for (final String lang in kLangs) {
        for (final double scale in kScales) {
          for (final bool signedIn in <bool>[false, true]) {
            final String what =
                '$name $lang scale $scale '
                '${signedIn ? 'signed in' : 'guest'} 360x640';

            testWidgets(what, (WidgetTester tester) async {
              final List<String> errors = await mount(
                tester,
                name: name,
                lang: lang,
                scale: scale,
                signedIn: signedIn,
              );
              expect(errors, isEmpty, reason: repro('$what: $errors'));
              expect(
                find.byKey(const Key('home-name-chip-level')),
                signedIn ? findsOneWidget : findsNothing,
                reason: repro('$what: level frame'),
              );
              final Drawn d = drawnName(tester);
              expect(
                d.paragraph.text.toPlainText(),
                name,
                reason: repro('$what: the painted string'),
              );
              expect(
                d.paragraph.didExceedMaxLines,
                isFalse,
                reason: repro(
                  '$what: whole name expected, it is cut (box '
                  '${d.paragraph.size}, maxLines ${d.paragraph.maxLines})',
                ),
              );
              if (!d.paragraph.softWrap) {
                final double need = d.paragraph.getMaxIntrinsicWidth(
                  double.infinity,
                );
                expect(
                  need,
                  lessThanOrEqualTo(d.paragraph.size.width + 0.5),
                  reason: repro('$what: one line clipped, needs $need'),
                );
              }
              expectSystemSize(d, scale, what);
              final Rect chip = tester.getRect(find.byKey(kChip));
              expect(
                d.rect.left >= chip.left - 0.5 &&
                    d.rect.right <= chip.right + 0.5 &&
                    d.rect.top >= chip.top - 0.5 &&
                    d.rect.bottom <= chip.bottom + 0.5,
                isTrue,
                reason: repro('$what: name ${d.rect} inside chip $chip'),
              );
              expect(
                chip.left >= 0 && chip.right <= kPhone.width && chip.top >= 0,
                isTrue,
                reason: repro('$what: chip on screen, $chip'),
              );
              expect(
                chip.height,
                greaterThanOrEqualTo(48),
                reason: repro('$what: chip target height ${chip.height}'),
              );
              expectTopRow(tester, lang, signedIn, what, orderOfGiving: true);
            });
          }
        }
      }
    }
  });

  group('the whole chip is the button, with or without the pencil', () {
    for (final String lang in kLangs) {
      testWidgets('TalkBack and a tap, $lang scale 2.0', (
        WidgetTester tester,
      ) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await mount(
          tester,
          name: 'Maximilian',
          lang: lang,
          scale: 2.0,
          signedIn: false,
        );
        final AppLocalizations loc = await AppLocalizations.delegate.load(
          Locale(lang),
        );
        expect(
          tester.getSemantics(find.byKey(kChipSemantics)),
          matchesSemantics(
            label: loc.homeNameChipLabel('Maximilian'),
            isButton: true,
            hasTapAction: true,
          ),
          reason: repro('$lang scale 2.0: the chip node'),
        );
        await tester.tap(find.byKey(kChip));
        for (int i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(
          find.byKey(const Key('home-name-dialog')),
          findsOneWidget,
          reason: repro('$lang scale 2.0: a tap on the chip opens the dialog'),
        );
        semantics.dispose();
      });
    }
  });

  group('the pencil stays when the name fits beside it', () {
    for (final String lang in kLangs) {
      testWidgets('a wide screen at scale 2.0, $lang', (
        WidgetTester tester,
      ) async {
        await mount(
          tester,
          name: 'Maximilian',
          lang: lang,
          scale: 2.0,
          signedIn: false,
          size: const Size(800, 1280),
        );
        expect(pencil(), findsOneWidget, reason: repro('$lang: wide pencil'));
        expect(
          drawnName(tester).paragraph.didExceedMaxLines,
          isFalse,
          reason: repro('$lang: wide name'),
        );
      });

      testWidgets('a two letter name on the phone at scale 1.0, $lang', (
        WidgetTester tester,
      ) async {
        await mount(
          tester,
          name: 'Al',
          lang: lang,
          scale: 1.0,
          signedIn: false,
        );
        expect(pencil(), findsOneWidget, reason: repro('$lang: Al pencil'));
      });
    }
  });

  // Measured on the tree before this order, where these names already fit.
  group('at scale 1.0 a chip that fits is as it was', () {
    for (final String lang in kLangs) {
      for (final (String name, bool signedIn) in const <(String, bool)>[
        ('Al', false),
        ('Al', true),
        ('Maximilian', false),
      ]) {
        final String what =
            '$name $lang ${signedIn ? 'signed in' : 'guest'} scale 1.0';
        testWidgets(what, (WidgetTester tester) async {
          await mount(
            tester,
            name: name,
            lang: lang,
            scale: 1.0,
            signedIn: signedIn,
          );
          // Today a signed in chip on this phone is too narrow for the pencil.
          expect(
            pencil(),
            signedIn ? findsNothing : findsOneWidget,
            reason: repro('$what: pencil'),
          );
          final String got = <Rect>[
            tester.getRect(find.byKey(kChip)),
            tester.getRect(find.byKey(kText)),
            if (!signedIn) tester.getRect(pencil()),
          ].map(_ltwh).join(' ');
          expect(
            got,
            kPinned[what],
            reason: repro('$what: chip, name, pencil (left,top,width,height)'),
          );
        });
      }
    }
  });

  group('only a name too long for the whole line ends in an ellipsis', () {
    for (final String lang in kLangs) {
      for (final bool signedIn in <bool>[false, true]) {
        final String what =
            '20 wide letters $lang scale 2.0 '
            '${signedIn ? 'signed in' : 'guest'}';
        testWidgets(what, (WidgetTester tester) async {
          final List<String> errors = await mount(
            tester,
            name: 'W' * 20,
            lang: lang,
            scale: 2.0,
            signedIn: signedIn,
          );
          expect(errors, isEmpty, reason: repro('$what: $errors'));
          final Drawn d = drawnName(tester);
          expectSystemSize(d, 2.0, what);
          expect(
            d.paragraph.overflow,
            TextOverflow.ellipsis,
            reason: repro('$what: ends in an ellipsis'),
          );
          expect(
            d.paragraph.didExceedMaxLines,
            isTrue,
            reason: repro('$what: this name cannot fit one line'),
          );
          final Rect chip = tester.getRect(find.byKey(kChip));
          expect(
            chip.width,
            closeTo(kPhone.width - 2 * kEdge, 1),
            reason: repro('$what: cut only after the whole line, got $chip'),
          );
          expectTopRow(tester, lang, signedIn, what);
        });
      }
    }
  });
}
