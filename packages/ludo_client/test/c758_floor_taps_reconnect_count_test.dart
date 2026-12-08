// Proof of order 758 (work/ludo/orders/758-x255-floor-taps-already-in-room-
// reconnect-count.md), written from the order text and the pinned interface,
// not from the implementation:
//
//   1. Below the update floor a tap on Rejoin, Create room and Join a game
//      plays FeedbackCue.invalidTap once, shakes the tapped control (the
//      Transform under ValueKey('home-floor-shake-<rejoin|create|join>')),
//      pulses the banner (the Transform under ValueKey(
//      'home-floor-banner-pulse')) and opens, starts and sends nothing. With
//      animations disabled the cue still plays and both Transforms stay the
//      identity. The three controls report Semantics isEnabled false.
//   2. lobbyErrorMessage maps ALREADY_IN_ROOM to homeAlreadyInGame and the
//      lobby offers no Retry for it.
//   3. RoomController.reconnectTryNumber / reconnectTryTotal count the
//      automatic tries, and the new l10n key reconnectAttemptOf is drawn under
//      the reconnecting line on the game screen, the lobby and the queue
//      sheet under ValueKey('reconnect-try-line').
//
// The symbols this file needs and the implementation adds (the two getters,
// reconnectAttemptOf, the four home keys, reconnect-try-line) do not exist on
// a branch without order 758, so this file does not compile there. That is
// expected.
//
// Every failure message carries a scenario string (locale, floor, build,
// delays, path) naming what to rerun; there is no randomness in this file.
//
// Waits: bounded pump() calls on the fake clock only. No pumpAndSettle once
// a countdown, a spinner or a banner animation can be live.
//
// Ambiguity reported with this file: the queue sheet draws its reconnecting
// row from queueReconnecting, which is driven by the find_game retry timer,
// while reconnectTryNumber is driven by the automatic resume sequence, which
// needs a held room. findGame is refused while a room is held, so on the real
// controller the two are never true together. The queue group below therefore
// pins "absent while the number is 0" on the real controller, and pins the
// wiring ("shown whenever the number is above 0") on a controller subclass
// that overrides only the two read-only getters.

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/session_memory.dart' show SeatRecord;
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

// --- keys the order fixes ---------------------------------------------------

const Key _shakeRejoin = ValueKey<String>('home-floor-shake-rejoin');
const Key _shakeCreate = ValueKey<String>('home-floor-shake-create');
const Key _shakeJoin = ValueKey<String>('home-floor-shake-join');
const Key _bannerPulse = ValueKey<String>('home-floor-banner-pulse');
const Key _tryLine = ValueKey<String>('reconnect-try-line');
const Key _bannerKey = Key('home-update-banner');
const Key _rejoinKey = Key('home-rejoin-button');

const String _testUrl = 'wss://c758-test.invalid/ws';
const String _seatPrefsKey = 'session.seat';
const String _kCode = 'K7M2QP';
const String _kToken = 'tok-c758-seed-001';

// --- the ladder rule, computed from the order text --------------------------

/// The delays one automatic sequence schedules: every entry of [delays], then
/// the last step repeated while the scheduled sum stays within [budget]
/// (order 758 item 3; PROTOCOL section 43 item 6). Empty delays schedule
/// nothing.
List<Duration> ladderOf(List<Duration> delays, Duration budget) {
  if (delays.isEmpty) {
    return <Duration>[];
  }
  final List<Duration> out = List<Duration>.of(delays);
  Duration sum = delays.fold(Duration.zero, (Duration a, Duration b) => a + b);
  while (sum + delays.last <= budget) {
    out.add(delays.last);
    sum += delays.last;
  }
  return out;
}

// --- recording feedback ------------------------------------------------------

class _Recording implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];
  int get invalidTaps =>
      played.where((FeedbackCue c) => c == FeedbackCue.invalidTap).length;

  @override
  void play(FeedbackCue cue) => played.add(cue);
}

class _PushCounter extends NavigatorObserver {
  int pushes = 0;
  final List<String> names = <String>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes += 1;
    names.add('${route.runtimeType}:${route.settings.name}');
  }
}

class _CountingFactory {
  final List<RoomController> controllers = <RoomController>[];
  final List<FakeTransport> transports = <FakeTransport>[];

  RoomController call() {
    final FakeTransport transport = FakeTransport();
    transports.add(transport);
    final RoomController controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: (Uri url) async => transport,
    );
    controllers.add(controller);
    return controller;
  }

  int get sentFrames => transports.fold(
    0,
    (int total, FakeTransport t) => total + t.sentRaw.length,
  );

  void disposeAll() {
    for (final RoomController c in controllers) {
      try {
        c.dispose();
      } on Object {
        // Already retired by Home.
      }
    }
  }
}

// =============================================================================
// Part 1: home below and above the floor
// =============================================================================

AppLocalizations _loc(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(Scaffold).first));

class _HomeRig {
  _HomeRig(
    this.tester, {
    required this.lang,
    required this.floor,
    required this.build,
    required this.reduceMotion,
    this.seat = false,
  });

  final WidgetTester tester;
  final String lang;
  final int? floor;
  final int? build;
  final bool reduceMotion;
  final bool seat;
  final _Recording feedback = _Recording();
  final _PushCounter routes = _PushCounter();
  final _CountingFactory factory = _CountingFactory();

  String get scenario =>
      'scenario "floor-taps": locale $lang, floor $floor, build $build, '
      'disableAnimations $reduceMotion, saved seat $seat, view 412x915; '
      'rerun: flutter test test/c758_floor_taps_reconnect_count_test.dart '
      '--plain-name "c758"';

  Future<void> mount() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      if (seat) _seatPrefsKey: <String>[_kCode, '2', _kToken],
    });
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final FeedbackSettings settings = FeedbackSettings.forTest();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        locale: Locale(lang),
        supportedLocales: appSupportedLocales,
        navigatorObservers: <NavigatorObserver>[routes],
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (BuildContext context, Widget? child) {
          return FeedbackScope(
            settings: settings,
            service: feedback,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: reduceMotion),
              child: child!,
            ),
          );
        },
        home: HomeScreen(
          onToggleLocale: () {},
          controllerFactory: factory.call,
          initialLinkReader: () => Future<Uri?>.value(),
          linkStream: () => const Stream<Uri>.empty(),
          appFloorFetcher: () async => floor,
          appBuildReader: () => build,
          updateLauncher: (Uri url) async => true,
        ),
      ),
    );
    // Home's banner and any entrance animation: bounded frames, never
    // pumpAndSettle (the pulse and shake controllers may be live).
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    addTearDown(factory.disposeAll);
  }

  Future<void> typeName() => enterName(tester, 'Sam');

  Transform? _transformUnder(Key key) {
    final Finder found = find.descendant(
      of: find.byKey(key),
      matching: find.byType(Transform),
    );
    if (found.evaluate().isEmpty) {
      return null;
    }
    return tester.widget<Transform>(found.first);
  }

  /// True when the wrapper at [key] exists, holds a Transform and that
  /// Transform's matrix is the identity.
  bool identityUnder(Key key) {
    final Transform? t = _transformUnder(key);
    if (t == null) {
      fail(
        '$scenario: expected a Transform under $key (the order says the '
        'wrapper must render one as its nearest descendant), found none',
      );
    }
    return t.transform.isIdentity();
  }

  Future<void> tapKey(Key key) async {
    final Finder f = find.byKey(key);
    expect(f, findsOneWidget, reason: '$scenario: expected one $key on home');
    await tester.ensureVisible(f);
    await tester.pump();
    await tester.tap(f, warnIfMissed: false);
    await tester.pump();
  }
}

void _usesHomeBelowFloor() {
  const List<(String, Key, Key)> controls = <(String, Key, Key)>[
    ('create', createRoomButtonKey, _shakeCreate),
    ('join', joinGameButtonKey, _shakeJoin),
    ('rejoin', _rejoinKey, _shakeRejoin),
  ];

  for (final String lang in <String>['en', 'ar']) {
    for (final (String name, Key control, Key shake) in controls) {
      testWidgets('c758 below the floor $lang: one tap on $name plays one '
          'invalidTap, shakes it, pulses the banner, opens nothing', (
        tester,
      ) async {
        final _HomeRig rig = _HomeRig(
          tester,
          lang: lang,
          floor: 610,
          build: 603,
          reduceMotion: false,
          seat: true,
        );
        await rig.mount();
        await rig.typeName();
        final String s = rig.scenario;
        expect(find.byKey(_bannerKey), findsOneWidget, reason: s);
        expect(
          rig.identityUnder(shake),
          isTrue,
          reason: '$s: $shake must be at rest (identity) before any tap',
        );
        expect(
          rig.identityUnder(_bannerPulse),
          isTrue,
          reason: '$s: the banner pulse must be at rest before any tap',
        );
        final int cuesBefore = rig.feedback.invalidTaps;
        final int pushesBefore = rig.routes.pushes;

        await rig.tapKey(control);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          rig.feedback.invalidTaps - cuesBefore,
          1,
          reason:
              '$s: one tap on $name must play FeedbackCue.invalidTap exactly '
              'once, played ${rig.feedback.played}',
        );
        expect(
          rig.identityUnder(shake),
          isFalse,
          reason:
              '$s: 100 ms after a tap on $name the Transform under $shake '
              'must be displaced, it is still the identity',
        );
        expect(
          rig.identityUnder(_bannerPulse),
          isFalse,
          reason:
              '$s: 100 ms after a tap on $name the banner pulse '
              'Transform must be scaled, it is still the identity',
        );
        for (final (String other, Key _, Key otherShake) in controls) {
          if (other == name) continue;
          expect(
            rig.identityUnder(otherShake),
            isTrue,
            reason: '$s: tapping $name must not shake $other',
          );
        }

        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          rig.identityUnder(shake),
          isTrue,
          reason:
              '$s: 1 s after the tap the shake on $name must be back at '
              'the identity',
        );
        expect(
          rig.identityUnder(_bannerPulse),
          isTrue,
          reason:
              '$s: 1 s after the tap the banner pulse must be back at '
              'the identity',
        );
        expect(
          rig.feedback.invalidTaps - cuesBefore,
          1,
          reason: '$s: the cue count must still be one a second later',
        );

        expect(
          find.byKey(createRoomSheetKey),
          findsNothing,
          reason: '$s: a create sheet opened below the floor',
        );
        expect(
          find.byKey(joinSheetKey),
          findsNothing,
          reason: '$s: a join sheet opened below the floor',
        );
        expect(
          rig.factory.controllers,
          isEmpty,
          reason:
              '$s: a tap on $name built ${rig.factory.controllers.length} '
              'controller(s) below the floor, expected none',
        );
        expect(rig.factory.sentFrames, 0, reason: '$s: a frame was sent');
        expect(
          rig.routes.pushes,
          pushesBefore,
          reason:
              '$s: a route was pushed by a tap on $name: ${rig.routes.names}',
        );
        expect(tester.takeException(), isNull, reason: s);
      });

      testWidgets('c758 below the floor $lang, animations disabled: a tap on '
          '$name still plays the cue, both Transforms stay identity', (
        tester,
      ) async {
        final _HomeRig rig = _HomeRig(
          tester,
          lang: lang,
          floor: 610,
          build: 603,
          reduceMotion: true,
          seat: true,
        );
        await rig.mount();
        await rig.typeName();
        final String s = rig.scenario;
        final int cuesBefore = rig.feedback.invalidTaps;

        await rig.tapKey(control);
        for (int i = 0; i < 8; i++) {
          expect(
            rig.identityUnder(shake),
            isTrue,
            reason:
                '$s: with animations disabled the shake on $name must '
                'stay the identity (frame $i after the tap)',
          );
          expect(
            rig.identityUnder(_bannerPulse),
            isTrue,
            reason:
                '$s: with animations disabled the banner pulse must '
                'stay the identity (frame $i after the tap)',
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          rig.feedback.invalidTaps - cuesBefore,
          1,
          reason:
              '$s: animations disabled shortens motion, never the cue: one '
              'invalidTap expected for a tap on $name, played '
              '${rig.feedback.played}',
        );
        expect(find.byKey(createRoomSheetKey), findsNothing, reason: s);
        expect(find.byKey(joinSheetKey), findsNothing, reason: s);
        expect(rig.factory.controllers, isEmpty, reason: s);
      });
    }

    testWidgets('c758 below the floor $lang: two taps in a row play two cues '
        'and the second shake restarts from rest', (tester) async {
      final _HomeRig rig = _HomeRig(
        tester,
        lang: lang,
        floor: 610,
        build: 603,
        reduceMotion: false,
        seat: true,
      );
      await rig.mount();
      await rig.typeName();
      final String s = rig.scenario;
      await rig.tapKey(createRoomButtonKey);
      await tester.pump(const Duration(seconds: 1));
      await rig.tapKey(createRoomButtonKey);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        rig.feedback.invalidTaps,
        2,
        reason:
            '$s: two taps must play two cues, played '
            '${rig.feedback.played}',
      );
      expect(
        rig.identityUnder(_shakeCreate),
        isFalse,
        reason: '$s: a second tap after rest must shake again',
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 50));
      expect(rig.identityUnder(_shakeCreate), isTrue, reason: s);
    });

    testWidgets('c758 below the floor $lang: tapping with the name empty '
        'still refuses quietly and opens nothing', (tester) async {
      final _HomeRig rig = _HomeRig(
        tester,
        lang: lang,
        floor: 610,
        build: 603,
        reduceMotion: false,
      );
      await rig.mount();
      final String s = rig.scenario;
      await rig.tapKey(createRoomButtonKey);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(createRoomSheetKey),
        findsNothing,
        reason: '$s: an empty-name tap below the floor opened the sheet',
      );
      expect(rig.factory.controllers, isEmpty, reason: s);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull, reason: s);
    });

    testWidgets('c758 below the floor $lang: create, join and rejoin report '
        'Semantics isEnabled false and keep their labels', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final _HomeRig rig = _HomeRig(
        tester,
        lang: lang,
        floor: 610,
        build: 603,
        reduceMotion: false,
        seat: true,
      );
      await rig.mount();
      final String s = rig.scenario;
      final AppLocalizations loc = _loc(tester);
      final Map<Key, String> labelOf = <Key, String>{
        createRoomButtonKey: loc.homeCreateRoomButton,
        joinGameButtonKey: loc.homeJoinGameButton,
      };
      for (final Key key in <Key>[
        createRoomButtonKey,
        joinGameButtonKey,
        _rejoinKey,
      ]) {
        await tester.ensureVisible(find.byKey(key));
        await tester.pump();
        final SemanticsNode node = tester.getSemantics(find.byKey(key));
        expect(
          node.flagsCollection.isEnabled,
          Tristate.isFalse,
          reason:
              '$s: $key must be announced as disabled below the floor '
              '(Semantics enabled: false), its flags are '
              '${node.flagsCollection}',
        );
        final String? want = labelOf[key];
        if (want != null) {
          expect(
            node.label,
            contains(want),
            reason:
                '$s: $key must keep its label "$want", reads "${node.label}"',
          );
        } else {
          expect(
            node.label.isNotEmpty,
            isTrue,
            reason: '$s: $key (rejoin) must keep a non-empty label',
          );
        }
      }
      handle.dispose();
    });
  }
}

void _usesHomeAboveFloor() {
  for (final String lang in <String>['en', 'ar']) {
    testWidgets('c758 above the floor $lang: create and join open their '
        'sheets and a named tap plays no invalidTap', (tester) async {
      final _HomeRig rig = _HomeRig(
        tester,
        lang: lang,
        floor: 603,
        build: 603,
        reduceMotion: false,
      );
      await rig.mount();
      await rig.typeName();
      final String s = rig.scenario;
      expect(find.byKey(_bannerKey), findsNothing, reason: s);

      await rig.tapKey(createRoomButtonKey);
      await pumpUntilFound(
        tester,
        find.byKey(createRoomSheetKey),
        what: 'the create sheet above the floor. $s',
      );
      expect(
        rig.feedback.invalidTaps,
        0,
        reason: '$s: a named create tap above the floor played invalidTap',
      );
      await backOutOfSheet(tester, createRoomSheetKey);

      await rig.tapKey(joinGameButtonKey);
      await pumpUntilFound(
        tester,
        find.byKey(joinSheetKey),
        what: 'the join sheet above the floor. $s',
      );
      expect(
        rig.feedback.invalidTaps,
        0,
        reason: '$s: a named join tap above the floor played invalidTap',
      );
      expect(tester.takeException(), isNull, reason: s);
    });

    testWidgets('c758 above the floor $lang: no floor answer at all behaves '
        'as above the floor', (tester) async {
      final _HomeRig rig = _HomeRig(
        tester,
        lang: lang,
        floor: null,
        build: 603,
        reduceMotion: false,
      );
      await rig.mount();
      await rig.typeName();
      await rig.tapKey(createRoomButtonKey);
      await pumpUntilFound(
        tester,
        find.byKey(createRoomSheetKey),
        what: 'the create sheet with an unknown floor. ${rig.scenario}',
      );
      expect(rig.feedback.invalidTaps, 0, reason: rig.scenario);
    });
  }
}

// =============================================================================
// Part 2: ALREADY_IN_ROOM in the lobby
// =============================================================================

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;
String _idOf(String sent) => _decode(sent)['id']! as String;

int _serverSeq = 0;
String _frame({
  required String type,
  String? re,
  Map<String, Object?> data = const <String, Object?>{},
}) {
  _serverSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c758-srv-${_serverSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _seatJson(int seat, {String name = 'Sam'}) =>
    <String, Object?>{
      'seat': seat,
      'name': name,
      'connected': true,
      'tokens': <int>[-1, -1, -1, -1],
      'client_seed': null,
      'seed_origin': null,
    };

Map<String, Object?> _roomJson({
  String state = 'LOBBY',
  List<Map<String, Object?>>? seats,
  Map<String, Object?>? turn,
}) => <String, Object?>{
  'code': 'ABC234',
  'state': state,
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
  'seats': seats ?? <Map<String, Object?>>[_seatJson(0)],
  'turn': turn,
  'winner': null,
  'seq': 1,
};

Widget _harness(Widget child, Locale locale) => MaterialApp(
  locale: locale,
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: child,
);

/// A connector: the first call hands out [first]; every later call parks a
/// Completer the test settles (error = the attempt fails at the transport).
class _Connector {
  _Connector(this.first);
  final FakeTransport first;
  final List<Completer<WireTransport>> parked = <Completer<WireTransport>>[];
  final List<FakeTransport> accepted = <FakeTransport>[];
  int calls = 0;

  Future<WireTransport> call(Uri url) {
    calls += 1;
    if (calls == 1) {
      return Future<WireTransport>.value(first);
    }
    final Completer<WireTransport> c = Completer<WireTransport>();
    parked.add(c);
    return c.future;
  }

  void failLatest() {
    parked.removeLast().completeError(StateError('c758: transport refused'));
  }

  FakeTransport acceptLatest() {
    final FakeTransport t = FakeTransport();
    accepted.add(t);
    parked.removeLast().complete(t);
    return t;
  }
}

void _alreadyInRoomTests() {
  for (final String lang in <String>['en', 'ar']) {
    test('c758 lobbyErrorMessage($lang, ALREADY_IN_ROOM) is homeAlreadyInGame '
        'and not the generic line', () {
      final AppLocalizations loc = lookupAppLocalizations(Locale(lang));
      final String got = lobbyErrorMessage(loc, 'ALREADY_IN_ROOM');
      expect(
        got,
        loc.homeAlreadyInGame,
        reason:
            'scenario "already-in-room-map": locale $lang, expected '
            '"${loc.homeAlreadyInGame}", got "$got"',
      );
      expect(
        got,
        isNot(loc.lobbyErrorGeneric),
        reason:
            'scenario "already-in-room-map": locale $lang fell through '
            'to lobbyErrorGeneric',
      );
      expect(
        lobbyErrorMessage(loc, 'NO_SUCH_ROOM'),
        loc.lobbyErrorNoSuchRoom,
        reason: 'control: the existing NO_SUCH_ROOM mapping must be intact',
      );
    });

    for (final (String code, bool retry) in <(String, bool)>[
      ('ALREADY_IN_ROOM', false),
      ('RATE_LIMITED', true),
    ]) {
      testWidgets(
        'c758 lobby $lang: a resume refused with $code '
        '${retry ? 'still offers Retry (control)' : 'shows the wording and offers no Retry'}',
        (tester) async {
          final String s =
              'scenario "lobby-already-in-room": locale $lang, code $code';
          final FakeTransport transport = FakeTransport();
          final _Connector connector = _Connector(transport);
          final RoomController controller = RoomController(
            serverUrl: Uri.parse(_testUrl),
            connect: connector.call,
          );
          await tester.pumpWidget(
            _harness(
              LobbyScreen(
                controller: controller,
                action: LobbyAction.resume,
                playerName: 'Sam',
                resume: const SeatRecord(
                  code: _kCode,
                  seat: 1,
                  seatToken: _kToken,
                ),
              ),
              Locale(lang),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(
            transport.sentRaw,
            isNotEmpty,
            reason: '$s: fixture: the resume request must have been sent',
          );
          transport.pushText(
            _frame(
              type: 'error',
              re: _idOf(transport.sentRaw.last),
              data: <String, Object?>{'code': code, 'message': ''},
            ),
          );
          await tester.pump();
          await tester.pump();
          final AppLocalizations loc = AppLocalizations.of(
            tester.element(find.byType(LobbyScreen)),
          );
          expect(controller.errorCode, code, reason: '$s: fixture');
          expect(
            find.byKey(const Key('lobby-error')),
            findsOneWidget,
            reason: '$s: expected the error body',
          );
          if (code == 'ALREADY_IN_ROOM') {
            expect(
              find.text(loc.homeAlreadyInGame),
              findsWidgets,
              reason: '$s: the card must read "${loc.homeAlreadyInGame}"',
            );
            expect(
              find.text(loc.lobbyErrorGeneric),
              findsNothing,
              reason: '$s: the card must not read the generic line',
            );
          }
          expect(
            find.byKey(const Key('lobby-retry-button')),
            retry ? findsOneWidget : findsNothing,
            reason: '$s: Retry must be ${retry ? 'offered' : 'absent'}',
          );
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        },
      );
    }
  }
}

// =============================================================================
// Part 3: the try counter on the controller
// =============================================================================

class _Walk {
  _Walk({
    required this.delays,
    required this.budget,
    required this.immediate,
    this.label = '',
  });

  final List<Duration> delays;
  final Duration budget;
  final bool immediate;
  final String label;

  late final List<Duration> ladder = ladderOf(delays, budget);
  int get expectedTotal => ladder.length + (immediate ? 1 : 0);

  String get scenario =>
      'scenario "try-counter$label": delays $delays, budget $budget, '
      '${immediate ? 'immediate' : 'delayed'} path, ladder '
      '${ladder.length} step(s), expected total $expectedTotal';

  late final FakeTransport first = FakeTransport();
  late final _Connector connector = _Connector(first);
  late final RoomController controller = RoomController(
    serverUrl: Uri.parse(_testUrl),
    connect: connector.call,
    autoReconnectDelays: delays,
    autoReconnectBudget: budget,
  );

  /// Connects as host, then drops the socket. After this a delayed sequence
  /// is pending (try 1).
  Future<void> connectAndDrop(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    unawaited(controller.createRoom(name: 'Sam', players: 2));
    await tester.pump();
    await tester.pump();
    final String id = _idOf(first.sentRaw.last);
    first.pushText(
      _frame(
        type: 'seat_assigned',
        data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
      ),
    );
    first.pushText(_frame(type: 'room', re: id, data: _roomJson()));
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.connected,
      reason: '$scenario: fixture, the create must land connected',
    );
    expect(controller.reconnectTryNumber, 0, reason: '$scenario: idle number');
    expect(controller.reconnectTryTotal, 0, reason: '$scenario: idle total');
    first.endFromFarSide();
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.closed,
      reason: '$scenario: fixture, the drop must land closed',
    );
  }

  void expectCounts(int number, String when) {
    expect(
      controller.reconnectTryNumber,
      number,
      reason:
          '$scenario: reconnectTryNumber $when, expected $number, got '
          '${controller.reconnectTryNumber}',
    );
    expect(
      controller.reconnectTryTotal,
      expectedTotal,
      reason:
          '$scenario: reconnectTryTotal $when must stay constant at '
          '$expectedTotal, got ${controller.reconnectTryTotal}',
    );
  }

  /// Walks every try of the sequence to its end, failing each at the
  /// transport, and checks the counts at every state on the way.
  Future<void> run(WidgetTester tester) async {
    await connectAndDrop(tester);
    int tries = ladder.length;
    int number = 1;
    if (immediate) {
      expect(
        controller.autoReconnectPending,
        isTrue,
        reason: '$scenario: fixture, the drop must leave a timer pending',
      );
      controller.onAppResumed();
      await tester.pump();
      await tester.pump();
      expect(
        controller.phase,
        RoomPhase.connecting,
        reason: '$scenario: the immediate try must be in flight',
      );
      expect(controller.autoReconnectPending, isFalse, reason: scenario);
      expectCounts(1, 'during the immediate try');
      tries += 1;
      connector.failLatest();
      await tester.pump();
      await tester.pump();
      number = 2;
      // The next timer is pending; it will run try 2, using ladder[0].
    }
    for (int i = 0; i < ladder.length; i++) {
      expect(
        controller.autoReconnectPending,
        isTrue,
        reason: '$scenario: a timer must be pending before try $number',
      );
      expectCounts(number, 'while the timer for try $number is pending');
      await tester.pump(ladder[i]);
      await tester.pump();
      expect(
        controller.phase,
        RoomPhase.connecting,
        reason: '$scenario: try $number must be in flight after its delay',
      );
      expectCounts(number, 'while try $number is in flight');
      connector.failLatest();
      await tester.pump();
      await tester.pump();
      number += 1;
    }
    expect(
      number - 1,
      tries,
      reason: '$scenario: fixture, walked $tries tries',
    );
    expect(
      controller.autoReconnectPending,
      isFalse,
      reason: '$scenario: the ladder is spent, nothing may be pending',
    );
    expect(
      controller.reconnectTryNumber,
      0,
      reason:
          '$scenario: reconnectTryNumber must be 0 once the sequence '
          'gave up, got ${controller.reconnectTryNumber}',
    );
    expect(
      controller.reconnectTryTotal,
      0,
      reason:
          '$scenario: reconnectTryTotal must be 0 once the sequence gave '
          'up, got ${controller.reconnectTryTotal}',
    );
  }
}

const List<Duration> _shortDelays = <Duration>[
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 3),
];

void _counterTests() {
  testWidgets('c758 counter, delayed path, bare ladder: 1 pending, 1 in '
      'flight, 2 after the failure, ... then 0', (tester) async {
    final _Walk w = _Walk(
      delays: _shortDelays,
      budget: Duration.zero,
      immediate: false,
    );
    await w.run(tester);
    expect(w.expectedTotal, 3, reason: 'fixture: three delays, no budget');
    w.controller.dispose();
  });

  testWidgets('c758 counter, delayed path, last step repeated inside a '
      'budget', (tester) async {
    // 1 + 2 = 3 s scheduled; 2 s steps repeat while the sum stays <= 9 s:
    // 5, 7, 9 -> three repeats, so five delays in all.
    final _Walk w = _Walk(
      delays: const <Duration>[Duration(seconds: 1), Duration(seconds: 2)],
      budget: const Duration(seconds: 9),
      immediate: false,
      label: '-budget',
    );
    expect(w.ladder.length, 5, reason: 'fixture: ladder helper');
    await w.run(tester);
    w.controller.dispose();
  });

  testWidgets('c758 counter, a budget below the sum adds nothing and never '
      'cuts the listed delays', (tester) async {
    final _Walk w = _Walk(
      delays: const <Duration>[Duration(seconds: 1), Duration(seconds: 2)],
      budget: const Duration(seconds: 1),
      immediate: false,
      label: '-small-budget',
    );
    expect(w.ladder.length, 2, reason: 'fixture: ladder helper');
    await w.run(tester);
    w.controller.dispose();
  });

  testWidgets('c758 counter, immediate path (app resume): 1 during the '
      'immediate try, 2 while the next timer is pending, total one higher', (
    tester,
  ) async {
    final _Walk w = _Walk(
      delays: _shortDelays,
      budget: Duration.zero,
      immediate: true,
    );
    await w.run(tester);
    expect(w.expectedTotal, 4, reason: 'fixture: three delays plus one');
    w.controller.dispose();
  });

  testWidgets('c758 counter, immediate path inside a budget', (tester) async {
    final _Walk w = _Walk(
      delays: const <Duration>[Duration(seconds: 1), Duration(seconds: 2)],
      budget: const Duration(seconds: 9),
      immediate: true,
      label: '-budget',
    );
    await w.run(tester);
    expect(w.expectedTotal, 6, reason: 'fixture: five delays plus one');
    w.controller.dispose();
  });

  testWidgets('c758 counter, single-delay ladder: total 1 delayed, 2 '
      'immediate', (tester) async {
    for (final bool immediate in <bool>[false, true]) {
      final _Walk w = _Walk(
        delays: const <Duration>[Duration(seconds: 1)],
        budget: Duration.zero,
        immediate: immediate,
        label: '-single',
      );
      await w.run(tester);
      expect(w.expectedTotal, immediate ? 2 : 1, reason: 'fixture');
      w.controller.dispose();
      await tester.pump();
    }
  });

  testWidgets('c758 counter: production constants walk to 15 delayed and 16 '
      'immediate, totals computed from kAutoReconnectDelays and '
      'kAutoReconnectBudget', (tester) async {
    final int computed = ladderOf(
      kAutoReconnectDelays,
      kAutoReconnectBudget,
    ).length;
    expect(
      computed,
      15,
      reason:
          'the order says the production ladder is 15 delayed (16 immediate); '
          'the constants kAutoReconnectDelays $kAutoReconnectDelays and '
          'kAutoReconnectBudget $kAutoReconnectBudget compute to $computed',
    );
    for (final bool immediate in <bool>[false, true]) {
      final _Walk w = _Walk(
        delays: kAutoReconnectDelays,
        budget: kAutoReconnectBudget,
        immediate: immediate,
        label: '-production',
      );
      await w.run(tester);
      expect(
        w.expectedTotal,
        immediate ? 16 : 15,
        reason: 'order 758: production total is 15 delayed and 16 immediate',
      );
      w.controller.dispose();
      await tester.pump();
    }
  });

  testWidgets('c758 counter: production total read off a fresh drop is 15 '
      'delayed and 16 after an app resume', (tester) async {
    final _Walk w = _Walk(
      delays: kAutoReconnectDelays,
      budget: kAutoReconnectBudget,
      immediate: false,
      label: '-production-total',
    );
    await w.connectAndDrop(tester);
    expect(
      w.controller.reconnectTryTotal,
      15,
      reason:
          '${w.scenario}: delayed total must be 15, got '
          '${w.controller.reconnectTryTotal}',
    );
    expect(w.controller.reconnectTryNumber, 1, reason: w.scenario);
    w.controller.onAppResumed();
    await tester.pump();
    await tester.pump();
    expect(
      w.controller.reconnectTryTotal,
      16,
      reason:
          '${w.scenario}: immediate total must be 16, got '
          '${w.controller.reconnectTryTotal}',
    );
    expect(w.controller.reconnectTryNumber, 1, reason: w.scenario);
    w.controller.dispose();
  });

  testWidgets('c758 counter: success ends the sequence, both go to 0', (
    tester,
  ) async {
    for (final bool immediate in <bool>[false, true]) {
      final _Walk w = _Walk(
        delays: _shortDelays,
        budget: Duration.zero,
        immediate: immediate,
        label: '-success',
      );
      await w.connectAndDrop(tester);
      if (immediate) {
        w.controller.onAppResumed();
        await tester.pump();
        await tester.pump();
      } else {
        await tester.pump(_shortDelays[0]);
        await tester.pump();
      }
      w.expectCounts(1, 'while try 1 is in flight');
      final FakeTransport t = w.connector.acceptLatest();
      await tester.pump();
      await tester.pump();
      expect(
        t.sentRaw,
        isNotEmpty,
        reason: '${w.scenario}: fixture, the attempt must send resume',
      );
      t.pushText(
        _frame(type: 'room', re: _idOf(t.sentRaw.last), data: _roomJson()),
      );
      await tester.pump();
      await tester.pump();
      expect(
        w.controller.phase,
        RoomPhase.connected,
        reason: '${w.scenario}: fixture, the resume must land connected',
      );
      expect(
        w.controller.reconnectTryNumber,
        0,
        reason: '${w.scenario}: number must be 0 after success',
      );
      expect(
        w.controller.reconnectTryTotal,
        0,
        reason: '${w.scenario}: total must be 0 after success',
      );
      w.controller.dispose();
      await tester.pump();
    }
  });

  testWidgets('c758 counter: leaving cancels the sequence, both go to 0', (
    tester,
  ) async {
    final _Walk w = _Walk(
      delays: _shortDelays,
      budget: Duration.zero,
      immediate: false,
      label: '-cancel',
    );
    await w.connectAndDrop(tester);
    w.expectCounts(1, 'while the first timer is pending');
    unawaited(w.controller.leave());
    await tester.pump();
    await tester.pump();
    expect(
      w.controller.reconnectTryNumber,
      0,
      reason: '${w.scenario}: number must be 0 after leave()',
    );
    expect(
      w.controller.reconnectTryTotal,
      0,
      reason: '${w.scenario}: total must be 0 after leave()',
    );
    await tester.pump(const Duration(seconds: 10));
    w.controller.dispose();
  });

  testWidgets('c758 counter: a manual reconnect cancels the automatic '
      'sequence, both go to 0', (tester) async {
    final _Walk w = _Walk(
      delays: _shortDelays,
      budget: Duration.zero,
      immediate: false,
      label: '-manual',
    );
    await w.connectAndDrop(tester);
    w.expectCounts(1, 'while the first timer is pending');
    unawaited(w.controller.reconnect());
    await tester.pump();
    await tester.pump();
    expect(
      w.controller.reconnectTryNumber,
      0,
      reason: '${w.scenario}: number must be 0 after a manual reconnect()',
    );
    expect(
      w.controller.reconnectTryTotal,
      0,
      reason: '${w.scenario}: total must be 0 after a manual reconnect()',
    );
    // Settle the parked attempt so no request timer is left.
    if (w.connector.parked.isNotEmpty) {
      w.connector.failLatest();
    }
    await tester.pump(const Duration(seconds: 30));
    w.controller.dispose();
  });

  testWidgets('c758 counter: an empty ladder never starts a sequence, '
      'autoReconnectAttempt keeps its old meaning', (tester) async {
    final _Walk w = _Walk(
      delays: const <Duration>[],
      budget: Duration.zero,
      immediate: false,
      label: '-empty',
    );
    await w.connectAndDrop(tester);
    expect(w.controller.reconnectTryNumber, 0, reason: w.scenario);
    expect(w.controller.reconnectTryTotal, 0, reason: w.scenario);
    expect(w.controller.autoReconnectAttempt, 0, reason: w.scenario);
    w.controller.dispose();
  });

  testWidgets('c758 counter: autoReconnectAttempt still counts scheduled '
      'timers (unchanged), one behind the try on the immediate path', (
    tester,
  ) async {
    final _Walk w = _Walk(
      delays: _shortDelays,
      budget: Duration.zero,
      immediate: false,
      label: '-attempt-unchanged',
    );
    await w.connectAndDrop(tester);
    expect(
      w.controller.autoReconnectAttempt,
      1,
      reason: '${w.scenario}: one timer scheduled, autoReconnectAttempt 1',
    );
    w.controller.onAppResumed();
    await tester.pump();
    await tester.pump();
    expect(
      w.controller.autoReconnectAttempt,
      0,
      reason:
          '${w.scenario}: on the immediate try nothing is scheduled yet, '
          'autoReconnectAttempt must stay 0 (its semantics are unchanged)',
    );
    expect(w.controller.reconnectTryNumber, 1, reason: w.scenario);
    w.controller.dispose();
  });
}

// =============================================================================
// Part 4: l10n key and the three surfaces
// =============================================================================

/// How the locale renders digits, read from the existing key so the new key
/// is held to the same rule.
String _digits(AppLocalizations loc, int n) {
  final String sample = loc.lobbyReconnectAttempt(1);
  final bool arabicIndic = sample.contains('١');
  if (!arabicIndic) {
    return n.toString();
  }
  return n
      .toString()
      .split('')
      .map((String d) => String.fromCharCode(0x0660 + int.parse(d)))
      .join();
}

String _expectedLine(AppLocalizations loc, int n, int total) {
  if (loc.localeName == 'ar') {
    return 'المحاولة ${_digits(loc, n)} من ${_digits(loc, total)}';
  }
  return 'Attempt $n of $total';
}

class _TryController extends RoomController {
  _TryController({
    required super.serverUrl,
    required super.connect,
    required super.autoReconnectDelays,
  });

  int? forcedNumber;
  int? forcedTotal;

  @override
  int get reconnectTryNumber => forcedNumber ?? super.reconnectTryNumber;

  @override
  int get reconnectTryTotal => forcedTotal ?? super.reconnectTryTotal;
}

String? _textOf(WidgetTester tester, Finder line) {
  final Widget w = tester.widget(line);
  if (w is Text) {
    return w.data;
  }
  final Finder t = find.descendant(of: line, matching: find.byType(Text));
  expect(t, findsOneWidget, reason: 'reconnect-try-line must carry one Text');
  return tester.widget<Text>(t).data;
}

void _l10nTests() {
  test('c758 reconnectAttemptOf renders "Attempt {n} of {total}" in en and '
      'the arabic string in ar, old key kept', () {
    final AppLocalizations en = lookupAppLocalizations(const Locale('en'));
    final AppLocalizations ar = lookupAppLocalizations(const Locale('ar'));
    expect(
      en.reconnectAttemptOf(3, 15),
      'Attempt 3 of 15',
      reason: 'scenario "l10n-en": reconnectAttemptOf(3, 15)',
    );
    expect(
      ar.reconnectAttemptOf(3, 15),
      _expectedLine(ar, 3, 15),
      reason:
          'scenario "l10n-ar": reconnectAttemptOf(3, 15) must read «المحاولة '
          '{n} من {total}» with the digits lobbyReconnectAttempt uses, got '
          '"${ar.reconnectAttemptOf(3, 15)}"',
    );
    expect(
      ar.reconnectAttemptOf(3, 15),
      contains('المحاولة'),
      reason: 'scenario "l10n-ar": the word is المحاولة',
    );
    expect(en.lobbyReconnectAttempt(2), 'Attempt 2', reason: 'old key kept');
  });
}

Future<RoomController> _connectedGame(
  WidgetTester tester,
  _Connector connector,
  FakeTransport transport,
  List<Duration> delays,
) async {
  final RoomController controller = RoomController(
    serverUrl: Uri.parse(_testUrl),
    connect: connector.call,
    autoReconnectDelays: delays,
  );
  final Future<void> future = controller.createRoom(name: 'Sam', players: 2);
  await tester.pump();
  await tester.pump();
  final String id = _idOf(transport.sentRaw.last);
  transport.pushText(
    _frame(
      type: 'seat_assigned',
      data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
    ),
  );
  transport.pushText(
    _frame(
      type: 'room',
      re: id,
      data: _roomJson(
        state: 'PLAYING',
        seats: <Map<String, Object?>>[
          _seatJson(0),
          _seatJson(1, name: 'Bob'),
        ],
        turn: <String, Object?>{
          'seat': 0,
          'phase': 'await_roll',
          'deadline_ms': 45000,
          'k': 0,
        },
      ),
    ),
  );
  await future;
  return controller;
}

void _surfaceTests() {
  const List<Duration> delays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];
  final int total = ladderOf(delays, Duration.zero).length;

  for (final String lang in <String>['en', 'ar']) {
    testWidgets('c758 game screen $lang: while reconnecting the line reads '
        'attempt 1 of $total, absent with no sequence', (tester) async {
      final String s =
          'scenario "game-try-line": locale $lang, delays $delays, '
          'expected total $total';
      final FakeTransport transport = FakeTransport();
      final _Connector connector = _Connector(transport);
      final RoomController controller = await _connectedGame(
        tester,
        connector,
        transport,
        delays,
      );
      await tester.pumpWidget(
        _harness(GameScreen(controller: controller), Locale(lang)),
      );
      await tester.pump();
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '$s: no line while connected and no sequence runs',
      );

      transport.endFromFarSide();
      await tester.pump();
      await tester.pump();
      expect(controller.autoReconnectPending, isTrue, reason: '$s: fixture');
      final AppLocalizations loc = AppLocalizations.of(
        tester.element(find.byType(GameScreen)),
      );
      expect(
        find.byKey(const Key('game-screen-reconnecting')),
        findsOneWidget,
        reason: '$s: fixture, the reconnecting line must be drawn',
      );
      expect(
        find.byKey(_tryLine),
        findsOneWidget,
        reason: '$s: reconnect-try-line must be drawn under Reconnecting',
      );
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 1, total),
        reason: '$s: wrong text on the game screen line',
      );
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        loc.reconnectAttemptOf(1, total),
        reason: '$s: the line must come from reconnectAttemptOf',
      );

      // Try 1 in flight (the screen still shows the connecting state).
      await tester.pump(delays[0]);
      await tester.pump();
      expect(controller.phase, RoomPhase.connecting, reason: '$s: fixture');
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 1, total),
        reason: '$s: the line must still read try 1 while it is in flight',
      );

      // Fail it: try 2 pending.
      connector.failLatest();
      await tester.pump();
      await tester.pump();
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 2, total),
        reason: '$s: after try 1 failed the line must read try 2',
      );

      // Fail try 2: the ladder is spent, the line goes away.
      await tester.pump(delays[1]);
      await tester.pump();
      connector.failLatest();
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '$s: the line must go once the sequence has given up',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('c758 lobby $lang: while reconnecting the line reads '
        'attempt 1 of $total and tracks the try, absent with no '
        'sequence', (tester) async {
      final String s =
          'scenario "lobby-try-line": locale $lang, delays $delays, '
          'expected total $total';
      final FakeTransport transport = FakeTransport();
      final _Connector connector = _Connector(transport);
      final RoomController controller = RoomController(
        serverUrl: Uri.parse(_testUrl),
        connect: connector.call,
        autoReconnectDelays: delays,
      );
      await tester.pumpWidget(
        _harness(
          LobbyScreen(
            controller: controller,
            action: LobbyAction.create,
            playerName: 'Sam',
            players: 2,
          ),
          Locale(lang),
        ),
      );
      await tester.pump();
      await tester.pump();
      transport.pushText(
        _frame(
          type: 'seat_assigned',
          data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
        ),
      );
      transport.pushText(
        _frame(
          type: 'room',
          re: _idOf(transport.sentRaw.last),
          data: _roomJson(),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(controller.phase, RoomPhase.connected, reason: '$s: fixture');
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '$s: no line while connected',
      );

      transport.endFromFarSide();
      await tester.pump();
      await tester.pump();
      expect(controller.autoReconnectPending, isTrue, reason: '$s: fixture');
      final AppLocalizations loc = AppLocalizations.of(
        tester.element(find.byType(LobbyScreen)),
      );
      expect(
        find.byKey(const Key('lobby-reconnecting')),
        findsOneWidget,
        reason: '$s: fixture, the reconnecting line must be drawn',
      );
      expect(
        find.byKey(_tryLine),
        findsOneWidget,
        reason: '$s: exactly one reconnect-try-line while try 1 is pending',
      );
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 1, total),
        reason: '$s: wrong text on the lobby line (pending)',
      );

      await tester.pump(delays[0]);
      await tester.pump();
      expect(controller.phase, RoomPhase.connecting, reason: '$s: fixture');
      if (find.byKey(const Key('lobby-reconnecting')).evaluate().isNotEmpty) {
        expect(
          find.byKey(_tryLine),
          findsOneWidget,
          reason: '$s: exactly one line while try 1 is in flight',
        );
        expect(
          _textOf(tester, find.byKey(_tryLine)),
          _expectedLine(loc, 1, total),
          reason: '$s: wrong text on the lobby line (in flight)',
        );
      }

      connector.failLatest();
      await tester.pump();
      await tester.pump();
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 2, total),
        reason: '$s: after try 1 failed the lobby line must read try 2',
      );

      await tester.pump(delays[1]);
      await tester.pump();
      connector.failLatest();
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '$s: the lobby line must go once the sequence has given up',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });

    testWidgets('c758 lobby $lang: no line when the ladder is empty (no '
        'sequence ever runs)', (tester) async {
      final String s = 'scenario "lobby-no-line": locale $lang, no delays';
      final FakeTransport transport = FakeTransport();
      final _Connector connector = _Connector(transport);
      final RoomController controller = RoomController(
        serverUrl: Uri.parse(_testUrl),
        connect: connector.call,
      );
      await tester.pumpWidget(
        _harness(
          LobbyScreen(
            controller: controller,
            action: LobbyAction.create,
            playerName: 'Sam',
            players: 2,
          ),
          Locale(lang),
        ),
      );
      await tester.pump();
      await tester.pump();
      transport.pushText(
        _frame(
          type: 'seat_assigned',
          data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
        ),
      );
      transport.pushText(
        _frame(
          type: 'room',
          re: _idOf(transport.sentRaw.last),
          data: _roomJson(),
        ),
      );
      await tester.pump();
      await tester.pump();
      transport.endFromFarSide();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('lobby-closed')), findsOneWidget, reason: s);
      expect(find.byKey(_tryLine), findsNothing, reason: s);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }
}

// --- the queue sheet ---------------------------------------------------------

class _QueueRig {
  _QueueRig(this.tester, {required this.lang, required this.force});

  final WidgetTester tester;
  final String lang;
  final bool force;
  final List<FakeTransport> transports = <FakeTransport>[];
  late final _TryController controller = _TryController(
    serverUrl: Uri.parse(_testUrl),
    autoReconnectDelays: const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
    ],
    connect: (Uri url) async {
      final FakeTransport t = FakeTransport();
      transports.add(t);
      return t;
    },
  );

  String get scenario =>
      'scenario "queue-try-line": locale $lang, '
      '${force ? 'getters forced to 1 of 16' : 'real getters'}';

  Future<void> run() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
        home: HomeScreen(
          onToggleLocale: () {},
          controllerFactory: () => controller,
          initialLinkReader: () => Future<Uri?>.value(),
          linkStream: () => const Stream<Uri>.empty(),
          appFloorFetcher: () async => null,
          appBuildReader: () => 603,
        ),
      ),
    );
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await enterName(tester, 'Sam');
    await tester.tap(find.byKey(joinGameButtonKey));
    await tester.pump();
    await pumpUntilAtRest(
      tester,
      find.byKey(joinRandomTileKey),
      what: 'join-random-tile. $scenario',
    );
    await tester.tap(find.byKey(joinRandomTileKey));
    await tester.pump();
    await pumpUntilFound(
      tester,
      find.byKey(const Key('queue-sheet')),
      what: 'queue-sheet. $scenario',
    );
    for (int i = 0; i < 60 && transports.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    for (int i = 0; i < 60 && transports.first.sentRaw.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      transports,
      isNotEmpty,
      reason: '$scenario: fixture, find_game needs a transport',
    );
    final FakeTransport t = transports.first;
    t.pushText(
      _frame(
        type: 'queued',
        re: _idOf(t.sentRaw.last),
        data: <String, Object?>{
          'ticket': 'tkt0123456789abcdefghij',
          'position': 1,
        },
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const Key('queue-reconnecting')),
      findsNothing,
      reason: '$scenario: fixture, no reconnecting row while the line is up',
    );
    expect(
      find.byKey(_tryLine),
      findsNothing,
      reason: '$scenario: no try line while the line is up',
    );

    if (force) {
      controller.forcedNumber = 1;
      controller.forcedTotal = 16;
    }
    t.endFromFarSide();
    await tester.pump();
    await tester.pump();
    expect(
      controller.queueReconnecting,
      isTrue,
      reason: '$scenario: fixture, a drop in the line must show reconnecting',
    );
    expect(
      find.byKey(const Key('queue-reconnecting')),
      findsOneWidget,
      reason: '$scenario: fixture, the reconnecting row must be drawn',
    );
  }

  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    try {
      controller.dispose();
    } on Object {
      // Home may already have retired it.
    }
    await tester.pump(const Duration(seconds: 1));
  }
}

void _queueTests() {
  for (final String lang in <String>['en', 'ar']) {
    testWidgets('c758 queue sheet $lang: the line reads the try whenever '
        'reconnectTryNumber is above 0', (tester) async {
      final _QueueRig rig = _QueueRig(tester, lang: lang, force: true);
      await rig.run();
      final AppLocalizations loc = AppLocalizations.of(
        tester.element(find.byType(HomeScreen)),
      );
      expect(
        find.byKey(_tryLine),
        findsOneWidget,
        reason:
            '${rig.scenario}: reconnect-try-line must be drawn in the queue '
            'sheet under the reconnecting row',
      );
      expect(
        _textOf(tester, find.byKey(_tryLine)),
        _expectedLine(loc, 1, 16),
        reason: '${rig.scenario}: wrong text on the queue sheet line',
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('queue-sheet')),
          matching: find.byKey(_tryLine),
        ),
        findsOneWidget,
        reason: '${rig.scenario}: the line must sit inside the queue sheet',
      );
      await rig.finish();
    });

    testWidgets('c758 queue sheet $lang: no line while reconnectTryNumber '
        'is 0 (real controller, the line is not an automatic resume)', (
      tester,
    ) async {
      final _QueueRig rig = _QueueRig(tester, lang: lang, force: false);
      await rig.run();
      expect(
        rig.controller.reconnectTryNumber,
        0,
        reason: '${rig.scenario}: no automatic sequence runs for the line',
      );
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '${rig.scenario}: the line must be absent when the number is 0',
      );
      await rig.finish();
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('c758 home below the update floor', _usesHomeBelowFloor);
  group('c758 home above the update floor', _usesHomeAboveFloor);
  group('c758 ALREADY_IN_ROOM in the lobby', _alreadyInRoomTests);
  group('c758 reconnect try counter on the controller', _counterTests);
  group('c758 reconnectAttemptOf', _l10nTests);
  group('c758 reconnect-try-line on game screen and lobby', _surfaceTests);
  group('c758 reconnect-try-line on the queue sheet', _queueTests);
}
