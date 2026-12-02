// C-734t: the fill countdown in the lobby (order 734, "Behaviour" items 1 to 8).
//
//   - `lobby-fill-computer-wait` shows from the host snapshot that carries
//     `fill_ms` > 0 (open room, a free seat) and reads the new words with the
//     time left, m:ss in the locale's digits, refreshed each second;
//   - at 0 it is replaced by `lobby-fill-computer` in the same frame, never
//     both at once;
//   - it is disabled: a tap sends no frame and plays no cue; 48 dp or more,
//     with the robot glyph;
//   - a new `fill_ms` restarts the number and the deadline;
//   - never for a guest, a friends-only room, a full room, a snapshot without
//     `fill_ms`, and not at all for `fill_ms` 0;
//   - its semantics label holds the visible text and no ancestor is a live
//     region.
//
// Written from the order's Behaviour list. A real RoomController over
// FakeTransport and a real LobbyScreen; frames pushed one by one. The waiting
// control is found by its key and the glyph by its Icons constant. The words
// are read from lib/l10n/app_<lang>.arb at run time and the time is derived
// with formatCountdown on the lobby's own context, so a missing arb key is a
// red row with a message and no literal digit is pasted.
//
// Time: every wait is `tester.pump(Duration)` on the test clock. No real
// sleeps, no pumpAndSettle while the count is ticking.
//
// Every row runs in en and ar at 320x640 and 412x915. Its name ends with the
// variant, e.g. 'wait.arrival [ar 320x640]'. Rerun one row with:
//   cd packages/ludo_client && flutter test test/c734_fill_countdown_test.dart \
//     --plain-name '<row name with variant>'

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_closing_banner.dart' show formatCountdown;
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c734_fill_countdown_test.dart';
const String _testUrl = 'wss://c734-lobby.invalid/ws';
const String _code = 'K7M2QP';
const String _linkId = 't5k2q9a-x7m3pd';
const Key _fillKey = Key('lobby-fill-computer');
const Key _waitKey = Key('lobby-fill-computer-wait');

// --- the matrix --------------------------------------------------------------

class _Variant {
  const _Variant(this.lang, this.size);

  final String lang;
  final Size size;

  Locale get locale => Locale(lang);

  String get id => '$lang ${size.width.toInt()}x${size.height.toInt()}';
}

const List<_Variant> _variants = <_Variant>[
  _Variant('en', Size(320, 640)),
  _Variant('ar', Size(320, 640)),
  _Variant('en', Size(412, 915)),
  _Variant('ar', Size(412, 915)),
];

void _row(
  String row,
  Future<void> Function(WidgetTester tester, _Variant v, String name) body,
) {
  for (final _Variant v in _variants) {
    final String name = '$row [${v.id}]';
    testWidgets(name, (WidgetTester tester) => body(tester, v, name));
  }
}

// --- strings from the arb files ----------------------------------------------

final Map<String, Map<String, Object?>> _arbs =
    <String, Map<String, Object?>>{};

Map<String, Object?> _arbOf(String lang) => _arbs.putIfAbsent(
  lang,
  () =>
      jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
          as Map<String, Object?>,
);

String _template(String lang) {
  final Object? value = _arbOf(lang)['lobbyFillComputerIn'];
  if (value is! String) {
    fail(
      'expected lib/l10n/app_$lang.arb to hold the string "lobbyFillComputerIn" '
      '(order 734 item 3), found '
      '${value == null ? 'no such key' : value.runtimeType}.',
    );
  }
  return value;
}

// --- frames ------------------------------------------------------------------

int _serverIdSeq = 0;

String _frame(String type, Map<String, Object?> data, {String? re}) {
  _serverIdSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c734-srv-${_serverIdSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String raw) =>
    jsonDecode(raw) as Map<String, Object?>;

class _Seat {
  const _Seat(this.seat, this.name, {this.via = 'link'});

  const _Seat.host(this.name) : seat = 0, via = 'host';

  final int seat;
  final String name;
  final String via;

  Map<String, Object?> toJson() => <String, Object?>{
    'seat': seat,
    'name': name,
    'connected': true,
    'tokens': const <int>[-1, -1, -1, -1],
    'client_seed': null,
    'seed_origin': null,
    'via': via,
  };

  @override
  String toString() => '$seat:$name/$via';
}

const List<_Seat> _threeSeated = <_Seat>[
  _Seat.host('Sam'),
  _Seat(1, 'Ann'),
  _Seat(2, 'Pia', via: 'public'),
];

const List<_Seat> _fourSeated = <_Seat>[
  _Seat.host('Sam'),
  _Seat(1, 'Ann'),
  _Seat(2, 'Pia', via: 'public'),
  _Seat(3, 'Rex', via: 'public'),
];

Map<String, Object?> _roomJson({
  required int seq,
  required List<_Seat> seats,
  required bool open,
  int? fillMs,
}) => <String, Object?>{
  'code': _code,
  'state': 'LOBBY',
  'host_seat': 0,
  'players': 4,
  'open': open,
  'fill_ms': ?fillMs,
  'rules': const <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[for (final _Seat s in seats) s.toJson()],
  'turn': null,
  'winner': null,
  'seq': seq,
  'link_id': _linkId,
  'guest_approval': false,
  'knocks': const <Object?>[],
};

/// The controller's clock, moved by [_Lobby.advance] together with the pump so
/// that `clockNow` and the test's timers agree (the real clock does not move
/// under fake time).
class _Clock {
  DateTime now = DateTime.utc(2026, 12, 2, 9);

  DateTime call() => now;
}

class _Recording implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];

  @override
  void play(FeedbackCue cue) => played.add(cue);
}

// --- the rig -----------------------------------------------------------------

class _Lobby {
  _Lobby._(
    this.tester,
    this.v,
    this.name,
    this.controller,
    this.transport,
    this.feedback,
    this.clock,
  );

  final WidgetTester tester;
  final _Variant v;
  final String name;
  final RoomController controller;
  final FakeTransport transport;
  final _Recording feedback;
  final _Clock clock;
  final List<String> pushed = <String>[];
  int seq = 10;

  /// Test clock elapsed since the last snapshot arrived.
  int msSinceSnapshot = 0;

  String get why =>
      'variant ${v.id}; pushed ${pushed.join(' | ')}; sent '
      '${transport.sentRaw.map((String r) => _decode(r)['t']).toList()}; '
      '$msSinceSnapshot ms of test clock since the last snapshot; on screen: '
      '${screenTexts()}. rerun: '
      "cd packages/ludo_client && flutter test test/$_file --plain-name '$name'";

  static Future<_Lobby> open(
    WidgetTester tester,
    _Variant v,
    String name, {
    required List<_Seat> seats,
    bool host = true,
    bool open = true,
    int? fillMs,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = v.size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final FakeTransport transport = FakeTransport();
    bool connected = false;
    final _Clock clock = _Clock();
    final RoomController controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: (Uri url) async {
        if (connected) {
          throw StateError('c734 rig: a second connect was not expected');
        }
        connected = true;
        return transport as WireTransport;
      },
      clock: clock.call,
      autoReconnectDelays: const <Duration>[],
    );
    final _Recording feedback = _Recording();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(),
        locale: v.locale,
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: FeedbackScope(
          settings: FeedbackSettings.forTest(),
          service: feedback,
          child: LobbyScreen(
            controller: controller,
            action: host ? LobbyAction.create : LobbyAction.join,
            code: host ? null : _code,
            playerName: host ? 'Sam' : 'Bob',
            players: 4,
            open: host && open,
          ),
        ),
      ),
    );
    final _Lobby l = _Lobby._(
      tester,
      v,
      name,
      controller,
      transport,
      feedback,
      clock,
    );
    addTearDown(() async {
      controller.dispose();
    });
    final String request = host ? 'create_room' : 'join_room';
    for (int i = 0; i < 40 && l.sent(request).isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      l.sent(request),
      hasLength(1),
      reason: 'fixture: expected the lobby to send one $request. ${l.why}',
    );
    final String reqId = l.sent(request).last['id']! as String;
    final int mine = host ? 0 : 1;
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': mine,
        'seat_token': 'tok-c734-$mine',
      }),
    );
    l.pushed.add('seat_assigned{seat:$mine}');
    l.pushed.add(
      'room{seats:$seats, open:$open, fill_ms:${fillMs ?? 'absent'}}',
    );
    transport.pushText(
      _frame(
        'room',
        _roomJson(seq: l.seq, seats: seats, open: open, fillMs: fillMs),
        re: reqId,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.connected,
      reason: 'fixture: expected the controller connected. ${l.why}',
    );
    feedback.played.clear();
    return l;
  }

  List<Map<String, Object?>> sent(String type) => <Map<String, Object?>>[
    for (final String raw in transport.sentRaw)
      if (_decode(raw)['t'] == type) _decode(raw),
  ];

  Future<void> pushRoom({
    required List<_Seat> seats,
    required bool open,
    int? fillMs,
  }) async {
    seq += 1;
    pushed.add(
      'room{seq:$seq, seats:$seats, open:$open, '
      'fill_ms:${fillMs ?? 'absent'}}',
    );
    transport.pushText(
      _frame(
        'room',
        _roomJson(seq: seq, seats: seats, open: open, fillMs: fillMs),
      ),
    );
    await tester.pump();
    await tester.pump();
    msSinceSnapshot = 0;
  }

  /// Moves the test clock by [ms] in steps of at most 100 ms.
  Future<void> advance(int ms) async {
    int left = ms;
    while (left > 0) {
      final int step = left < 100 ? left : 100;
      clock.now = clock.now.add(Duration(milliseconds: step));
      await tester.pump(Duration(milliseconds: step));
      left -= step;
      msSinceSnapshot += step;
    }
  }

  /// Advances to [ms] after the last snapshot.
  Future<void> advanceTo(int ms) => advance(ms - msSinceSnapshot);

  /// The words the waiting control must read for [seconds] left, built from
  /// the arb template and formatCountdown on the lobby's own context.
  String expectedWait(int seconds) {
    final BuildContext context = tester.element(find.byType(LobbyScreen));
    return _template(v.lang)
        .replaceAll('{time}', formatCountdown(context, seconds));
  }

  String? waitText() {
    final Finder f = find.descendant(
      of: find.byKey(_waitKey),
      matching: find.byType(Text),
    );
    if (f.evaluate().isEmpty) {
      return null;
    }
    return <String>[
      for (final Element e in f.evaluate())
        (e.widget as Text).data ?? (e.widget as Text).textSpan!.toPlainText(),
    ].join(' ');
  }

  void expectWaitReads(int seconds, String when) {
    expect(
      find.byKey(_waitKey),
      findsOneWidget,
      reason: 'expected lobby-fill-computer-wait $when. $why',
    );
    expect(
      waitText(),
      expectedWait(seconds),
      reason:
          'expected the waiting control to read "${expectedWait(seconds)}" '
          '$when. $why',
    );
  }

  void expectWait(bool present, String when) {
    expect(
      find.byKey(_waitKey),
      present ? findsOneWidget : findsNothing,
      reason:
          'expected ${present ? 'one' : 'no'} lobby-fill-computer-wait $when, '
          'found ${find.byKey(_waitKey).evaluate().length}. $why',
    );
  }

  void expectFill(bool present, String when) {
    expect(
      find.byKey(_fillKey),
      present ? findsOneWidget : findsNothing,
      reason:
          'expected ${present ? 'one' : 'no'} lobby-fill-computer $when, '
          'found ${find.byKey(_fillKey).evaluate().length}. $why',
    );
  }

  /// Never both keys on screen at once.
  void expectNotBoth(String when) {
    expect(
      find.byKey(_waitKey).evaluate().isNotEmpty &&
          find.byKey(_fillKey).evaluate().isNotEmpty,
      isFalse,
      reason:
          'expected lobby-fill-computer-wait and lobby-fill-computer never '
          'together $when. $why',
    );
  }

  String screenTexts() => <String>[
    for (final Element e in find.byType(Text).evaluate())
      (e.widget as Text).data ?? (e.widget as Text).textSpan!.toPlainText(),
  ].join(' / ');

  Future<T> withSemantics<T>(Future<T> Function() body) async {
    final SemanticsHandle h = tester.ensureSemantics();
    try {
      return await body();
    } finally {
      h.dispose();
    }
  }
}

void main() {
  late String install;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    install = await installId();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kInstallIdKey: install,
    });
  });

  _row('wait.arrival: waiting key from the snapshot, number counts down', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    l.expectWait(true, 'at arrival of fill_ms 60000');
    l.expectFill(false, 'at arrival of fill_ms 60000');
    await l.advanceTo(500);
    l.expectWaitReads(60, 'at 500 ms');
    await l.advanceTo(1200);
    l.expectWaitReads(59, 'at 1200 ms');
    await l.advanceTo(29500);
    l.expectWaitReads(31, 'at 29500 ms');
    await l.advanceTo(59500);
    l.expectWaitReads(1, 'at 59500 ms');
    l.expectFill(false, 'at 59500 ms');
  });

  _row('wait.due: at 60000 ms the active control replaces it, never both', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    await l.advanceTo(59000);
    while (l.msSinceSnapshot < 60100) {
      l.expectNotBoth('at ${l.msSinceSnapshot} ms');
      if (l.msSinceSnapshot < 60000) {
        l.expectWait(true, 'at ${l.msSinceSnapshot} ms, before 60000');
        l.expectFill(false, 'at ${l.msSinceSnapshot} ms, before 60000');
      }
      await l.advance(100);
    }
    l.expectNotBoth('at ${l.msSinceSnapshot} ms');
    l.expectWait(false, 'at 60100 ms');
    l.expectFill(true, 'at 60100 ms');
    final Widget keyed = tester.widget(find.byKey(_fillKey));
    expect(
      keyed is ButtonStyleButton && keyed.onPressed != null,
      isTrue,
      reason:
          'expected lobby-fill-computer to be an enabled button at 60100 ms, '
          'found ${keyed.runtimeType}. ${l.why}',
    );
  });

  _row('wait.disabled: a tap sends no frame and plays no cue', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    await l.advanceTo(500);
    l.expectWait(true, 'before the tap');
    final int framesBefore = l.transport.sentRaw.length;
    l.feedback.played.clear();
    l.pushed.add('<tap lobby-fill-computer-wait>');
    await tester.tap(find.byKey(_waitKey), warnIfMissed: false);
    await tester.pump();
    await tester.pump();
    expect(
      l.transport.sentRaw.length,
      framesBefore,
      reason:
          'expected no frame after a tap on the waiting control, '
          '${l.transport.sentRaw.length - framesBefore} were sent. ${l.why}',
    );
    expect(
      l.sent('fill_computer'),
      isEmpty,
      reason: 'expected no fill_computer from the waiting control. ${l.why}',
    );
    expect(
      l.feedback.played,
      isEmpty,
      reason:
          'expected no feedback cue from a tap on the waiting control, '
          'played ${l.feedback.played}. ${l.why}',
    );
    l.expectWait(true, 'after the tap');
  });

  _row('wait.size: 48 dp or more, with the robot glyph', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    l.expectWait(true, 'at arrival');
    final Size size = tester.getSize(find.byKey(_waitKey));
    expect(
      size.height,
      greaterThanOrEqualTo(48),
      reason:
          'expected the waiting control at least 48 logical px tall, it is '
          '${size.height}. ${l.why}',
    );
    expect(
      find.descendant(
        of: find.byKey(_waitKey),
        matching: find.byIcon(Icons.smart_toy_rounded),
      ),
      findsOneWidget,
      reason:
          'expected Icons.smart_toy_rounded inside lobby-fill-computer-wait. '
          '${l.why}',
    );
  });

  _row('wait.restart: a new fill_ms restarts number and deadline', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    await l.advanceTo(2000);
    l.expectWait(true, 'at 2000 ms of fill_ms 60000');
    await l.pushRoom(seats: _threeSeated, open: true, fillMs: 3000);
    l.expectWaitReads(3, 'right after a snapshot with fill_ms 3000');
    l.expectFill(false, 'right after a snapshot with fill_ms 3000');
    await l.advanceTo(2900);
    l.expectWait(true, '2900 ms after fill_ms 3000');
    l.expectFill(false, '2900 ms after fill_ms 3000');
    await l.advanceTo(3000);
    await tester.pump();
    l.expectFill(true, '3000 ms after fill_ms 3000');
    l.expectWait(false, '3000 ms after fill_ms 3000');
  });

  _row('wait.zero: fill_ms 0 never shows the waiting control', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 0,
    );
    for (int i = 0; i < 12; i++) {
      l.expectWait(false, 'at ${l.msSinceSnapshot} ms of fill_ms 0');
      l.expectFill(true, 'at ${l.msSinceSnapshot} ms of fill_ms 0');
      await l.advance(100);
    }
  });

  group('wait.absent', () {
    _row('wait.absent.guest: a guest with a stray fill_ms', (
      tester,
      v,
      name,
    ) async {
      final _Lobby l = await _Lobby.open(
        tester,
        v,
        name,
        seats: _threeSeated,
        host: false,
        fillMs: 60000,
      );
      for (int i = 0; i < 5; i++) {
        l.expectWait(false, 'for a guest at ${l.msSinceSnapshot} ms');
        await l.advance(200);
      }
    });

    _row('wait.absent.friends: a friends-only room', (tester, v, name) async {
      final _Lobby l = await _Lobby.open(
        tester,
        v,
        name,
        seats: _threeSeated,
        open: false,
        fillMs: 60000,
      );
      for (int i = 0; i < 5; i++) {
        l.expectWait(
          false,
          'in a friends-only room at ${l.msSinceSnapshot} ms',
        );
        await l.advance(200);
      }
    });

    _row('wait.absent.full: a full open room', (tester, v, name) async {
      final _Lobby l = await _Lobby.open(
        tester,
        v,
        name,
        seats: _fourSeated,
        fillMs: 60000,
      );
      for (int i = 0; i < 5; i++) {
        l.expectWait(false, 'in a full room at ${l.msSinceSnapshot} ms');
        await l.advance(200);
      }
    });

    _row('wait.absent.nofill: a host snapshot without fill_ms', (
      tester,
      v,
      name,
    ) async {
      final _Lobby l = await _Lobby.open(tester, v, name, seats: _threeSeated);
      for (int i = 0; i < 5; i++) {
        l.expectWait(false, 'without fill_ms at ${l.msSinceSnapshot} ms');
        await l.advance(200);
      }
    });

    _row('wait.absent.room_fills: the last seat taken removes it', (
      tester,
      v,
      name,
    ) async {
      final _Lobby l = await _Lobby.open(
        tester,
        v,
        name,
        seats: _threeSeated,
        fillMs: 60000,
      );
      await l.advanceTo(500);
      l.expectWait(true, 'before the seat is taken');
      await l.pushRoom(seats: _fourSeated, open: true, fillMs: 60000);
      l.expectWait(false, 'after the room filled');
    });
  });

  _row('wait.semantics: label holds the visible text, no live region above', (
    tester,
    v,
    name,
  ) async {
    final _Lobby l = await _Lobby.open(
      tester,
      v,
      name,
      seats: _threeSeated,
      fillMs: 60000,
    );
    await l.advanceTo(500);
    l.expectWait(true, 'at 500 ms');
    await l.withSemantics(() async {
      final SemanticsNode node = tester.getSemantics(find.byKey(_waitKey));
      final String visible = l.expectedWait(60);
      expect(
        node.label,
        contains(visible),
        reason:
            'expected the semantics label of the waiting control to contain '
            '"$visible", it is "${node.label}". ${l.why}',
      );
      SemanticsNode? up = node;
      while (up != null) {
        expect(
          up.flagsCollection.isLiveRegion,
          isFalse,
          reason:
              'expected no live region on or above the waiting control, node '
              '${up.id} (label "${up.label}") is one. ${l.why}',
        );
        up = up.parent;
      }
    });
  });
}
