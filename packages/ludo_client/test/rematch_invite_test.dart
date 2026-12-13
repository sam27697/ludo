// Widget tests for A12: "Invite another friend" on the end card of a rematch
// lobby that has a free seat, reusing the lobby's existing share invite flow.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/fair_check.dart' show debugFairSourceOverride;
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_screen.dart' show kRoomLinkBase;
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://rematch-invite-test.invalid/ws';
const Key _inviteKey = Key('end-card-invite-button');

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'rematch-invite-srv-${_serverIdSeq.toString().padLeft(6, '0')}';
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

Map<String, Object?> _seatJson(int seat, {required String name}) =>
    <String, Object?>{
      'seat': seat,
      'name': name,
      'connected': true,
      'tokens': const <int>[-1, -1, -1, -1],
      'client_seed': null,
      'seed_origin': null,
    };

Map<String, Object?> _roomJson({
  String code = 'INV42K',
  String linkId = 'lnk-99',
  String state = 'PLAYING',
  int hostSeat = 0,
  int players = 4,
  required List<Map<String, Object?>> seats,
  Map<String, Object?>? rematch,
  int? winner,
  String? gameId = 'g-inv-1',
  int seq = 1,
}) => <String, Object?>{
  'code': code,
  'link_id': linkId,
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
  'game_id': gameId,
  'client_seeds': null,
  'seats': seats,
  'turn': null,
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

  Future<(RoomController, FakeTransport)> connect({
    required WidgetTester tester,
    required int players,
    required List<Map<String, Object?>> seats,
  }) async {
    final _Connector connector = _Connector();
    final FakeTransport transport = FakeTransport();
    connector.enqueue(transport);
    final RoomController controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    final Future<void> future = controller.createRoom(
      name: 'Sam',
      players: players,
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
        data: _roomJson(
          state: 'FINISHED',
          players: players,
          seats: seats,
          winner: 0,
          seq: 1,
        ),
      ),
    );
    await future;
    return (controller, transport);
  }

  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    testWidgets(
      '${locale.languageCode}: shows invite button in rematch lobby with a '
      'free seat, >= 48dp target, TalkBack label, and invokes lobby share text',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await tester.binding.setSurfaceSize(const Size(360, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final List<Map<String, Object?>> threeSeats = <Map<String, Object?>>[
          _seatJson(0, name: 'Sam'),
          _seatJson(1, name: 'Karim'),
          _seatJson(2, name: 'Lina'),
        ];
        final (RoomController controller, FakeTransport transport) =
            await connect(tester: tester, players: 4, seats: threeSeats);

        final List<String> shared = <String>[];
        await tester.pumpWidget(
          _harness(
            GameScreen(
              controller: controller,
              shareInviteText: (String text) async => shared.add(text),
            ),
            locale: locale,
            disableAnimations: true,
          ),
        );
        await tester.pump();

        // Plain FINISHED card (not yet in a rematch lobby): no invite button.
        expect(find.byKey(_inviteKey), findsNothing);

        // Open rematch lobby with 3 of 4 seats occupied -> free seat exists.
        transport.pushText(
          _frame(
            type: 'room',
            data: _roomJson(
              state: 'LOBBY',
              players: 4,
              seats: threeSeats,
              rematch: <String, Object?>{
                'by': 0,
                'ready': <int>[0],
              },
              seq: 2,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final Finder button = find.byKey(_inviteKey);
        expect(button, findsOneWidget);
        final Size size = tester.getSize(button);
        expect(size.height, greaterThanOrEqualTo(48.0));

        final AppLocalizations loc = AppLocalizations.of(
          tester.element(find.byType(GameScreen)),
        );
        final SemanticsNode node = tester.getSemantics(button);
        expect(node.label, contains(loc.endRematchInviteFriend));

        await tester.tap(button);
        await tester.pump();

        expect(shared, <String>[
          loc.lobbyShareText('${kRoomLinkBase}lnk-99', 'INV42K'),
        ]);
        await _unmount(tester, controller);
        semantics.dispose();
      },
    );
  }

  testWidgets('hides invite button when rematch lobby is full (no free seat)', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final List<Map<String, Object?>> twoSeats = <Map<String, Object?>>[
      _seatJson(0, name: 'Sam'),
      _seatJson(1, name: 'Karim'),
    ];
    final (RoomController controller, FakeTransport transport) = await connect(
      tester: tester,
      players: 2,
      seats: twoSeats,
    );

    await tester.pumpWidget(
      _harness(GameScreen(controller: controller), disableAnimations: true),
    );
    await tester.pump();

    transport.pushText(
      _frame(
        type: 'room',
        data: _roomJson(
          state: 'LOBBY',
          players: 2,
          seats: twoSeats,
          rematch: <String, Object?>{
            'by': 0,
            'ready': <int>[0],
          },
          seq: 2,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(_inviteKey), findsNothing);
    await _unmount(tester, controller);
  });
}

/// Unmounts the screen first so no screen timer outlives the test, then
/// releases the controller, inside the test body where flutter_test checks
/// for pending timers.
Future<void> _unmount(WidgetTester tester, RoomController controller) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 15));
  controller.dispose();
}
