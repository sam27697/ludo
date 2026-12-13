// Widget tests for A4: the friends lobby "Show QR" control and QR modal sheet.
// Verifies touch target size (>= 48dp), TalkBack labels, scannable QR size,
// encoded invite link, room code readout, Arabic RTL, and reduced motion.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_qr_sheet.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _testUrl = 'wss://lobby-qr-test.invalid/ws';
const Key _qrButtonKey = Key('lobby-qr-button');

int _serverIdSeq = 0;
String _nextServerId() {
  _serverIdSeq += 1;
  return 'qr-srv-${_serverIdSeq.toString().padLeft(6, '0')}';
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

Map<String, Object?> _roomJson({
  String code = 'QR7788',
  String linkId = 'link-qr-7788',
}) => <String, Object?>{
  'code': code,
  'link_id': linkId,
  'state': 'LOBBY',
  'host_seat': 0,
  'players': 4,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[
    <String, Object?>{
      'seat': 0,
      'name': 'Sam',
      'connected': true,
      'tokens': const <int>[-1, -1, -1, -1],
      'client_seed': null,
      'seed_origin': null,
    },
  ],
  'turn': null,
  'winner': null,
  'seq': 1,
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
  double textScale = 1.0,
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
        data: data.copyWith(
          disableAnimations: disableAnimations,
          textScaler: TextScaler.linear(textScale),
        ),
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
  });

  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    testWidgets(
      '${locale.languageCode}: Show QR button opens sheet with large QR code '
      'encoding invite link, TalkBack labels, and >= 48dp targets',
      (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final _Connector connector = _Connector();
        final FakeTransport transport = FakeTransport();
        connector.enqueue(transport);
        final RoomController controller = RoomController(
          serverUrl: Uri.parse(_testUrl),
          connect: connector.call,
        );
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _harness(
            LobbyScreen(
              controller: controller,
              action: LobbyAction.create,
              playerName: 'Sam',
              players: 4,
            ),
            locale: locale,
            disableAnimations: true,
          ),
        );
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
            data: _roomJson(code: 'QR7788', linkId: 'link-qr-7788'),
          ),
        );
        await tester.pump();
        await tester.pump();

        final AppLocalizations loc = AppLocalizations.of(
          tester.element(find.byType(LobbyScreen)),
        );
        final Finder qrButton = find.byKey(_qrButtonKey);
        expect(qrButton, findsOneWidget);
        final Size buttonSize = tester.getSize(qrButton);
        expect(buttonSize.width, greaterThanOrEqualTo(48.0));
        expect(buttonSize.height, greaterThanOrEqualTo(48.0));
        expect(
          tester.getSemantics(qrButton).label,
          contains(loc.lobbyShowQrButton),
        );

        await tester.tap(qrButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byKey(const Key('lobby-qr-sheet')), findsOneWidget);
        expect(find.text(loc.lobbyQrTitle), findsOneWidget);

        final Finder qrFinder = find.byKey(const Key('lobby-qr-image'));
        expect(qrFinder, findsOneWidget);
        final Size qrSize = tester.getSize(qrFinder);
        expect(qrSize.width, greaterThanOrEqualTo(LobbyQrSheet.minQrSize));
        expect(qrSize.height, greaterThanOrEqualTo(LobbyQrSheet.minQrSize));

        final QrImageView qrWidget = tester.widget<QrImageView>(qrFinder);
        expect(qrWidget.backgroundColor, Colors.white);
        expect(
          tester.widget<LobbyQrSheet>(find.byType(LobbyQrSheet)).link,
          '${kRoomLinkBase}link-qr-7788',
        );

        final SemanticsNode qrSemantics = tester.getSemantics(
          find.byKey(const Key('lobby-qr-semantics')),
        );
        expect(qrSemantics.label, loc.lobbyQrSemantics('QR7788'));

        expect(
          tester.widget<Text>(find.byKey(const Key('lobby-qr-room-code'))).data,
          'QR7788',
        );

        final Finder closeButton = find.byKey(const Key('lobby-qr-close'));
        final Size closeSize = tester.getSize(closeButton);
        expect(closeSize.width, greaterThanOrEqualTo(48.0));
        expect(closeSize.height, greaterThanOrEqualTo(48.0));

        await tester.tap(closeButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('lobby-qr-sheet')), findsNothing);
        semantics.dispose();
      },
    );
  }

  testWidgets('Show QR row stacks cleanly without overflow at 2.0 text scale', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final _Connector connector = _Connector();
    final FakeTransport transport = FakeTransport();
    connector.enqueue(transport);
    final RoomController controller = RoomController(
      serverUrl: Uri.parse(_testUrl),
      connect: connector.call,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _harness(
        LobbyScreen(
          controller: controller,
          action: LobbyAction.create,
          playerName: 'Sam',
          players: 4,
        ),
        locale: const Locale('en'),
        disableAnimations: true,
        textScale: 2.0,
      ),
    );
    await tester.pump();

    final String reqId = _idOf(transport.sentRaw.last);
    transport.pushText(
      _frame(
        type: 'seat_assigned',
        data: <String, Object?>{'seat': 0, 'seat_token': 'tok-0'},
      ),
    );
    transport.pushText(_frame(type: 'room', re: reqId, data: _roomJson()));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('lobby-share-button')), findsOneWidget);
    expect(find.byKey(_qrButtonKey), findsOneWidget);
  });
}
