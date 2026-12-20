// Proof of docs/PROTOCOL.md section 48.1 item 3 on the client: with
// `computer` off, the lobby shows no `lobby-fill-computer*` control and the
// queue sheet shows no `queue-vs-computer`, both live from currentAppNotice.
//
// Written from order 782's pinned interface, not from the screens.
// `currentAppNotice` does not exist until order 782's client half lands, so
// this file does not compile before then.
//
// The lobby rig is the one of c734_fill_countdown_test.dart (a LobbyScreen
// over FakeTransport, the snapshot pushed by hand, the controller's clock
// moved together with the pump). The queue rig is C701Rig of
// support/c701_harness.dart. Every wait is a bounded pump on a condition.
// currentAppNotice and the fetcher overrides are reset in tearDown.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/c701_harness.dart';

const String _file = 'c782_computer_off_test.dart';
const String _testUrl = 'wss://c782-lobby.invalid/ws';
const String _code = 'K7M2QP';
const String _linkId = 't5k2q9a-x7m3pd';

const AppNotice _computerOff = AppNotice(
  maintenance: false,
  chat: true,
  matching: true,
  computer: false,
);

String _reproFor(String name) =>
    "rerun: cd packages/ludo_client && flutter test test/$_file --plain-name '$name'";

// --- the lobby ---------------------------------------------------------------

int _idSeq = 0;

String _frame(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c782-srv-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _seat(int seat, String name, String via) =>
    <String, Object?>{
      'seat': seat,
      'name': name,
      'connected': true,
      'tokens': const <int>[-1, -1, -1, -1],
      'client_seed': null,
      'seed_origin': null,
      'via': via,
    };

Map<String, Object?> _room({required int seq, required int fillMs}) =>
    <String, Object?>{
      'code': _code,
      'state': 'LOBBY',
      'host_seat': 0,
      'players': 4,
      'open': true,
      'fill_ms': fillMs,
      'rules': const <String, Object?>{
        'blocks': true,
        'capture_bonus': true,
        'turn_seconds': 45,
      },
      'chain_commit': 'a' * 64,
      'chain_index': 0,
      'game_id': null,
      'client_seeds': null,
      'seats': <Map<String, Object?>>[
        _seat(0, 'Sam', 'host'),
        _seat(1, 'Ann', 'link'),
        _seat(2, 'Pia', 'public'),
      ],
      'turn': null,
      'winner': null,
      'seq': seq,
      'link_id': _linkId,
      'guest_approval': false,
      'knocks': const <Object?>[],
    };

class _Clock {
  DateTime now = DateTime.utc(2026, 12, 20, 9);
  DateTime call() => now;
}

class _Silent implements FeedbackService {
  @override
  void play(FeedbackCue cue) {}
}

bool _isFillKey(Widget w) {
  final Key? k = w.key;
  return k is ValueKey<String> && k.value.startsWith('lobby-fill-computer');
}

List<String> _fillKeysOnScreen() => <String>[
  for (final Element e in find.byWidgetPredicate(_isFillKey).evaluate())
    (e.widget.key! as ValueKey<String>).value,
];

class _Lobby {
  _Lobby(this.tester, this.lang, this.name);

  final WidgetTester tester;
  final String lang;
  final String name;
  final _Clock clock = _Clock();
  late final RoomController controller;
  late final FakeTransport transport;
  int _msSinceSnapshot = 0;

  String get why =>
      'locale $lang, scenario "$name", on screen '
      '${_fillKeysOnScreen()}; ${_reproFor(name)}';

  Future<void> open({required int fillMs}) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(412, 915);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    transport = FakeTransport();
    controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: (Uri url) async => transport as WireTransport,
      clock: clock.call,
      autoReconnectDelays: const <Duration>[],
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(),
        locale: Locale(lang),
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: FeedbackScope(
          settings: FeedbackSettings.forTest(),
          service: _Silent(),
          child: LobbyScreen(
            controller: controller,
            action: LobbyAction.create,
            playerName: 'Sam',
            players: 4,
            open: true,
          ),
        ),
      ),
    );
    for (int i = 0; i < 40 && _sent('create_room').isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      _sent('create_room'),
      hasLength(1),
      reason: 'fixture: expected one create_room. $why',
    );
    final String reqId = _sent('create_room').last['id']! as String;
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': 0,
        'seat_token': 'tok-c782-0',
      }),
    );
    transport.pushText(
      _frame('room', _room(seq: 10, fillMs: fillMs), re: reqId),
    );
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.connected,
      reason: 'fixture: expected the controller connected. $why',
    );
  }

  List<Map<String, Object?>> _sent(String type) => <Map<String, Object?>>[
    for (final String raw in transport.sentRaw)
      if ((jsonDecode(raw) as Map<String, Object?>)['t'] == type)
        jsonDecode(raw) as Map<String, Object?>,
  ];

  /// Moves the controller clock and the pump together to [ms] after the
  /// snapshot.
  Future<void> advanceTo(int ms) async {
    while (_msSinceSnapshot < ms) {
      final int step = ms - _msSinceSnapshot < 100
          ? ms - _msSinceSnapshot
          : 100;
      clock.now = clock.now.add(Duration(milliseconds: step));
      await tester.pump(Duration(milliseconds: step));
      _msSinceSnapshot += step;
    }
  }

  void expectNoFill(String when) {
    expect(
      _fillKeysOnScreen(),
      isEmpty,
      reason: 'expected no lobby-fill-computer* control $when. $why',
    );
  }

  void expectSomeFill(String when) {
    expect(
      _fillKeysOnScreen(),
      isNotEmpty,
      reason: 'expected a lobby-fill-computer* control $when. $why',
    );
  }
}

// --- the queue sheet ---------------------------------------------------------

Future<C701Rig> _queued(
  WidgetTester tester,
  C701Variant v,
  String row, {
  AppNotice? before,
}) async {
  final C701Rig r = C701Rig(tester, v, file: _file, row: row);
  await r.mount();
  if (before != null) {
    currentAppNotice.value = before;
    await tester.pump();
  }
  await r.typeName();
  await r.enterQueue();
  await r.pushQueued(1, re: r.idOfLast('find_game'));
  return r;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String install;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    install = await installId();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kInstallIdKey: install,
    });
    currentAppNotice.value = AppNotice.defaults;
    // A fetch that answers nothing never changes currentAppNotice, so the
    // case owns the value it sets.
    appNoticeFetcherOverride = () async => null;
    appFloorFetcherOverride = () async => 0;
  });

  tearDown(() {
    currentAppNotice.value = AppNotice.defaults;
    appNoticeFetcherOverride = null;
    appFloorFetcherOverride = null;
  });

  group('lobby', () {
    for (final String lang in <String>['en', 'ar']) {
      testWidgets('$lang: control, computer on offers fill-computer once the '
          'wait is over', (tester) async {
        final _Lobby l = _Lobby(tester, lang, 'lobby control $lang');
        await l.open(fillMs: 60000);
        l.expectSomeFill('while waiting, with computer on');
        await l.advanceTo(60100);
        l.expectSomeFill('after the wait, with computer on');
        expect(
          find.byKey(const Key('lobby-fill-computer')),
          findsOneWidget,
          reason: 'expected the active lobby-fill-computer. ${l.why}',
        );
      });

      testWidgets('$lang: computer off before the lobby opens, no fill '
          'control at any moment', (tester) async {
        currentAppNotice.value = _computerOff;
        final _Lobby l = _Lobby(tester, lang, 'lobby off before $lang');
        await l.open(fillMs: 60000);
        l.expectNoFill('while waiting, computer off');
        await l.advanceTo(30000);
        l.expectNoFill('at 30000 ms, computer off');
        await l.advanceTo(60100);
        l.expectNoFill('after the wait, computer off');
        expect(tester.takeException(), isNull, reason: l.why);
      });

      testWidgets('$lang: computer switched off while the lobby is open '
          'removes the control, and on again brings it back', (tester) async {
        final _Lobby l = _Lobby(tester, lang, 'lobby live $lang');
        await l.open(fillMs: 60000);
        await l.advanceTo(60100);
        l.expectSomeFill('after the wait, computer on');

        currentAppNotice.value = _computerOff;
        await tester.pump();
        l.expectNoFill('right after computer went off');
        await tester.pump(const Duration(milliseconds: 500));
        l.expectNoFill('500 ms after computer went off');

        currentAppNotice.value = AppNotice.defaults;
        await tester.pump();
        l.expectSomeFill('right after computer came back on');
        expect(tester.takeException(), isNull, reason: l.why);
      });

      testWidgets('$lang: computer off while the wait is counting, then on '
          'again after it ended', (tester) async {
        final _Lobby l = _Lobby(tester, lang, 'lobby wait live $lang');
        await l.open(fillMs: 60000);
        l.expectSomeFill('while waiting');
        currentAppNotice.value = _computerOff;
        await tester.pump();
        l.expectNoFill('while waiting, computer off');
        await l.advanceTo(60100);
        l.expectNoFill('after the wait, computer still off');
        currentAppNotice.value = AppNotice.defaults;
        await tester.pump();
        l.expectSomeFill('computer back on after the wait');
      });
    }

    testWidgets('other switches do not touch the fill control', (tester) async {
      final _Lobby l = _Lobby(tester, 'en', 'lobby other switches');
      await l.open(fillMs: 60000);
      await l.advanceTo(60100);
      currentAppNotice.value = const AppNotice(
        maintenance: false,
        chat: false,
        matching: false,
        computer: true,
      );
      await tester.pump();
      l.expectSomeFill('with chat and matching off but computer on');
    });
  });

  group('queue sheet', () {
    for (final C701Variant v in <C701Variant>[
      const C701Variant(Locale('en'), kSmallPhone),
      const C701Variant(Locale('ar'), kSmallPhone),
    ]) {
      testWidgets('${v.id}: control, computer on shows queue-vs-computer', (
        tester,
      ) async {
        final C701Rig r = await _queued(tester, v, 'queue control ${v.id}');
        try {
          expect(
            find.byKey(queueVsComputerKey),
            findsOneWidget,
            reason: 'expected queue-vs-computer with computer on. ${r.repro}',
          );
        } finally {
          await r.finish();
        }
      });

      testWidgets('${v.id}: computer off before the sheet opens hides it', (
        tester,
      ) async {
        final C701Rig r = await _queued(
          tester,
          v,
          'queue off before ${v.id}',
          before: _computerOff,
        );
        try {
          expect(
            find.byKey(queueSheetKey),
            findsOneWidget,
            reason: 'the waiting window itself must stay up. ${r.repro}',
          );
          expect(
            find.byKey(queueVsComputerKey),
            findsNothing,
            reason: 'expected no queue-vs-computer, computer off. ${r.repro}',
          );
          expect(
            find.byKey(queueCancelKey),
            findsOneWidget,
            reason: 'the cancel control must stay. ${r.repro}',
          );
          expect(tester.takeException(), isNull, reason: r.repro);
        } finally {
          await r.finish();
        }
      });

      testWidgets('${v.id}: flipping while the sheet is open updates it '
          'live', (tester) async {
        final C701Rig r = await _queued(tester, v, 'queue live ${v.id}');
        try {
          expect(
            find.byKey(queueVsComputerKey),
            findsOneWidget,
            reason: 'precondition: control shown. ${r.repro}',
          );

          currentAppNotice.value = _computerOff;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            find.byKey(queueVsComputerKey),
            findsNothing,
            reason:
                'expected queue-vs-computer gone after computer went '
                'off. ${r.repro}',
          );
          expect(
            find.byKey(queueSheetKey),
            findsOneWidget,
            reason: 'the sheet must stay up. ${r.repro}',
          );

          currentAppNotice.value = AppNotice.defaults;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            find.byKey(queueVsComputerKey),
            findsOneWidget,
            reason:
                'expected queue-vs-computer back after computer came '
                'on. ${r.repro}',
          );
          expect(tester.takeException(), isNull, reason: r.repro);
        } finally {
          await r.finish();
        }
      });
    }

    testWidgets('a resolved line with computer off still seats the player '
        'without the control', (tester) async {
      final C701Rig r = await _queued(
        tester,
        const C701Variant(Locale('en'), kSmallPhone),
        'queue off then queued again',
        before: _computerOff,
      );
      try {
        await r.pushQueued(2, ticket: 'tkt0123456789abcdefghij');
        expect(
          find.byKey(queueVsComputerKey),
          findsNothing,
          reason: 'a new position must not bring the control back. ${r.repro}',
        );
        expect(
          find.byKey(queueSheetKey),
          findsOneWidget,
          reason: 'the sheet stays for a new position. ${r.repro}',
        );
      } finally {
        await r.finish();
      }
    });
  });
}
