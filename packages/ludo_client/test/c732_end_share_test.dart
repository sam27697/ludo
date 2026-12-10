// Acceptance tests for order 732: one-tap share of the result and its verify
// link from the end card.
//
// Written from the contract in work/ludo/orders/732-end-share.md (Behaviour
// 1-8). Expected share texts are built from the generated localizations the
// pumped context hands out; only the ARB values themselves (case 11) are
// pinned as literals. Waiting is on conditions: bounded loops of short pumps.
//
// Run from packages/ludo_client:
//   flutter test test/c732_end_share_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/board.dart' show placeWord;
import 'package:ludo_client/src/end_card.dart';
import 'package:ludo_client/src/theme.dart' show LudoColors, buildAppTheme;

const Key _shareKey = Key('end-card-share-button');
const Key _verifyKey = Key('game-screen-verify-button');

const String _url = 'https://c732-share.invalid/v/game-one';

const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];

/// Which share text the contract says a card must send.
enum _Kind { win, place2, place3, played }

class _Case {
  const _Case(
    this.name,
    this.kind, {
    this.mySeat = 0,
    this.winnerSeat = 0,
    this.myPlace,
    this.places = const <EndCardPlace>[],
    this.iAmOut = false,
  });

  final String name;
  final _Kind kind;
  final int? mySeat;
  final int? winnerSeat;
  final int? myPlace;
  final List<EndCardPlace> places;
  final bool iAmOut;
}

const List<EndCardPlace> _placesFirst = <EndCardPlace>[
  EndCardPlace(seat: 0, name: 'Sam', place: 1, out: false),
  EndCardPlace(seat: 1, name: 'Bob', place: 2, out: false),
  EndCardPlace(seat: 2, name: 'Eve', place: 3, out: false),
];

const List<_Case> _cases = <_Case>[
  _Case('win with places', _Kind.win, myPlace: 1, places: _placesFirst),
  _Case('win on old ruleset', _Kind.win),
  _Case('place 2', _Kind.place2, mySeat: 1, myPlace: 2, places: _placesFirst),
  _Case('place 3', _Kind.place3, mySeat: 2, myPlace: 3, places: _placesFirst),
  _Case('loss with no places list', _Kind.played, mySeat: 1, winnerSeat: 2),
  _Case('spectator', _Kind.played, mySeat: null),
  _Case(
    'out with place 1',
    _Kind.played,
    myPlace: 1,
    places: _placesFirst,
    iAmOut: true,
  ),
  _Case(
    'out with place 2',
    _Kind.played,
    mySeat: 1,
    myPlace: 2,
    places: _placesFirst,
    iAmOut: true,
  ),
  _Case('out on old ruleset, own seat won', _Kind.played, iAmOut: true),
];

// --- arb files as plain JSON ----------------------------------------------------

Map<String, Object?> _arb(String lang) =>
    jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
        as Map<String, Object?>;

// --- harness ------------------------------------------------------------------

Widget _app(Locale locale, Widget home, double textScale) {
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
    home: home,
  );
}

String _tag(String caseName, Locale l, [String? extra]) =>
    'scenario "$caseName", ${l.languageCode}${extra == null ? '' : ', $extra'}';

/// Mounts one end card. [fair] adds a fairCheck source whose load never
/// completes, so the card stays in its checking state without timers.
Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required _Case c,
  required String? verifyUrl,
  Future<void> Function(String text)? shareText,
  bool fair = false,
  double textScale = 1.0,
  Size surface = const Size(800, 1400),
}) async {
  await tester.binding.setSurfaceSize(surface);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final Completer<List<dynamic>> never = Completer<List<dynamic>>();
  await tester.pumpWidget(
    _app(
      locale,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: EndCard(
            mySeat: c.mySeat,
            winnerSeat: c.winnerSeat,
            winnerName: c.winnerSeat == null ? null : 'Sam',
            seatColors: LudoColors.seats,
            stats: null,
            verifyUrl: verifyUrl,
            onVerify: () {},
            onNewTable: () {},
            onRematch: () {},
            places: c.places,
            myPlace: c.myPlace,
            iAmOut: c.iAmOut,
            shareText: shareText,
            fairCheck: fair
                ? EndCardFairSource(
                    gameId: 'c732-game',
                    chainCommit: 'c732-commit',
                    loadFrames: () async {
                      await never.future;
                      return const [];
                    },
                  )
                : null,
          ),
        ),
      ),
      textScale,
    ),
  );
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

AppLocalizations _loc(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(EndCard)));

String _expectedText(AppLocalizations loc, _Kind kind, String url) {
  switch (kind) {
    case _Kind.win:
      return loc.endShareWin(url);
    case _Kind.place2:
      return loc.endSharePlace(placeWord(loc, 2), url);
    case _Kind.place3:
      return loc.endSharePlace(placeWord(loc, 3), url);
    case _Kind.played:
      return loc.endSharePlayed(url);
  }
}

Future<void> _tapShare(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(_shareKey));
  await tester.pump();
  await tester.tap(find.byKey(_shareKey));
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  for (final Locale locale in _locales) {
    final String lang = locale.languageCode;

    group('end share, $lang', () {
      // 1, 2, 3, 4, 5: the text sent per variant.
      for (final _Case c in _cases) {
        testWidgets('text: ${c.name}', (WidgetTester tester) async {
          final String tag = _tag(c.name, locale);
          final List<String> sent = <String>[];
          await _mount(
            tester,
            locale: locale,
            c: c,
            verifyUrl: _url,
            shareText: (String text) async {
              sent.add(text);
            },
          );
          expect(
            find.byKey(_shareKey),
            findsOneWidget,
            reason: '$tag: expected end-card-share-button with a verifyUrl',
          );
          await _tapShare(tester);
          final String want = _expectedText(_loc(tester), c.kind, _url);
          expect(
            sent.length,
            1,
            reason:
                '$tag: expected exactly one shareText call after one tap, '
                'got ${sent.length}: $sent',
          );
          expect(
            sent.single,
            want,
            reason: '$tag: expected share text (${c.kind.name}) "$want"',
          );
          expect(
            sent.single.contains(_url),
            isTrue,
            reason: '$tag: share text must carry the verifyUrl exactly',
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$tag: a framework exception was thrown',
          );
        });
      }

      // 6 and 7: absent without a link, present iff verify present.
      for (final String? url in <String?>[null, '']) {
        final String urlLabel = url == null ? 'verifyUrl null' : "verifyUrl ''";
        for (final bool fair in <bool>[false, true]) {
          testWidgets(
            'absent: $urlLabel, ${fair ? 'with' : 'without'} fairCheck',
            (WidgetTester tester) async {
              for (final _Case c in _cases) {
                final String tag = _tag(
                  c.name,
                  locale,
                  '$urlLabel, fairCheck $fair',
                );
                await _mount(
                  tester,
                  locale: locale,
                  c: c,
                  verifyUrl: url,
                  fair: fair,
                );
                expect(
                  find.byKey(_verifyKey),
                  findsNothing,
                  reason: '$tag: game-screen-verify-button must be absent',
                );
                expect(
                  find.byKey(_shareKey),
                  findsNothing,
                  reason:
                      '$tag: end-card-share-button must be absent with no '
                      'link, nothing worth sharing',
                );
                await tester.pumpWidget(const SizedBox.shrink());
              }
            },
          );
        }
      }

      testWidgets('parity: share present iff verify present', (
        WidgetTester tester,
      ) async {
        for (final _Case c in _cases) {
          for (final String? url in <String?>[_url, null, '']) {
            final String tag = _tag(c.name, locale, 'verifyUrl "$url"');
            await _mount(tester, locale: locale, c: c, verifyUrl: url);
            final bool verify = find.byKey(_verifyKey).evaluate().isNotEmpty;
            final bool share = find.byKey(_shareKey).evaluate().isNotEmpty;
            expect(
              share,
              verify,
              reason:
                  '$tag: share present=$share but verify present=$verify; '
                  'they must match',
            );
            expect(
              verify,
              url != null && url.isNotEmpty,
              reason: '$tag: verify presence must follow a non-empty verifyUrl',
            );
            await tester.pumpWidget(const SizedBox.shrink());
          }
        }
      });

      // 8: a throwing share falls back to the clipboard and a snackbar.
      for (final bool sync in <bool>[false, true]) {
        testWidgets('throwing shareText ${sync ? 'sync' : 'async'}: '
            'clipboard and snackbar', (WidgetTester tester) async {
          final String tag = _tag(
            'throwing shareText',
            locale,
            sync ? 'sync throw' : 'async throw',
          );
          final List<String?> clip = <String?>[];
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (MethodCall call) async {
              if (call.method == 'Clipboard.setData') {
                final Map<dynamic, dynamic> args =
                    call.arguments as Map<dynamic, dynamic>;
                clip.add(args['text'] as String?);
              }
              return null;
            },
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null),
          );
          int calls = 0;
          await _mount(
            tester,
            locale: locale,
            c: _cases.first,
            verifyUrl: _url,
            shareText: (String text) {
              calls += 1;
              if (sync) {
                throw StateError('c732 test: share sheet unavailable');
              }
              return Future<void>.error(
                StateError('c732 test: share sheet unavailable'),
              );
            },
          );
          await _tapShare(tester);
          expect(calls, 1, reason: '$tag: shareText must be called once');
          expect(
            clip,
            <String?>[_url],
            reason:
                '$tag: expected the clipboard to receive the verifyUrl once, '
                'got $clip',
          );
          final String copied = _loc(tester).lobbyLinkCopied;
          expect(
            find.widgetWithText(SnackBar, copied),
            findsOneWidget,
            reason: '$tag: expected a SnackBar reading "$copied"',
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$tag: the failed share must not surface an exception',
          );
        });
      }

      // 9: tap target.
      for (final _Case c in <_Case>[_cases[0], _cases[4], _cases[5]]) {
        testWidgets('tap target: ${c.name}', (WidgetTester tester) async {
          final String tag = _tag(c.name, locale);
          await _mount(tester, locale: locale, c: c, verifyUrl: _url);
          final Size s = tester.getSize(find.byKey(_shareKey));
          expect(
            s.width >= 48 && s.height >= 48,
            isTrue,
            reason: '$tag: share pill is $s, expected at least 48x48',
          );
        });
      }

      // 10: layout at the narrow, large text extreme.
      for (final _Case c in <_Case>[_cases[0], _cases[2], _cases[5]]) {
        testWidgets('narrow large text: ${c.name}', (
          WidgetTester tester,
        ) async {
          final String tag = _tag(c.name, locale, 'scale 2.0, 320x640');
          await _mount(
            tester,
            locale: locale,
            c: c,
            verifyUrl: _url,
            textScale: 2.0,
            surface: const Size(320, 640),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$tag: overflow or other exception while pumping',
          );
          expect(
            find.byKey(_verifyKey),
            findsOneWidget,
            reason: '$tag: verify pill missing',
          );
          expect(
            find.byKey(_shareKey),
            findsOneWidget,
            reason: '$tag: share pill missing',
          );
          await tester.ensureVisible(find.byKey(_shareKey));
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: '$tag: exception after scrolling to the pills',
          );
        });
      }

      // 12: order.
      testWidgets('order: verify first in reading direction', (
        WidgetTester tester,
      ) async {
        final String tag = _tag('order', locale, 'surface 800 wide');
        await _mount(tester, locale: locale, c: _cases.first, verifyUrl: _url);
        final Rect v = tester.getRect(find.byKey(_verifyKey));
        final Rect s = tester.getRect(find.byKey(_shareKey));
        expect(
          (v.center.dy - s.center.dy).abs() < 2,
          isTrue,
          reason: '$tag: pills expected on one row, verify $v share $s',
        );
        if (lang == 'en') {
          expect(
            v.left < s.left,
            isTrue,
            reason: '$tag: expected verify left of share, verify $v share $s',
          );
        } else {
          expect(
            v.right > s.right,
            isTrue,
            reason:
                '$tag: expected verify right of share (RTL mirror), '
                'verify $v share $s',
          );
        }
      });
    });
  }

  // 11: exact ARB values.
  test('arb: the four share keys, exact values', () {
    const Map<String, Map<String, String>> want = <String, Map<String, String>>{
      'en': <String, String>{
        'endShareButton': 'Share result',
        'endShareWin':
            'I won a game of ProveFair Ludo. Every roll is verifiable, check them '
            'here: {link}',
        'endSharePlace':
            'I came {ordinal} in a game of ProveFair Ludo. Every roll is '
            'verifiable, check them here: {link}',
        'endSharePlayed':
            'We played a game of ProveFair Ludo. Every roll is verifiable, check '
            'them here: {link}',
      },
      'ar': <String, String>{
        'endShareButton': 'شارك النتيجة',
        'endShareWin': 'فزت بلعبة ProveFair Ludo. كل رمية قابلة للتحقق، تحقق منها من هون: {link}',
        'endSharePlace':
            'خلّصت بالمركز {ordinal} بلعبة ProveFair Ludo. كل رمية قابلة '
            'للتحقق، تحقق منها من هون: {link}',
        'endSharePlayed':
            'لعبنا جولة بـ ProveFair Ludo. كل رمية قابلة للتحقق، تحقق منها من هون: '
            '{link}',
      },
    };
    for (final String lang in <String>['en', 'ar']) {
      final Map<String, Object?> arb = _arb(lang);
      for (final MapEntry<String, String> e in want[lang]!.entries) {
        expect(
          arb[e.key],
          e.value,
          reason: 'app_$lang.arb key ${e.key}: value differs from the contract',
        );
      }
    }
    final Map<String, Object?> en = _arb('en');
    for (final String k in want['en']!.keys) {
      // The app's name is not a claim about the dice.
      final String v = (en[k] as String? ?? '')
          .replaceAll('ProveFair Ludo', '')
          .toLowerCase();
      expect(
        v.contains('provably') || v.contains('fair'),
        isFalse,
        reason: 'app_en.arb $k must not say "provably" or "fair": $v',
      );
      final Object? meta = en['@$k'];
      expect(
        meta is Map && meta['description'] is String,
        isTrue,
        reason: 'app_en.arb @$k needs a description',
      );
    }
  });
}
