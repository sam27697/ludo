// Unit and widget tests for A2: the Sahra rematch series scoreboard.
// Covers in-memory win tracking, sole-leader shape marking (not colour alone),
// tie handling, group break-up resets, reduced motion, TalkBack labels, and
// Arabic RTL layout across EndCard, GameScreen, and LobbyScreen.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/fair_check.dart' show debugFairSourceOverride;
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/rematch_series.dart';
import 'package:ludo_client/src/series_score_strip.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://series-test.invalid/ws';

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'series-srv-${_serverIdSeq.toString().padLeft(6, '0')}';
}

String _frame({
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

String _idOf(String sentText) =>
    (jsonDecode(sentText) as Map<String, Object?>)['id']! as String;

Map<String, Object?> _seatJson(
  int seat, {
  required String name,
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

Map<String, Object?> _roomJson({
  String code = 'SAHRA2',
  String state = 'PLAYING',
  int hostSeat = 0,
  int players = 2,
  List<Map<String, Object?>>? seats,
  Map<String, Object?>? turn,
  Map<String, Object?>? rematch,
  int? winner,
  String? gameId,
  int chainIndex = 0,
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
  'chain_index': chainIndex,
  'game_id': gameId,
  'client_seeds': null,
  'seats':
      seats ??
      <Map<String, Object?>>[
        _seatJson(0, name: 'Sam'),
        _seatJson(1, name: 'Karim'),
      ],
  'turn': turn,
  'rematch': rematch,
  'winner': winner,
  'seq': seq,
};

class _Connector {
  final List<FakeTransport> _queue = <FakeTransport>[];
  void enqueue(FakeTransport transport) => _queue.add(transport);
  Future<WireTransport> call(Uri url) async => _queue.removeAt(0);
}

Widget _harness(
  Widget child, {
  Locale locale = const Locale('en'),
  bool disableAnimations = false,
}) {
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
        data: data.copyWith(disableAnimations: disableAnimations),
        child: child!,
      );
    },
    home: child,
  );
}

RoomSnapshot _finishedSnapshot({
  String code = 'SAHRA2',
  required String gameId,
  required int winner,
  List<SeatState>? seats,
  int seq = 10,
}) {
  return RoomSnapshot(
    code: code,
    state: RoomState.finished,
    hostSeat: 0,
    players: 2,
    rules: const RulesConfig(),
    chainCommit: 'a' * 64,
    chainIndex: 0,
    gameId: gameId,
    clientSeeds: '0:a|1:b',
    seats:
        seats ??
        const <SeatState>[
          SeatState(
            seat: 0,
            name: 'Sam',
            connected: true,
            tokens: <int>[57, 57, 57, 57],
            clientSeed: null,
            seedOrigin: null,
          ),
          SeatState(
            seat: 1,
            name: 'Karim',
            connected: true,
            tokens: <int>[10, 20, -1, -1],
            clientSeed: null,
            seedOrigin: null,
          ),
        ],
    turn: const TurnState(
      seat: 0,
      phase: TurnPhase.finished,
      deadlineMs: 0,
      k: 5,
    ),
    winner: winner,
    seq: seq,
  );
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
    debugFairSourceOverride = (String _, String _) => null;
    addTearDown(() => debugFairSourceOverride = null);
  });

  group('RematchSeries unit logic', () {
    test('counts wins, deduplicates same gameId, and marks sole leader', () {
      final RematchSeries series = RematchSeries();
      final RoomSnapshot g1 = _finishedSnapshot(gameId: 'g1', winner: 0);
      series.recordFinished(g1);
      // Recording the same finished game again (resync/reconnect) is a no-op.
      series.recordFinished(g1);

      expect(series.gamesPlayed, 1);
      List<SeriesStanding> standings = series.standingsFor(
        seats: g1.seats,
        displayNames: const <int, String>{0: 'Sam', 1: 'Karim'},
        mySeat: 0,
      );
      expect(standings.length, 2);
      expect(standings[0].wins, 1);
      expect(standings[0].isLeader, isTrue);
      expect(standings[1].wins, 0);
      expect(standings[1].isLeader, isFalse);

      // Game 2: Karim wins -> 1-1 tie, no sole leader.
      final RoomSnapshot g2 = _finishedSnapshot(gameId: 'g2', winner: 1);
      series.recordFinished(g2);
      expect(series.gamesPlayed, 2);
      standings = series.standingsFor(
        seats: g2.seats,
        displayNames: const <int, String>{0: 'Sam', 1: 'Karim'},
        mySeat: 0,
      );
      expect(standings[0].wins, 1);
      expect(standings[0].isLeader, isFalse);
      expect(standings[1].wins, 1);
      expect(standings[1].isLeader, isFalse);

      // Game 3: Karim wins again -> 2-1, Karim leads.
      final RoomSnapshot g3 = _finishedSnapshot(gameId: 'g3', winner: 1);
      series.recordFinished(g3);
      expect(series.gamesPlayed, 3);
      standings = series.standingsFor(
        seats: g3.seats,
        displayNames: const <int, String>{0: 'Sam', 1: 'Karim'},
        mySeat: 0,
      );
      expect(standings[0].wins, 1);
      expect(standings[0].isLeader, isFalse);
      expect(standings[1].wins, 2);
      expect(standings[1].isLeader, isTrue);
    });

    test(
      'resets when room changes, group breaks up, or non-rematch lobby opens',
      () {
        final RematchSeries series = RematchSeries();
        final RoomSnapshot g1 = _finishedSnapshot(gameId: 'g1', winner: 0);
        series.recordFinished(g1);
        expect(series.gamesPlayed, 1);

        // New opponent replaces Karim -> group broke up -> resets before recording.
        final RoomSnapshot otherGroup = _finishedSnapshot(
          gameId: 'g2',
          winner: 1,
          seats: const <SeatState>[
            SeatState(
              seat: 0,
              name: 'Sam',
              connected: true,
              tokens: <int>[1, -1, -1, -1],
              clientSeed: null,
              seedOrigin: null,
            ),
            SeatState(
              seat: 1,
              name: 'Nour',
              connected: true,
              tokens: <int>[57, 57, 57, 57],
              clientSeed: null,
              seedOrigin: null,
            ),
          ],
        );
        series.recordFinished(otherGroup);
        expect(series.gamesPlayed, 1);
        final List<SeriesStanding> standings = series.standingsFor(
          seats: otherGroup.seats,
          displayNames: const <int, String>{0: 'Sam', 1: 'Nour'},
          mySeat: 0,
        );
        expect(standings[0].wins, 0);
        expect(standings[1].wins, 1);
        expect(standings[1].isLeader, isTrue);

        // Non-rematch lobby resets the series.
        series.syncLobby(
          RoomSnapshot(
            code: 'SAHRA2',
            state: RoomState.lobby,
            hostSeat: 0,
            players: 2,
            rules: const RulesConfig(),
            chainCommit: 'a' * 64,
            chainIndex: 0,
            gameId: null,
            clientSeeds: null,
            seats: otherGroup.seats,
            turn: null,
            winner: null,
            rematch: null,
            seq: 11,
          ),
        );
        expect(series.isEmpty, isTrue);
      },
    );
  });

  group('RematchSeries seat moves and shared names', () {
    SeatState seat(int n, String name) => SeatState(
      seat: n,
      name: name,
      connected: true,
      tokens: const <int>[-1, -1, -1, -1],
      clientSeed: null,
      seedOrigin: null,
    );

    test('wins follow a player the rematch start moved to another seat', () {
      final RematchSeries series = RematchSeries();
      // Three players; Nour in seat 2 wins game 1.
      series.recordFinished(
        _finishedSnapshot(
          gameId: 'g1',
          winner: 2,
          seats: <SeatState>[seat(0, 'Sam'), seat(1, 'Karim'), seat(2, 'Nour')],
        ),
      );
      // Karim sat out the rematch; the start re-seated Nour onto seat 1.
      series.recordFinished(
        _finishedSnapshot(
          gameId: 'g2',
          winner: 0,
          seats: <SeatState>[seat(0, 'Sam'), seat(1, 'Nour')],
        ),
      );
      expect(series.gamesPlayed, 2);
      final List<SeriesStanding> standings = series.standingsFor(
        seats: <SeatState>[seat(0, 'Sam'), seat(1, 'Nour')],
        displayNames: const <int, String>{0: 'Sam', 1: 'Nour'},
      );
      expect(standings[0].wins, 1);
      expect(standings[1].wins, 1);
    });

    test('two players with the same name keep the series going', () {
      final RematchSeries series = RematchSeries();
      final List<SeatState> seats = <SeatState>[
        seat(0, 'Player'),
        seat(1, 'Player'),
      ];
      series.recordFinished(
        _finishedSnapshot(gameId: 'g1', winner: 0, seats: seats),
      );
      series.recordFinished(
        _finishedSnapshot(gameId: 'g2', winner: 0, seats: seats),
      );
      expect(series.gamesPlayed, 2);
      final List<SeriesStanding> standings = series.standingsFor(
        seats: seats,
        displayNames: const <int, String>{0: 'Player', 1: 'Player'},
      );
      expect(standings[0].wins, 2);
      expect(standings[1].wins, 0);
    });
  });

  group('SeriesScoreStrip widget and accessibility', () {
    for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
      testWidgets(
        '${locale.languageCode}: leader wears trophy shape and TalkBack label, '
        'works under reduced motion with no pending ticker',
        (WidgetTester tester) async {
          final SemanticsHandle semantics = tester.ensureSemantics();
          await tester.binding.setSurfaceSize(const Size(360, 640));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            _harness(
              const Scaffold(
                body: Padding(
                  padding: EdgeInsets.all(16),
                  child: SeriesScoreStrip(
                    gamesPlayed: 3,
                    standings: <SeriesStanding>[
                      SeriesStanding(
                        seat: 0,
                        name: 'Sam',
                        wins: 2,
                        isLeader: true,
                        isMine: true,
                      ),
                      SeriesStanding(
                        seat: 1,
                        name: 'Karim',
                        wins: 1,
                        isLeader: false,
                      ),
                    ],
                  ),
                ),
              ),
              locale: locale,
              disableAnimations: true,
            ),
          );
          await tester.pump();

          expect(SchedulerBinding.instance.transientCallbackCount, 0);
          expect(find.byKey(const Key('series-score-strip')), findsOneWidget);
          expect(
            find.byKey(const Key('series-score-leader-0')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('series-score-leader-1')), findsNothing);

          final AppLocalizations loc = AppLocalizations.of(
            tester.element(find.byType(SeriesScoreStrip)),
          );
          expect(find.text(loc.seriesScoreTitle(3)), findsOneWidget);

          final SemanticsNode leaderNode = tester.getSemantics(
            find.byKey(const Key('series-score-seat-0')),
          );
          expect(leaderNode.label, loc.seriesScoreLeaderEntry(loc.seatYou, 2));

          final SemanticsNode otherNode = tester.getSemantics(
            find.byKey(const Key('series-score-seat-1')),
          );
          expect(otherNode.label, loc.seriesScoreEntry('Karim', 1));
          semantics.dispose();
        },
      );
    }
  });

  group('GameScreen and LobbyScreen Sahra series integration', () {
    testWidgets(
      'end card shows running score across rematches and clears on leave',
      (WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final _Connector connector = _Connector();
        final FakeTransport transport = FakeTransport();
        connector.enqueue(transport);
        final RoomController controller = RoomController(
          serverUrl: Uri.parse(_testUrl),
          connect: connector.call,
        );
        addTearDown(controller.dispose);

        final Future<void> createFuture = controller.createRoom(
          name: 'Sam',
          players: 2,
        );
        await tester.runAsync<void>(() => pumpEventQueue());
        await tester.pump();
        final String reqId = _idOf(transport.sentRaw.last);
        transport.pushText(
          _frame(
            type: 'seat_assigned',
            data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
          ),
        );
        transport.pushText(
          _frame(
            type: 'room',
            re: reqId,
            data: _roomJson(state: 'PLAYING', gameId: 'game-1', seq: 1),
          ),
        );
        await createFuture;

        await tester.pumpWidget(
          _harness(GameScreen(controller: controller), disableAnimations: true),
        );
        await tester.pump();

        // Game 1 ends: Sam wins. Plain FINISHED card (no rematch yet) hides strip.
        transport.pushText(
          _frame(
            type: 'game_over',
            data: <String, Object?>{
              'winner': 0,
              'verify_url': 'https://provefair.app/v/game-1',
              'seq': 2,
            },
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('series-score-strip')), findsNothing);

        // Karim opens a rematch lobby -> series strip appears (1-0, Sam leads).
        transport.pushText(
          _frame(
            type: 'room',
            data: _roomJson(
              state: 'LOBBY',
              rematch: <String, Object?>{
                'by': 1,
                'ready': <int>[1],
              },
              seq: 3,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byKey(const Key('series-score-strip')), findsOneWidget);
        expect(find.byKey(const Key('series-score-leader-0')), findsOneWidget);
        expect(find.byKey(const Key('series-score-leader-1')), findsNothing);

        // Game 2 starts and ends with Karim winning -> 1-1 tie, no leader mark.
        transport.pushText(
          _frame(
            type: 'game_started',
            data: <String, Object?>{
              'turn': 0,
              'game_id': 'game-2',
              'client_seeds': '0:a|1:b',
              'seq': 4,
            },
          ),
        );
        await tester.pump();
        await tester.pump();
        transport.pushText(
          _frame(
            type: 'game_over',
            data: <String, Object?>{
              'winner': 1,
              'verify_url': 'https://provefair.app/v/game-2',
              'seq': 5,
            },
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byKey(const Key('series-score-strip')), findsOneWidget);
        expect(find.byKey(const Key('series-score-leader-0')), findsNothing);
        expect(find.byKey(const Key('series-score-leader-1')), findsNothing);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('series-score-wins-0')))
              .data,
          '1',
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('series-score-wins-1')))
              .data,
          '1',
        );

        // Leaving resets the series in memory.
        final Future<bool> leaveFuture = controller.leave();
        await tester.runAsync<void>(() => pumpEventQueue());
        transport.endFromFarSide();
        await leaveFuture;
        expect(controller.series.isEmpty, isTrue);
      },
    );
  });
}
