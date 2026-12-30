// Order 797: a game that ends before the first roll must not be reported as
// "the rolls did not check out".
//
// Part 1, checkFairness with a game_started and no `rolled` frame:
//  - any `moved` frame after that game_started: mismatch 'gap', rolls 1,
//    badK 1;
//  - otherwise the commit, game_id, seat seed and own seed checks still run
//    (rolls 0, badK null), and when all pass: mismatch 'no_rolls', rolls 0.
//
// Part 2, the end card. A good record with no roll shows `end-fair-none` with
// the endFairLine words and no mark. A bad record with no roll still shows
// `end-fair-failed`. With no verification page the fair row claims nothing.
//
// States are asserted by key: the row lays out its other lines invisibly in
// an IndexedStack. Wire fixtures are copied from
// test/c704_end_card_fair_row_test.dart and the unsaved card from
// test/c730_unsaved_fair_row_test.dart, not imported.
//
// Every input is fixed: the chain secret is bytes (i * 11 + 22) & 0xff for
// i in 0..31, chain length 32. Waiting is on conditions: bounded loops of
// short pumps.
//
// Run from packages/ludo_client:
//   flutter test test/c797_zero_roll_test.dart

import 'dart:async';
import 'dart:convert';

import 'package:fair_dice/fair_dice.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/code_ban_notice.dart' show RefusalNoticeMark;
import 'package:ludo_client/src/end_card.dart';
import 'package:ludo_client/src/fair_check.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show LudoColors, buildAppTheme;

import 'net/fake_transport.dart';

const String _testUrl = 'wss://c797-zero-roll.invalid/ws';

// gameIdForChain of the chain built below.
const String _gameId = '8431a49c8adc8c8c';
const String _wrongGameId = '0000000000000000';

const Key _noneKey = Key('end-fair-none');
const Key _checkingKey = Key('end-fair-checking');
const Key _unavailableKey = Key('end-fair-unavailable');
const Key _okKey = Key('end-fair-ok');
const Key _failedKey = Key('end-fair-failed');
const List<Key> _stateKeys = <Key>[
  _noneKey,
  _checkingKey,
  _unavailableKey,
  _okKey,
  _failedKey,
];
const Key _hintKey = Key('end-card-fair-hint');
const Key _verifyKey = Key('game-screen-verify-button');
const Key _recordKey = Key('end-card-record-not-kept');

const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];

final DiceChain _chain = DiceChain.build(
  List<int>.generate(32, (int i) => (i * 11 + 17 + 5) & 0xff),
  chainLength: 32,
);

String get _commit => _chain.commit;

// --- frames ------------------------------------------------------------------

int _frameIdSeq = 0;
Frame _wire(String type, Map<String, Object?> data) {
  _frameIdSeq += 1;
  return Frame(
    type: type,
    id: 'c797-wire-${_frameIdSeq.toString().padLeft(6, '0')}',
    data: data,
  );
}

Frame _started({String gameId = _gameId, String? seeds}) =>
    _wire('game_started', <String, Object?>{
      'turn': 0,
      'game_id': gameId,
      'client_seeds': seeds ?? _derivedSeeds(),
    });

Frame _turn() =>
    _wire('turn', <String, Object?>{'seat': 0, 'deadline_ms': 45000});

Frame _moved() => _wire('moved', <String, Object?>{
  'seat': 0,
  'token': 0,
  'from': -1,
  'to': 4,
  'captured': const <Map<String, Object?>>[],
  'extra_roll': false,
});

Frame _over() => _wire('game_over', <String, Object?>{'winner': 0});

/// A game that ended on its first turn.
List<Frame> _zeroRolls({
  String gameId = _gameId,
  String? seeds,
  bool moved = false,
}) => <Frame>[
  _started(gameId: gameId, seeds: seeds),
  _turn(),
  if (moved) _moved(),
  _over(),
];

/// Both seats sent no seed: each holds the one the commitment gives.
String _derivedSeeds() =>
    '0:${seatSeedForChain(_commit, 0)}|1:${seatSeedForChain(_commit, 1)}';

// --- part 1 ------------------------------------------------------------------

const FairCheck _noRolls = FairCheck(
  verdict: FairVerdict.mismatch,
  rolls: 0,
  reason: 'no_rolls',
);

const FairCheck _gap = FairCheck(
  verdict: FairVerdict.mismatch,
  rolls: 1,
  badK: 1,
  reason: 'gap',
);

FairCheck _zeroMismatch(String reason) =>
    FairCheck(verdict: FairVerdict.mismatch, rolls: 0, reason: reason);

void _check(
  String name,
  FairCheck expected, {
  required List<Frame> Function() frames,
  String? chainCommit,
  Set<int> serverSeats = const <int>{},
  FairSeedPin Function()? pin,
  int? mySeat,
}) {
  test(name, () {
    final List<Frame> input = frames();
    final FairSeedPin? sent = pin?.call();
    final FairCheck got = checkFairness(
      chainCommit: chainCommit ?? _commit,
      frames: input,
      serverSeats: serverSeats,
      pin: sent,
      mySeat: mySeat,
    );
    expect(
      got,
      expected,
      reason:
          'scenario "$name": expected $expected, got $got. chainCommit '
          '${chainCommit ?? _commit}, serverSeats $serverSeats, mySeat $mySeat, '
          'pin commit ${sent?.chainCommit} seeds ${sent?.seeds} acknowledged '
          '${sent?.acknowledged}, frames '
          '${<String>[for (final Frame f in input) '${f.type} ${f.data}']}',
    );
  });
}

FairSeedPin _pin({String? commit, String? sent, String? acknowledged}) {
  final FairSeedPin pin = FairSeedPin(chainCommit: commit ?? _commit);
  if (sent != null) {
    pin.seeds.add(sent);
  }
  pin.acknowledged = acknowledged;
  return pin;
}

void _checkFairnessTests() {
  final String otherCommit = 'c' * 64;

  group('checkFairness, no roll, a move with nothing to move it', () {
    _check(
      'moved and no rolled is a gap at roll 1',
      _gap,
      frames: () => _zeroRolls(moved: true),
    );
    _check(
      'moved as the very next frame, no game_over',
      _gap,
      frames: () => <Frame>[_started(), _moved()],
    );
    _check(
      'the same moved replayed three times is still one gap at roll 1',
      _gap,
      frames: () {
        final Frame move = _moved();
        return <Frame>[_started(), move, move, move, _over()];
      },
    );
    _check(
      'moved after game_over still follows the game_started',
      _gap,
      frames: () => <Frame>[_started(), _over(), _moved()],
    );
    _check(
      'gap is reported before a wrong commit',
      _gap,
      frames: () => _zeroRolls(moved: true),
      pin: () => _pin(commit: otherCommit),
    );
    _check(
      'gap is reported before a wrong game_id',
      _gap,
      frames: () => _zeroRolls(gameId: _wrongGameId, moved: true),
    );
    _check(
      'gap is reported before a wrong server seat seed',
      _gap,
      frames: () => _zeroRolls(seeds: '1:not-derived', moved: true),
      serverSeats: const <int>{1},
    );
  });

  group('checkFairness, no roll, the record is still checked', () {
    _check(
      'a good record is no_rolls, never fair',
      _noRolls,
      frames: _zeroRolls,
    );
    _check(
      'a good record with server seats, an acknowledged own seed and a pin',
      _noRolls,
      frames: () =>
          _zeroRolls(seeds: '0:my-seed|1:${seatSeedForChain(_commit, 1)}'),
      serverSeats: const <int>{1},
      pin: () => _pin(sent: 'my-seed', acknowledged: 'my-seed'),
      mySeat: 0,
    );
    _check(
      'a seed that never reached the server leaves the derived one: no_rolls',
      _noRolls,
      frames: _zeroRolls,
      pin: () => _pin(sent: 'my-seed'),
      mySeat: 0,
    );
    _check(
      'a moved before the last game_started belongs to the earlier game',
      _noRolls,
      frames: () => <Frame>[_started(), _moved(), _over(), ..._zeroRolls()],
    );
    _check(
      'a rolled before the last game_started does not count as a roll here',
      _zeroMismatch('game_id'),
      frames: () => <Frame>[
        _started(),
        _wire('rolled', <String, Object?>{'k': 1}),
        ..._zeroRolls(gameId: _wrongGameId),
      ],
    );
    _check(
      'a pin naming another commit',
      _zeroMismatch('commit'),
      frames: _zeroRolls,
      pin: () => _pin(commit: otherCommit),
    );
    _check(
      'a game_id the commitment does not give',
      _zeroMismatch('game_id'),
      frames: () => _zeroRolls(gameId: _wrongGameId),
    );
    _check(
      'wrong commit and wrong game_id report the commit',
      _zeroMismatch('commit'),
      frames: () => _zeroRolls(gameId: _wrongGameId),
      pin: () => _pin(commit: otherCommit),
    );
    _check(
      'a server seat whose seed is not the derived one',
      _zeroMismatch('seat_seed'),
      frames: () => _zeroRolls(seeds: '0:my-seed|1:server-chose-this'),
      serverSeats: const <int>{1},
    );
    _check(
      'this seat holds a seed this phone never sent',
      _zeroMismatch('own_seed'),
      frames: () => _zeroRolls(seeds: '0:not-mine|1:x'),
      pin: () => _pin(sent: 'my-seed'),
      mySeat: 0,
    );
    _check(
      'an acknowledged seed replaced by the derived one',
      _zeroMismatch('own_seed'),
      frames: _zeroRolls,
      pin: () => _pin(sent: 'my-seed', acknowledged: 'my-seed'),
      mySeat: 0,
    );
  });

  group('checkFairness, no usable game_started', () {
    _check(
      'a moved with no game_started at all',
      _zeroMismatch('no_game_started'),
      frames: () => <Frame>[_moved(), _over()],
    );
    _check(
      'a game_started with no game_id, then a moved',
      _zeroMismatch('no_game_started'),
      frames: () => <Frame>[
        _wire('game_started', <String, Object?>{'client_seeds': 'x'}),
        _moved(),
      ],
    );
  });
}

// --- the card through GameScreen ---------------------------------------------

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'c797-srv-id-${_serverIdSeq.toString().padLeft(6, '0')}';
}

String _frameText({
  required String type,
  String? re,
  Map<String, Object?> data = const <String, Object?>{},
}) => jsonEncode(<String, Object?>{
  'v': 1,
  't': type,
  'id': _nextServerId(),
  're': ?re,
  'd': data,
});

Map<String, Object?> _seatJson(int seat, String name) => <String, Object?>{
  'seat': seat,
  'name': name,
  'connected': true,
  'tokens': const <int>[-1, -1, -1, -1],
  'client_seed': null,
  'seed_origin': null,
};

Map<String, Object?> _roomJson({required int seq}) => <String, Object?>{
  'code': 'K7M2QP',
  'state': 'PLAYING',
  'host_seat': 0,
  'players': 2,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[_seatJson(0, 'Sam'), _seatJson(1, 'Bob')],
  'turn': null,
  'winner': null,
  'rematch': null,
  'seq': seq,
};

class _Connector {
  final List<FakeTransport> _queue = <FakeTransport>[];
  void enqueue(FakeTransport transport) => _queue.add(transport);
  Future<WireTransport> call(Uri url) async {
    if (_queue.isEmpty) {
      throw StateError('_Connector: no transport queued for $url');
    }
    return _queue.removeAt(0);
  }
}

class _FakeFeedbackService implements FeedbackService {
  @override
  void play(FeedbackCue cue) {}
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

Widget _app(Locale locale, Widget home) => MaterialApp(
  theme: buildAppTheme(),
  locale: locale,
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

/// Mounts the game screen and plays a game that ends before any roll, up to
/// the end card with its check still in flight.
Future<_Loader> _zeroRollCard(
  WidgetTester tester, {
  required Locale locale,
  required int winner,
  required String scenario,
  String gameId = _gameId,
}) async {
  final _Loader loader = _Loader();
  debugFairSourceOverride = (String id, String chainCommit) =>
      EndCardFairSource(
        gameId: id,
        chainCommit: _commit,
        loadFrames: loader.call,
      );

  final _Connector connector = _Connector();
  final FakeTransport transport = FakeTransport();
  connector.enqueue(transport);
  final RoomController controller = RoomController(
    serverUrl: Uri.parse(_testUrl),
    connect: connector.call,
  );
  final Future<void> created = controller.createRoom(name: 'Sam', players: 2);
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump();
  final String reqId =
      (jsonDecode(transport.sentRaw.last) as Map<String, Object?>)['id']!
          as String;
  transport.pushText(
    _frameText(
      type: 'seat_assigned',
      data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
    ),
  );
  transport.pushText(
    _frameText(type: 'room', re: reqId, data: _roomJson(seq: 1)),
  );
  await created;
  addTearDown(controller.dispose);

  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    _app(
      locale,
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: _FakeFeedbackService(),
        child: GameScreen(controller: controller),
      ),
    ),
  );
  await tester.pump();

  int seq = 1;
  Future<void> push(String type, Map<String, Object?> data) async {
    seq += 1;
    transport.pushText(
      _frameText(type: type, data: <String, Object?>{...data, 'seq': seq}),
    );
    await tester.pump();
    await tester.pump();
  }

  await push('game_started', <String, Object?>{
    'turn': 0,
    'game_id': gameId,
    'client_seeds': _derivedSeeds(),
  });
  await push('turn', <String, Object?>{'seat': 0, 'deadline_ms': 45000});
  await push('game_over', <String, Object?>{
    'winner': winner,
    'verify_url': 'https://c797-zero-roll.invalid/verify/$gameId',
  });
  Duration remaining = kEndCardHoldLimit;
  const Duration chunk = Duration(milliseconds: 250);
  while (remaining > Duration.zero) {
    final Duration step = remaining > chunk ? chunk : remaining;
    await tester.pump(step);
    remaining -= step;
  }

  await _settleOn(tester, _checkingKey, scenario: '$scenario, before answer');
  expect(
    loader.calls,
    1,
    reason: 'scenario "$scenario": expected one load, got ${loader.calls}',
  );
  return loader;
}

List<String> _onScreen() => <String>[
  for (final Key k in _stateKeys)
    if (find.byKey(k).evaluate().isNotEmpty) (k as ValueKey<String>).value,
];

/// Waits until [target] is the only state key on screen.
Future<void> _settleOn(
  WidgetTester tester,
  Key target, {
  required String scenario,
}) async {
  final String want = (target as ValueKey<String>).value;
  bool there() {
    final List<String> found = _onScreen();
    return found.length == 1 && found.single == want;
  }

  for (int i = 0; i < 40 && !there(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(
    there(),
    isTrue,
    reason:
        'scenario "$scenario": expected only $want among the fair row keys, '
        'found ${_onScreen()}; log $_printed',
  );
}

Finder _fairRow() =>
    find.ancestor(of: find.byKey(_hintKey), matching: find.byType(Row)).first;

/// The words of every on-screen [Text] under [root].
List<String> _words(Finder root) => <String>[
  for (final Element e
      in find
          .descendant(of: root, matching: find.byType(Text), matchRoot: true)
          .evaluate())
    (e.widget as Text).data ?? '',
];

void _expectControls(String scenario) {
  expect(
    find.byKey(_hintKey),
    findsOneWidget,
    reason: 'scenario "$scenario": end-card-fair-hint is missing',
  );
  expect(
    find.byKey(_verifyKey),
    findsOneWidget,
    reason: 'scenario "$scenario": game-screen-verify-button is missing',
  );
}

List<String> _printed = <String>[];

List<String> _mismatchLines() =>
    _printed.where((String l) => l.startsWith('fair-check mismatch')).toList();

/// debugPrint is captured and put back before the body returns: the binding
/// refuses to finish a test that leaves it changed.
void _t(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (WidgetTester tester) async {
    _printed = <String>[];
    final DebugPrintCallback real = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) {
        _printed.add(message);
      }
    };
    try {
      await body(tester);
    } finally {
      debugPrint = real;
    }
  });
}

void _gameScreenTests() {
  for (final Locale locale in _locales) {
    for (final int winner in <int>[0, 1]) {
      final String tag =
          '${locale.languageCode} ${winner == 0 ? 'winner' : 'loser'} card';

      group('end card, no roll, $tag', () {
        _t('a good record shows end-fair-none with endFairLine and no mark', (
          WidgetTester tester,
        ) async {
          final String scenario = '$tag, good record, no roll';
          final _Loader loader = await _zeroRollCard(
            tester,
            locale: locale,
            winner: winner,
            scenario: scenario,
          );
          loader.pending[0].complete(_zeroRolls());
          await _settleOn(tester, _noneKey, scenario: scenario);

          for (final Key k in <Key>[
            _failedKey,
            _okKey,
            _checkingKey,
            _unavailableKey,
          ]) {
            expect(
              find.byKey(k),
              findsNothing,
              reason: 'scenario "$scenario": $k must not be on screen',
            );
          }
          final String line = AppLocalizations.of(
            tester.element(find.byType(GameScreen)),
          ).endFairLine;
          expect(_words(find.byKey(_noneKey)), <String>[
            line,
          ], reason: 'scenario "$scenario": words under end-fair-none');
          expect(
            _words(_fairRow()),
            <String>[line],
            reason:
                'scenario "$scenario": the fair row must show endFairLine only',
          );
          expect(
            find.descendant(
              of: _fairRow(),
              matching: find.byType(RefusalNoticeMark),
            ),
            findsNothing,
            reason: 'scenario "$scenario": refusal mark in the row',
          );
          final List<IconData?> icons = <IconData?>[
            for (final Element e
                in find
                    .descendant(of: _fairRow(), matching: find.byType(Icon))
                    .evaluate())
              (e.widget as Icon).icon,
          ];
          expect(
            icons,
            <IconData>[Icons.info_outline],
            reason:
                'scenario "$scenario": the only icon in the row must be the '
                'hint, no check or refusal icon',
          );
          _expectControls(scenario);
        });

        _t('a wrong game_id shows end-fair-failed', (
          WidgetTester tester,
        ) async {
          final String scenario = '$tag, wrong game_id, no roll';
          final _Loader loader = await _zeroRollCard(
            tester,
            locale: locale,
            winner: winner,
            scenario: scenario,
            gameId: _wrongGameId,
          );
          loader.pending[0].complete(_zeroRolls(gameId: _wrongGameId));
          await _settleOn(tester, _failedKey, scenario: scenario);
          expect(
            _mismatchLines(),
            <String>['fair-check mismatch k=null reason=game_id'],
            reason:
                'scenario "$scenario": the failure must name the game_id; '
                'printed $_printed',
          );
          _expectControls(scenario);
        });

        _t('a moved frame with no roll shows end-fair-failed', (
          WidgetTester tester,
        ) async {
          final String scenario = '$tag, moved with no roll';
          final _Loader loader = await _zeroRollCard(
            tester,
            locale: locale,
            winner: winner,
            scenario: scenario,
          );
          loader.pending[0].complete(_zeroRolls(moved: true));
          await _settleOn(tester, _failedKey, scenario: scenario);
          expect(
            _mismatchLines(),
            <String>['fair-check mismatch k=1 reason=gap'],
            reason:
                'scenario "$scenario": expected a gap at roll 1; '
                'printed $_printed',
          );
          _expectControls(scenario);
        });

        _t('the Check button does not move when end-fair-none arrives', (
          WidgetTester tester,
        ) async {
          final String scenario = '$tag, layout from checking to none';
          final _Loader loader = await _zeroRollCard(
            tester,
            locale: locale,
            winner: winner,
            scenario: scenario,
          );
          final Rect before = tester.getRect(find.byKey(_verifyKey));
          loader.pending[0].complete(_zeroRolls());
          await _settleOn(tester, _noneKey, scenario: scenario);
          final Rect after = tester.getRect(find.byKey(_verifyKey));
          expect(
            after,
            before,
            reason: 'scenario "$scenario": moved from $before to $after',
          );
        });
      });
    }
  }
}

// --- the card with no verification page --------------------------------------

Future<_Loader> _unsavedCard(
  WidgetTester tester, {
  required Locale locale,
  required String? verifyUrl,
  String gameId = _gameId,
}) async {
  final _Loader loader = _Loader();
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
            fairCheck: EndCardFairSource(
              gameId: gameId,
              chainCommit: _commit,
              loadFrames: loader.call,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return loader;
}

void _unsavedTests() {
  for (final Locale locale in _locales) {
    for (final String? url in <String?>[null, '']) {
      final String tag =
          '${locale.languageCode}, verifyUrl ${url == null ? 'null' : "''"}';

      group('unsaved card, no roll, $tag', () {
        _t('a good record: the fair row claims nothing', (
          WidgetTester tester,
        ) async {
          final String scenario = 'unsaved, $tag, good record, no roll';
          final _Loader loader = await _unsavedCard(
            tester,
            locale: locale,
            verifyUrl: url,
          );
          await _settleOn(tester, _checkingKey, scenario: '$scenario, first');
          loader.pending[0].complete(_zeroRolls());
          for (
            int i = 0;
            i < 40 && find.byKey(_checkingKey).evaluate().isNotEmpty;
            i++
          ) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          // Past the cross-fade.
          await tester.pump(const Duration(milliseconds: 400));

          expect(
            _onScreen().where((String k) => k != 'end-fair-none'),
            isEmpty,
            reason:
                'scenario "$scenario": expected no end-fair-* state other than '
                'an empty end-fair-none, found ${_onScreen()}; log $_printed',
          );
          final AppLocalizations loc = AppLocalizations.of(
            tester.element(find.byType(EndCard)),
          );
          for (final String claim in <String>[
            loc.endFairLine,
            loc.endFairGame,
            loc.endFairGameFailed,
            loc.endFairGameChecking,
          ]) {
            expect(
              find.text(claim),
              findsNothing,
              reason: 'scenario "$scenario": "$claim" is on screen',
            );
          }
          if (find.byKey(_noneKey).evaluate().isNotEmpty) {
            expect(
              _words(find.byKey(_noneKey)).join(),
              isEmpty,
              reason: 'scenario "$scenario": end-fair-none must hold no words',
            );
          }
          expect(
            find.byType(RefusalNoticeMark),
            findsNothing,
            reason: 'scenario "$scenario": refusal mark on a good record',
          );
          expect(
            find.byIcon(Icons.check_circle_rounded),
            findsNothing,
            reason: 'scenario "$scenario": check icon with nothing checked',
          );
          expect(
            find.byKey(_recordKey),
            findsOneWidget,
            reason: 'scenario "$scenario": the record line is missing',
          );
        });

        _t('a wrong game_id still shows end-fair-failed', (
          WidgetTester tester,
        ) async {
          final String scenario = 'unsaved, $tag, wrong game_id, no roll';
          final _Loader loader = await _unsavedCard(
            tester,
            locale: locale,
            verifyUrl: url,
            gameId: _wrongGameId,
          );
          loader.pending[0].complete(_zeroRolls(gameId: _wrongGameId));
          await _settleOn(tester, _failedKey, scenario: scenario);
        });
      });
    }
  }
}

void main() {
  tearDown(() {
    debugFairSourceOverride = null;
  });

  test('fixture: the game_id constant is the one the chain gives', () {
    expect(
      gameIdForChain(_commit),
      _gameId,
      reason: 'fixture is broken: chain commit $_commit',
    );
  });

  _checkFairnessTests();
  _gameScreenTests();
  _unsavedTests();
}
