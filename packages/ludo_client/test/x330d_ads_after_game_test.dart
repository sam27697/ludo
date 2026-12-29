// Proof of docs/PROTOCOL.md section 55.5 on the client (X330d): one ad, at
// most, after the player leaves a room where a game was played to the end,
// within the limits of section 55.2, and never on the way into another room.
//
// The pacing rules are checked as pure functions; the home flow reuses the
// finished-game fixture of game_screen_new_room_button_test.dart (a create
// whose reply is a FINISHED room) with a fake ad service. Nothing touches the
// AdMob plugin or the network.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/ads/ad_pacer.dart';
import 'package:ludo_client/src/ads/ad_service.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/server_config.dart' show RoomControllerFactory;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

const String _testUrl = 'wss://example.test/ws';
const Key _newRoomKey = Key('game-screen-new-room-button');
const Key _appbarLeaveKey = Key('game-screen-appbar-leave');

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'new-room-id-${_serverIdSeq.toString().padLeft(6, '0')}';
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

String _idOf(String sentText) => _decode(sentText)['id']! as String;

String _typeOf(String sentText) => _decode(sentText)['t']! as String;

String _frame({
  required String type,
  String? re,
  Map<String, Object?> data = const <String, Object?>{},
  String? id,
}) => jsonEncode(<String, Object?>{
  'v': 1,
  't': type,
  'id': id ?? _nextServerId(),
  're': ?re,
  'd': data,
});

Map<String, Object?> _seatJson(
  int seat, {
  String name = '',
  bool connected = true,
  List<int> tokens = const <int>[-1, -1, -1, -1],
}) => <String, Object?>{
  'seat': seat,
  'name': name,
  'connected': connected,
  'tokens': tokens,
  'client_seed': null,
  'seed_origin': null,
};

Map<String, Object?> _turnJson({
  required int seat,
  required String phase,
  required int deadlineMs,
  required int k,
}) => <String, Object?>{
  'seat': seat,
  'phase': phase,
  'deadline_ms': deadlineMs,
  'k': k,
};

Map<String, Object?> _roomJson({
  String code = 'K7M2QP',
  String state = 'FINISHED',
  int hostSeat = 0,
  int players = 2,
  List<Map<String, Object?>>? seats,
  Map<String, Object?>? turn,
  int? winner = 0,
  int seq = 1,
}) => <String, Object?>{
  'code': code,
  'state': state,
  'host_seat': hostSeat,
  'players': players,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats':
      seats ??
      <Map<String, Object?>>[
        _seatJson(0, name: 'Sam'),
        _seatJson(1, name: 'Bob'),
      ],
  'turn': turn,
  'winner': winner,
  'seq': seq,
};

class _RecordingControllerFactory {
  final List<RoomController> controllers = <RoomController>[];
  final List<FakeTransport> transports = <FakeTransport>[];

  RoomController call() {
    final FakeTransport transport = FakeTransport();
    transports.add(transport);
    final RoomController created = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: (Uri url) async => transport,
    );
    controllers.add(created);
    return created;
  }
}

Widget _homeScreenApp(RoomControllerFactory controllerFactory) {
  return MaterialApp(
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: HomeScreen(
      onToggleLocale: () {},
      controllerFactory: controllerFactory,
    ),
  );
}

/// Order 701: a name first (X226); Create opens the sheet and the
/// friends-only tile creates the room.
Future<void> _createAndAwaitPushedRoute(WidgetTester tester) async {
  await enterName(tester, 'Player');
  await tapCreateRoom(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// RoomConnection's request timeout is ten seconds. Advance past it so a
/// leave_room or create_room that this test never answers does not leave a
/// pending timer for flutter_test to fail the tear-down over.
Future<void> _flushOutstandingRequestTimeout(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 11));
  await tester.pump();
}

List<String> _sentOfType(List<FakeTransport> transports, String type) {
  return <String>[
    for (final FakeTransport transport in transports)
      ...transport.sentRaw.where((String raw) => _typeOf(raw) == type),
  ];
}

List<String> _allTypes(List<FakeTransport> transports) {
  return <String>[
    for (final FakeTransport transport in transports)
      ...transport.sentRaw.map(_typeOf),
  ];
}

Future<void> _answerOpenLeaveRooms(
  WidgetTester tester,
  List<FakeTransport> transports,
) async {
  for (final FakeTransport transport in transports) {
    if (transport.isClosed) {
      continue;
    }
    for (final String raw in transport.sentRaw) {
      if (_typeOf(raw) != 'leave_room') {
        continue;
      }
      transport.pushText(
        _frame(
          type: 'player_left',
          re: _idOf(raw),
          data: <String, Object?>{'seat': 0, 'seq': 99},
        ),
      );
    }
  }
  await tester.pump();
}

/// Create from HomeScreen and land on a finished GameScreen, using the
/// server's finished snapshot as the create_room reply so RoomRoute latches
/// without a protocol rematch.
Future<_RecordingControllerFactory> _reachFinishedGameFromHome(
  WidgetTester tester,
) async {
  final _RecordingControllerFactory factory = _RecordingControllerFactory();
  await tester.pumpWidget(_homeScreenApp(factory.call));
  await tester.pumpAndSettle();

  await _createAndAwaitPushedRoute(tester);

  expect(
    factory.controllers,
    hasLength(1),
    reason: 'fixture is broken: Create Room must build exactly one controller',
  );
  final FakeTransport transport = factory.transports.single;
  final List<String> createMessages = _sentOfType(
    factory.transports,
    'create_room',
  );
  expect(
    createMessages,
    hasLength(1),
    reason:
        'fixture is broken: expected exactly one create_room after tapping '
        'Create Room; sent ${_allTypes(factory.transports)}',
  );

  transport.pushText(
    _frame(
      type: 'seat_assigned',
      data: <String, Object?>{'seat': 0, 'seat_token': 'tok-home-0'},
    ),
  );
  transport.pushText(
    _frame(
      type: 'room',
      re: _idOf(createMessages.single),
      data: _roomJson(
        turn: _turnJson(seat: 0, phase: 'finished', deadlineMs: 0, k: 5),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();

  expect(
    factory.controllers.single.room!.state,
    RoomState.finished,
    reason: 'fixture is broken: the room reply must be RoomState.finished',
  );
  expect(
    find.byType(GameScreen),
    findsOneWidget,
    reason:
        'fixture is broken: a finished room must latch RoomRoute onto '
        'GameScreen',
  );
  return factory;
}

const AdLimits _limits = AdLimits(
  graceGames: 2,
  everyGames: 3,
  gapSeconds: 300,
  daily: 6,
);

const AppNotice _adsOn = AppNotice(
  maintenance: false,
  chat: true,
  matching: true,
  computer: true,
  ads: _limits,
);

class _FakeAds implements AdService {
  final ValueNotifier<bool> choices = ValueNotifier<bool>(false);
  int preloads = 0;
  int shows = 0;

  @override
  bool get ready => true;

  @override
  ValueListenable<bool> get privacyChoicesNeeded => choices;

  @override
  Future<void> prepare() async {}

  @override
  Future<void> showPrivacyChoices() async {}

  @override
  void preloadInterstitial() {
    preloads += 1;
  }

  @override
  Future<bool> showInterstitial() async {
    shows += 1;
    return true;
  }
}

final DateTime _noon = DateTime(2026, 12, 29, 12);

void _disposeAll(_RecordingControllerFactory factory) {
  for (final RoomController controller in factory.controllers) {
    try {
      controller.dispose();
    } catch (_) {
      // already disposed
    }
  }
}

void main() {
  group('pacing', () {
    test('no ad within the grace games', () {
      expect(
        adDue(
          _limits,
          const AdCounts(finishedGames: 2, gamesSinceAd: 2),
          _noon,
        ),
        isFalse,
      );
      expect(
        adDue(
          _limits,
          const AdCounts(finishedGames: 3, gamesSinceAd: 3),
          _noon,
        ),
        isTrue,
      );
    });

    test('at most one ad per every_games finished games', () {
      expect(
        adDue(
          _limits,
          const AdCounts(finishedGames: 9, gamesSinceAd: 2),
          _noon,
        ),
        isFalse,
      );
    });

    test('gap_seconds must pass since the last ad', () {
      final int last = _noon
          .subtract(const Duration(seconds: 299))
          .millisecondsSinceEpoch;
      final AdCounts recent = AdCounts(
        finishedGames: 9,
        gamesSinceAd: 3,
        lastAdAtMs: last,
      );
      expect(adDue(_limits, recent, _noon), isFalse);
      expect(
        adDue(_limits, recent, _noon.add(const Duration(seconds: 1))),
        isTrue,
      );
    });

    test('daily caps the ads of one local day and resets the next', () {
      final AdCounts full = AdCounts(
        finishedGames: 40,
        gamesSinceAd: 3,
        day: adDayOf(_noon),
        adsToday: 6,
      );
      expect(adDue(_limits, full, _noon), isFalse);
      expect(adDue(_limits, full, _noon.add(const Duration(days: 1))), isTrue);
    });

    test('counting a game and an ad', () {
      AdCounts counts = const AdCounts();
      for (int i = 0; i < 3; i++) {
        counts = afterFinishedGame(counts);
      }
      expect(counts.finishedGames, 3);
      expect(counts.gamesSinceAd, 3);
      counts = afterAdShown(counts, _noon);
      expect(counts.gamesSinceAd, 0);
      expect(counts.lastAdAtMs, _noon.millisecondsSinceEpoch);
      expect(counts.day, adDayOf(_noon));
      expect(counts.adsToday, 1);
      expect(afterAdShown(counts, _noon).adsToday, 2);
      expect(
        afterAdShown(counts, _noon.add(const Duration(days: 1))).adsToday,
        1,
      );
    });

    test('counts survive a store and a load', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      expect(await AdPacer.load(), const AdCounts());
      final AdCounts counts = afterAdShown(
        afterFinishedGame(const AdCounts()),
        _noon,
      );
      await AdPacer.store(counts);
      expect(await AdPacer.load(), counts);
    });
  });

  group('home', () {
    late _FakeAds fake;

    setUp(() {
      fake = _FakeAds();
      adService = fake;
      currentAppNotice.value = _adsOn;
      appNoticeFetcherOverride = () async => _adsOn;
      appFloorFetcherOverride = () async => 0;
    });

    tearDown(() {
      adService = NoAdService();
      currentAppNotice.value = AppNotice.defaults;
      appNoticeFetcherOverride = null;
      appFloorFetcherOverride = null;
    });

    testWidgets('leaving a finished game past the limits shows one ad and '
        'counts it', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ads_finished_games': 5,
        'ads_games_since_ad': 2,
      });
      final _RecordingControllerFactory factory =
          await _reachFinishedGameFromHome(tester);
      addTearDown(() => _disposeAll(factory));
      expect(fake.preloads, 1, reason: 'the ad loads while the end card is up');

      await tester.tap(find.byKey(_appbarLeaveKey));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(GameScreen), findsNothing);
      await _answerOpenLeaveRooms(tester, factory.transports);
      await tester.pump();
      await _flushOutstandingRequestTimeout(tester);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();

      expect(fake.shows, 1, reason: 'one ad after the walk home');
      final AdCounts counts = (await tester.runAsync(AdPacer.load))!;
      expect(counts.finishedGames, 6);
      expect(counts.gamesSinceAd, 0);
      expect(counts.adsToday, 1);
    });

    testWidgets('within the grace games no ad shows, but the game counts', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final _RecordingControllerFactory factory =
          await _reachFinishedGameFromHome(tester);
      addTearDown(() => _disposeAll(factory));

      await tester.tap(find.byKey(_appbarLeaveKey));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await _answerOpenLeaveRooms(tester, factory.transports);
      await tester.pump();
      await _flushOutstandingRequestTimeout(tester);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();

      expect(fake.shows, 0);
      final AdCounts counts = (await tester.runAsync(AdPacer.load))!;
      expect(counts.finishedGames, 1);
    });

    testWidgets('New table goes straight to the next room with no ad', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ads_finished_games': 5,
        'ads_games_since_ad': 5,
      });
      final _RecordingControllerFactory factory =
          await _reachFinishedGameFromHome(tester);
      addTearDown(() => _disposeAll(factory));

      await tester.ensureVisible(find.byKey(_newRoomKey));
      await tester.pump();
      await tester.tap(find.byKey(_newRoomKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _answerOpenLeaveRooms(tester, factory.transports);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _flushOutstandingRequestTimeout(tester);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();

      expect(fake.shows, 0, reason: 'no ad on the way into another room');
      expect(_sentOfType(factory.transports, 'create_room').length, 2);
    });

    testWidgets('ads switched off: nothing is loaded or shown', (tester) async {
      currentAppNotice.value = AppNotice.defaults;
      appNoticeFetcherOverride = () async => AppNotice.defaults;
      SharedPreferences.setMockInitialValues(<String, Object>{
        'ads_finished_games': 5,
        'ads_games_since_ad': 5,
      });
      final _RecordingControllerFactory factory =
          await _reachFinishedGameFromHome(tester);
      addTearDown(() => _disposeAll(factory));

      await tester.tap(find.byKey(_appbarLeaveKey));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      await _answerOpenLeaveRooms(tester, factory.transports);
      await tester.pump();
      await _flushOutstandingRequestTimeout(tester);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();

      expect(fake.preloads, 0);
      expect(fake.shows, 0);
    });
  });
}
