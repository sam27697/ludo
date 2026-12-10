// Proof of order 730 (X238): the end card of a game whose record was not
// saved still shows the device's own fair check.
//
// Case U: verifyUrl null or empty, a fairCheck source given. The fairness
// block is two lines: the fair row (end-fair-checking / end-fair-ok /
// end-fair-failed, or nothing when unavailable) above the record line
// (end-card-record-not-kept) which reads endRecordNoPage while the row is
// checking, ok or failed, and endRecordNotKept when unavailable.
//
// Expected texts are read from the arb files as plain JSON, never through the
// generated getters, so this file compiles on a tree that does not have
// endRecordNoPage yet. Every case runs in en and ar, with verifyUrl null and
// with ''. Waiting is on conditions: bounded loops of short pumps.
//
// Run from packages/ludo_client:
//   flutter test test/c730_unsaved_fair_row_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fair_dice/fair_dice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/end_card.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/theme.dart' show LudoColors, buildAppTheme;
import 'package:ludo_client/src/verify_rolls_button.dart';

const Key _checkingKey = Key('end-fair-checking');
const Key _unavailableKey = Key('end-fair-unavailable');
const Key _okKey = Key('end-fair-ok');
const Key _failedKey = Key('end-fair-failed');
const Key _recordKey = Key('end-card-record-not-kept');
const Key _hintKey = Key('end-card-fair-hint');
const Key _verifyKey = Key('game-screen-verify-button');

const String _enNoPage =
    "This game's record could not be saved, so there is no page to check it on.";
const String _arNoPage =
    'ما قدرنا نحفظ سجل هاللعبة، عشان هيك ما في صفحة تحقق منها.';

const String _realUrl = 'https://c730-unsaved.invalid/v/real-game';
const String _seeds = 'sam-seed,bob-seed';
// gameIdForChain of the chain _Real builds.
const String _gameId = '8431a49c8adc8c8c';

const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];

// --- strings from the arb files ---------------------------------------------

Map<String, Object?> _arb(String lang) =>
    jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
        as Map<String, Object?>;

String _str(Locale locale, String name) {
  final Object? v = _arb(locale.languageCode)[name];
  if (v is! String) {
    throw StateError('arb ${locale.languageCode} has no string "$name"');
  }
  return v;
}

enum _Url {
  nul,
  empty;

  String? get value => this == _Url.nul ? null : '';
  String get label => this == _Url.nul ? 'verifyUrl null' : "verifyUrl ''";
}

String _tag(String caseName, Locale l, _Url u) =>
    'case $caseName, ${l.languageCode}, ${u.label}';

// --- real transcripts ----------------------------------------------------------

int _frameIdSeq = 0;
Frame _wire(String type, Map<String, Object?> data) {
  _frameIdSeq += 1;
  return Frame(
    type: type,
    id: 'c730-wire-${_frameIdSeq.toString().padLeft(6, '0')}',
    data: data,
  );
}

class _Real {
  _Real()
    : chain = DiceChain.build(
        List<int>.generate(32, (int i) => (i * 11 + 17 + 5) & 0xff),
        chainLength: 32,
      );

  final DiceChain chain;
  final int rolls = 6;

  String get commit => chain.commit;

  List<Frame> frames({int? badValueAt}) {
    final List<Frame> out = <Frame>[
      _wire('game_started', <String, Object?>{
        'turn': 0,
        'game_id': _gameId,
        'client_seeds': _seeds,
      }),
    ];
    for (int k = 1; k <= rolls; k++) {
      final String reveal = chain.reveal(k);
      final int face = drawDie(reveal, _gameId, _seeds, k, 0);
      out.add(
        _wire('rolled', <String, Object?>{
          'seat': 0,
          'value': k == badValueAt ? (face % 6) + 1 : face,
          'legal': const <int>[0, 1, 2, 3],
          'k': k,
          'reveal': reveal,
        }),
      );
    }
    out.add(_wire('game_over', <String, Object?>{'winner': 0}));
    return out;
  }
}

class _Loader {
  final List<Completer<List<Frame>>> pending = <Completer<List<Frame>>>[];
  int get calls => pending.length;

  Future<List<Frame>> call() {
    final Completer<List<Frame>> c = Completer<List<Frame>>();
    pending.add(c);
    return c.future;
  }
}

enum _Want { checking, ok, failed, unavailable }

// --- harness ---------------------------------------------------------------------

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

class _Rig {
  _Rig(this.tester, this.loader, this.real);
  final WidgetTester tester;
  final _Loader loader;
  final _Real real;
}

/// Mounts the card. [withSource] false is control N (no fairCheck).
Future<_Rig> _mount(
  WidgetTester tester, {
  required Locale locale,
  required String? verifyUrl,
  bool withSource = true,
  double textScale = 1.0,
}) async {
  final _Loader loader = _Loader();
  final _Real real = _Real();
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _app(
      locale,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: EndCard(
            mySeat: 0,
            winnerSeat: 0,
            winnerName: 'Sam',
            seatColors: LudoColors.seats,
            stats: null,
            verifyUrl: verifyUrl,
            onVerify: () {},
            onNewTable: () {},
            onRematch: () {},
            fairCheck: withSource
                ? EndCardFairSource(
                    gameId: _gameId,
                    chainCommit: real.commit,
                    loadFrames: loader.call,
                  )
                : null,
          ),
        ),
      ),
      textScale,
    ),
  );
  await tester.pump();
  await tester.pump();
  return _Rig(tester, loader, real);
}

Future<void> _resolve(_Rig rig, _Want want, String tag) async {
  switch (want) {
    case _Want.checking:
      break;
    case _Want.ok:
      rig.loader.pending[0].complete(rig.real.frames());
    case _Want.failed:
      rig.loader.pending[0].complete(rig.real.frames(badValueAt: 2));
    case _Want.unavailable:
      rig.loader.pending[0].completeError(Exception('c730 test: offline'));
  }
  final Key? target = switch (want) {
    _Want.checking => _checkingKey,
    _Want.ok => _okKey,
    _Want.failed => _failedKey,
    _Want.unavailable => null,
  };
  const List<Key> all = <Key>[
    _checkingKey,
    _okKey,
    _failedKey,
    _unavailableKey,
  ];
  bool there() =>
      all.every(
        (Key k) => find.byKey(k).evaluate().isNotEmpty == (k == target),
      ) &&
      (want != _Want.unavailable || rig.loader.calls >= 1);
  for (int i = 0; i < 40 && !there(); i++) {
    await rig.tester.pump(const Duration(milliseconds: 50));
  }
  // Let any cross-fade finish.
  await rig.tester.pump(const Duration(milliseconds: 400));
  expect(
    there(),
    isTrue,
    reason:
        '$tag: expected fair row state ${want.name}; keys on screen: '
        '${<String>[for (final Key k in all)
          if (find.byKey(k).evaluate().isNotEmpty) (k as ValueKey<String>).value]}',
  );
}

/// Drives the card to [want] without asserting which row is drawn, for the
/// cases that only care about the controls.
Future<void> _drive(_Rig rig, _Want want) async {
  switch (want) {
    case _Want.checking:
      break;
    case _Want.ok:
      rig.loader.pending[0].complete(rig.real.frames());
    case _Want.failed:
      rig.loader.pending[0].complete(rig.real.frames(badValueAt: 2));
    case _Want.unavailable:
      rig.loader.pending[0].completeError(Exception('c730 test: offline'));
  }
  for (int i = 0; i < 10; i++) {
    await rig.tester.pump(const Duration(milliseconds: 50));
  }
}

/// The text shown by the widget with [key] (the widget itself or its subtree).
String _textOf(WidgetTester tester, Key key) {
  final Finder texts = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Text),
    matchRoot: true,
  );
  return texts
      .evaluate()
      .map((Element e) => (e.widget as Text).data ?? '')
      .join('|');
}

void _expectText(
  WidgetTester tester,
  Key key,
  String want,
  String tag,
  String what,
) {
  expect(
    find.byKey(key),
    findsOneWidget,
    reason:
        '$tag: expected exactly one widget with key '
        '${(key as ValueKey<String>).value} ($what)',
  );
  expect(_textOf(tester, key), want, reason: '$tag: $what text mismatch');
}

void _expectNoFairKeys(WidgetTester tester, String tag) {
  final List<String> found = <String>[
    for (final Key k in const <Key>[
      _checkingKey,
      _okKey,
      _failedKey,
      _unavailableKey,
    ])
      if (find.byKey(k).evaluate().isNotEmpty) (k as ValueKey<String>).value,
  ];
  expect(
    found,
    isEmpty,
    reason: '$tag: expected no end-fair-* key, found $found',
  );
}

void _expectNoControls(WidgetTester tester, String tag) {
  expect(
    find.byKey(_hintKey),
    findsNothing,
    reason: '$tag: end-card-fair-hint must not exist with no page',
  );
  expect(
    find.byKey(_verifyKey),
    findsNothing,
    reason: '$tag: game-screen-verify-button must not exist with no page',
  );
  expect(
    find.byType(VerifyRollsButton),
    findsNothing,
    reason: '$tag: VerifyRollsButton must not exist with no page',
  );
}

double _recordTop(WidgetTester tester) =>
    tester.getTopLeft(find.byKey(_recordKey)).dy;

void _noException(WidgetTester tester, String tag) {
  expect(
    tester.takeException(),
    isNull,
    reason: '$tag: a framework exception was thrown',
  );
}

void main() {
  for (final Locale locale in _locales) {
    for (final _Url url in _Url.values) {
      final String lang = locale.languageCode;
      final String noPage = lang == 'ar' ? _arNoPage : _enNoPage;

      group('unsaved fair row, $lang, ${url.label}', () {
        testWidgets('1 checking: checking text and the no-page line', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('1', locale, url);
          final _Rig rig = await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
          );
          await _resolve(rig, _Want.checking, tag);
          expect(
            rig.loader.calls,
            1,
            reason: '$tag: the check must start once',
          );
          _expectText(
            tester,
            _checkingKey,
            _str(locale, 'endFairGameChecking'),
            tag,
            'fair row (endFairGameChecking)',
          );
          _expectText(
            tester,
            _recordKey,
            noPage,
            tag,
            'record line (endRecordNoPage)',
          );
          _expectText(
            tester,
            _recordKey,
            _str(locale, 'endRecordNoPage'),
            tag,
            'record line vs arb endRecordNoPage',
          );
          expect(
            find.text(_str(locale, 'endFairLine')),
            findsNothing,
            reason: '$tag: endFairLine claims a record exists; must not show',
          );
          _expectNoControls(tester, tag);
          _noException(tester, tag);
        });

        testWidgets('2 fair: ok row and the no-page line', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('2', locale, url);
          final _Rig rig = await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
          );
          await _resolve(rig, _Want.ok, tag);
          _expectText(
            tester,
            _okKey,
            _str(locale, 'endFairGame'),
            tag,
            'fair row (endFairGame)',
          );
          expect(
            find.byKey(_checkingKey),
            findsNothing,
            reason: '$tag: end-fair-checking must be gone once ok',
          );
          _expectText(
            tester,
            _recordKey,
            noPage,
            tag,
            'record line (endRecordNoPage)',
          );
          _expectNoControls(tester, tag);
          _noException(tester, tag);
        });

        testWidgets('3 failed: refusal row and the no-page line', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('3', locale, url);
          final _Rig rig = await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
          );
          await _resolve(rig, _Want.failed, tag);
          _expectText(
            tester,
            _failedKey,
            _str(locale, 'endFairGameFailed'),
            tag,
            'fair row (endFairGameFailed)',
          );
          _expectText(
            tester,
            _recordKey,
            noPage,
            tag,
            'record line (endRecordNoPage)',
          );
          _expectNoControls(tester, tag);
          _noException(tester, tag);
        });

        testWidgets('4 unavailable: no fair key, old record line, no retry', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('4', locale, url);
          final _Rig rig = await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
          );
          await _resolve(rig, _Want.unavailable, tag);
          _expectNoFairKeys(tester, tag);
          _expectText(
            tester,
            _recordKey,
            _str(locale, 'endRecordNotKept'),
            tag,
            'record line (endRecordNotKept)',
          );
          expect(rig.loader.calls, 1, reason: '$tag: one load before the tap');
          await tester.tap(find.byKey(_recordKey), warnIfMissed: false);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(
            rig.loader.calls,
            1,
            reason:
                '$tag: tapping the record line must not start a second '
                'loadFrames call',
          );
          _expectNoFairKeys(tester, '$tag after tap');
          _expectNoControls(tester, tag);
          _noException(tester, tag);
        });

        testWidgets('5 no hint, no button in every state', (
          WidgetTester tester,
        ) async {
          for (final _Want want in _Want.values) {
            final String tag = _tag('5 (${want.name})', locale, url);
            final _Rig rig = await _mount(
              tester,
              locale: locale,
              verifyUrl: url.value,
            );
            await _drive(rig, want);
            _expectNoControls(tester, tag);
            _noException(tester, tag);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        });

        testWidgets('6 no jump: record line top is the same across states', (
          WidgetTester tester,
        ) async {
          final Map<_Want, double> tops = <_Want, double>{};
          for (final _Want want in <_Want>[
            _Want.checking,
            _Want.ok,
            _Want.failed,
            _Want.unavailable,
          ]) {
            final String tag = _tag('6 (${want.name})', locale, url);
            final _Rig rig = await _mount(
              tester,
              locale: locale,
              verifyUrl: url.value,
            );
            await _resolve(rig, want, tag);
            expect(
              find.byKey(_recordKey),
              findsOneWidget,
              reason: '$tag: record line missing',
            );
            tops[want] = _recordTop(tester);
            await tester.pumpWidget(const SizedBox.shrink());
          }
          final double checking = tops[_Want.checking]!;
          expect(
            tops[_Want.ok]!,
            closeTo(checking, 0.5),
            reason:
                '${_tag('6', locale, url)}: record line moved from '
                'checking ($checking) to ok (${tops[_Want.ok]})',
          );
          expect(
            tops[_Want.unavailable]!,
            closeTo(checking, 0.5),
            reason:
                '${_tag('6', locale, url)}: record line moved from '
                'checking ($checking) to unavailable (${tops[_Want.unavailable]})',
          );
          expect(
            tops[_Want.failed]!,
            closeTo(checking, 0.5),
            reason:
                '${_tag('6', locale, url)}: record line moved from '
                'checking ($checking) to failed (${tops[_Want.failed]})',
          );
        });

        testWidgets('6b no jump while the verdict arrives on one card', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('6b', locale, url);
          final _Rig rig = await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
          );
          await _resolve(rig, _Want.checking, tag);
          final double before = _recordTop(tester);
          rig.loader.pending[0].complete(rig.real.frames());
          for (int i = 0; i < 12; i++) {
            await tester.pump(const Duration(milliseconds: 50));
            expect(
              _recordTop(tester),
              closeTo(before, 0.5),
              reason:
                  '$tag: record line moved at pump $i while the verdict '
                  'arrived (was $before)',
            );
          }
          _noException(tester, tag);
        });

        testWidgets('7 control N: no source, only endRecordNotKept', (
          WidgetTester tester,
        ) async {
          final String tag = _tag('7', locale, url);
          await _mount(
            tester,
            locale: locale,
            verifyUrl: url.value,
            withSource: false,
          );
          _expectNoFairKeys(tester, tag);
          _expectText(
            tester,
            _recordKey,
            _str(locale, 'endRecordNotKept'),
            tag,
            'record line (endRecordNotKept)',
          );
          _expectNoControls(tester, tag);
          _noException(tester, tag);
        });

        testWidgets('10 text scale 1.6: checking and ok, no exception', (
          WidgetTester tester,
        ) async {
          for (final _Want want in <_Want>[_Want.checking, _Want.ok]) {
            final String tag = _tag(
              '10 (${want.name}, scale 1.6)',
              locale,
              url,
            );
            final _Rig rig = await _mount(
              tester,
              locale: locale,
              verifyUrl: url.value,
              textScale: 1.6,
            );
            await _resolve(rig, want, tag);
            _expectText(tester, _recordKey, noPage, tag, 'record line');
            _expectNoControls(tester, tag);
            _noException(tester, tag);
            await tester.pumpWidget(const SizedBox.shrink());
          }
        });
      });
    }

    testWidgets('8 control S ${locale.languageCode}: a page keeps today', (
      WidgetTester tester,
    ) async {
      final String tag = 'case 8, ${locale.languageCode}, verifyUrl https';
      final _Rig rig = await _mount(
        tester,
        locale: locale,
        verifyUrl: _realUrl,
      );
      await _resolve(rig, _Want.checking, tag);
      _expectText(
        tester,
        _checkingKey,
        _str(locale, 'endFairLine'),
        tag,
        'fair row while checking (endFairLine)',
      );
      expect(
        find.byKey(_hintKey),
        findsOneWidget,
        reason: '$tag: the info hint must still be on a saved card',
      );
      expect(
        find.byKey(_verifyKey),
        findsOneWidget,
        reason: '$tag: the Check button must still be on a saved card',
      );
      expect(
        find.byKey(_recordKey),
        findsNothing,
        reason: '$tag: a saved card has no record-not-kept line',
      );
      _noException(tester, tag);
    });
  }

  test('9 strings: endRecordNoPage in both arb files, exact text', () {
    final Map<String, Object?> en = _arb('en');
    final Map<String, Object?> ar = _arb('ar');
    expect(
      en['endRecordNoPage'],
      _enNoPage,
      reason: 'case 9, en: app_en.arb endRecordNoPage',
    );
    expect(
      ar['endRecordNoPage'],
      _arNoPage,
      reason: 'case 9, ar: app_ar.arb endRecordNoPage',
    );
    final Object? meta = en['@endRecordNoPage'];
    expect(
      meta is Map && (meta['description'] is String),
      isTrue,
      reason: 'case 9, en: @endRecordNoPage needs a description',
    );
  });
}
