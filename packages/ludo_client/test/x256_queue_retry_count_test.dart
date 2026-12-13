// X256: the queue sheet's reconnecting row counts the line's own tries.
//
// The row is driven by the find_game retry timer, which is a different
// sequence from the automatic resume that reconnectTryNumber counts (that
// one needs a held room, and the line holds none). The line's tries are
// RoomController.queueTryNumber of queueTryTotal, and the sheet draws them
// under ValueKey('reconnect-try-line') as the lobby and the game screen draw
// theirs.
//
// Everything here runs on the real controller: a real drop in the line, real
// retry timers on the fake clock, real failed find_game requests.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

const Key _tryLine = ValueKey<String>('reconnect-try-line');
const Key _row = Key('queue-reconnecting');
const List<Duration> _delays = <Duration>[
  Duration(seconds: 1),
  Duration(seconds: 2),
];

int _serverSeq = 0;
String _queued(String sent) {
  _serverSeq += 1;
  final Map<String, Object?> request = jsonDecode(sent) as Map<String, Object?>;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': 'queued',
    'id': 'x256-srv-${_serverSeq.toString().padLeft(6, '0')}',
    're': request['id'],
    'd': <String, Object?>{'ticket': 'tkt0123456789abcdefghij', 'position': 1},
  });
}

class _Rig {
  _Rig(this.tester, this.lang);

  final WidgetTester tester;
  final String lang;
  final List<FakeTransport> transports = <FakeTransport>[];
  late final RoomController controller = RoomController(
    serverUrl: Uri.parse('wss://x256-test.invalid/ws'),
    autoReconnectDelays: _delays,
    connect: (Uri url) async {
      final FakeTransport t = FakeTransport();
      transports.add(t);
      return t;
    },
  );

  String get scenario => 'scenario "x256-queue-tries": locale $lang';

  AppLocalizations get loc =>
      AppLocalizations.of(tester.element(find.byType(HomeScreen)));

  String? get line => tester.widget<Text>(find.byKey(_tryLine)).data;

  /// Home, name, Join a game, the random tile, then the server's `queued`.
  Future<void> enterLine() async {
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
    await findGameSent(1);
    transports.first.pushText(_queued(transports.first.sentRaw.last));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(_row), findsNothing, reason: '$scenario: fixture');
  }

  /// Pumps, without moving the clock past a retry delay, until transport
  /// number [count] exists and has carried its find_game.
  Future<void> findGameSent(int count) async {
    for (int i = 0; i < 40; i++) {
      if (transports.length >= count && transports.last.sentRaw.isNotEmpty) {
        return;
      }
      await tester.pump(const Duration(milliseconds: 10));
    }
    fail('$scenario: fixture, find_game number $count was never sent');
  }

  Future<void> dropLatest() async {
    transports.last.endFromFarSide();
    await tester.pump();
    await tester.pump();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final String lang in <String>['en', 'ar']) {
    testWidgets('x256 queue sheet $lang: the line counts the find_game '
        'retries through two failed tries', (tester) async {
      final _Rig rig = _Rig(tester, lang);
      await rig.enterLine();
      expect(rig.controller.queueTryNumber, 0, reason: rig.scenario);
      expect(rig.controller.queueTryTotal, 0, reason: rig.scenario);
      expect(find.byKey(_tryLine), findsNothing, reason: rig.scenario);

      // The line's socket drops: try 1 of 2 waits on its timer.
      await rig.dropLatest();
      expect(find.byKey(_row), findsOneWidget, reason: rig.scenario);
      expect(rig.controller.queueTryNumber, 1, reason: rig.scenario);
      expect(rig.controller.queueTryTotal, 2, reason: rig.scenario);
      expect(
        find.descendant(
          of: find.byKey(const Key('queue-sheet')),
          matching: find.byKey(_tryLine),
        ),
        findsOneWidget,
        reason: '${rig.scenario}: the line must sit in the sheet at try 1',
      );
      expect(
        rig.line,
        rig.loc.reconnectAttemptOf(1, 2),
        reason: '${rig.scenario}: wrong text while try 1 is pending',
      );
      // The automatic resume is a different sequence and is not running.
      expect(rig.controller.reconnectTryNumber, 0, reason: rig.scenario);

      // Try 1 runs and fails: its socket ends before find_game is answered.
      await tester.pump(_delays[0]);
      await rig.findGameSent(2);
      await rig.dropLatest();
      expect(rig.controller.queueTryNumber, 2, reason: rig.scenario);
      expect(
        rig.line,
        rig.loc.reconnectAttemptOf(2, 2),
        reason: '${rig.scenario}: after try 1 failed the line must read 2',
      );

      // Try 2 runs and fails: the ladder is used up and the line is over.
      await tester.pump(_delays[1]);
      await rig.findGameSent(3);
      await rig.dropLatest();
      expect(rig.controller.inQueue, isFalse, reason: rig.scenario);
      expect(rig.controller.queueTryNumber, 0, reason: rig.scenario);
      expect(rig.controller.queueTryTotal, 0, reason: rig.scenario);
      // Home closes the window with a notice; its exit takes a few frames.
      for (
        int i = 0;
        i < 20 && find.byKey(_tryLine).evaluate().isNotEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.byKey(_tryLine),
        findsNothing,
        reason: '${rig.scenario}: the line must go once the line has failed',
      );
      await rig.finish();
    });

    testWidgets('x256 queue sheet $lang: a try that gets the place back '
        'clears the line and the next drop starts at 1', (tester) async {
      final _Rig rig = _Rig(tester, lang);
      await rig.enterLine();
      await rig.dropLatest();
      await tester.pump(_delays[0]);
      await rig.findGameSent(2);
      await rig.dropLatest();
      expect(rig.line, rig.loc.reconnectAttemptOf(2, 2), reason: rig.scenario);

      await tester.pump(_delays[1]);
      await rig.findGameSent(3);
      rig.transports.last.pushText(_queued(rig.transports.last.sentRaw.last));
      await tester.pump();
      await tester.pump();
      expect(rig.controller.queueTryNumber, 0, reason: rig.scenario);
      expect(find.byKey(_row), findsNothing, reason: rig.scenario);
      expect(find.byKey(_tryLine), findsNothing, reason: rig.scenario);

      await rig.dropLatest();
      expect(
        rig.line,
        rig.loc.reconnectAttemptOf(1, 2),
        reason: '${rig.scenario}: a fresh drop must count from 1 again',
      );
      await rig.finish();
    });
  }
}
