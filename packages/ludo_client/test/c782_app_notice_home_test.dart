// Proof of docs/PROTOCOL.md section 48 on the home screen and of the error
// words, written from order 782's pinned interface and wording table, not from
// home_screen.dart. `HomeScreen.appNoticeFetcher`, `currentAppNotice`, the
// banner and announcement keys and the three error strings do not exist until
// order 782's client half lands, so this file does not compile before then.
//
// Every case mounts HomeScreen alone in a 360 x 640 view with a fake notice
// fetcher, a floor fetcher answering 0 unless the case says otherwise, a
// controller factory over FakeTransport and a mock SharedPreferences store.
// Nothing touches the network.
//
// Rules kept:
//   - a case that says "builds no controller" is paired with a control that
//     builds one, so the absence is not vacuous;
//   - pumps after a tap are bounded, never pumpAndSettle once a route may be
//     pushed; a request left armed is flushed past the ten second timeout;
//   - currentAppNotice and the two fetcher overrides are reset around every
//     case.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsHandle, SemanticsNode;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/lobby_screen.dart' show lobbyErrorMessage;
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

const String _file = 'c782_app_notice_home_test.dart';

const Key _maintenanceKey = Key('home-maintenance-banner');
const Key _updateBannerKey = Key('home-update-banner');
const Key _announcementKey = Key('home-announcement');
const Key _announcementTextKey = Key('home-announcement-text');
const Key _announcementCloseKey = Key('home-announcement-close');

const String _dismissedKey = 'dismissed_announcement';
const String _testUrl = 'wss://c782-notice.invalid/ws';

const String _enTitle = 'Back in a few minutes';
const String _enBody =
    'We are updating the game. New games are paused; games already running '
    'play to the end.';
const String _arTitle = 'راجعين بعد كم دقيقة';
const String _arBody =
    'عم نحدّث اللعبة. ما في ألعاب جديدة هلّق، واللعبة اللي بلّشت بتكمل للآخر.';

const String _enMaintenance =
    'New games are paused for a few minutes. Try again soon.';
const String _arMaintenance = 'الألعاب الجديدة موقّفة كم دقيقة. جرّب بعد شوي.';
const String _enMatching =
    'Playing with new people is off for now. Invite a friend instead.';
const String _arMatching = 'اللعب مع ناس جداد مسكّر هلّق. اعزم صاحبك بدالها.';
const String _enComputer =
    'Playing the computer is off for now. Invite a friend instead.';
const String _arComputer = 'اللعب ضد الكمبيوتر مسكّر هلّق. اعزم صاحبك بدالها.';
const String _enClose = 'Close';
const String _arClose = 'سكّر';

const AppNotice _maintenanceOn = AppNotice(
  maintenance: true,
  chat: true,
  matching: true,
  computer: true,
);
const AppNotice _matchingOff = AppNotice(
  maintenance: false,
  chat: true,
  matching: false,
  computer: true,
);

AppNotice _withAnnouncement(String en, String ar, {int? until}) => AppNotice(
  maintenance: false,
  chat: true,
  matching: true,
  computer: true,
  announcement: AppNoticeAnnouncement(en: en, ar: ar, until: until),
);

/// Answers from [answers] in order, repeating the last, and counts calls.
class _FakeNotice {
  _FakeNotice(this.answers);

  final List<AppNotice?> answers;
  int calls = 0;

  Future<AppNotice?> call() async {
    final int index = calls < answers.length ? calls : answers.length - 1;
    calls += 1;
    return answers[index];
  }
}

/// A notice fetcher whose every answer is released by the test.
class _HeldNotice {
  final List<Completer<AppNotice?>> pending = <Completer<AppNotice?>>[];
  int get calls => pending.length;

  Future<AppNotice?> call() {
    final Completer<AppNotice?> c = Completer<AppNotice?>();
    pending.add(c);
    return c.future;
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

  void disposeAll() {
    for (final RoomController controller in controllers) {
      try {
        controller.dispose();
      } on Object {
        // Already retired by Home.
      }
    }
  }
}

String _scenario(String name, String lang, {int? floor, int? build}) =>
    'scenario "$name": locale $lang, floor $floor, build $build, view 360x640; '
    "rerun: cd packages/ludo_client && flutter test test/$_file --plain-name '$name'";

Future<Uri?> _noLink() => Future<Uri?>.value();
Stream<Uri> _noStream() => const Stream<Uri>.empty();

Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required Future<AppNotice?> Function() notice,
  required _CountingFactory factory,
  int floor = 0,
  int? build = 603,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: HomeScreen(
        onToggleLocale: () {},
        controllerFactory: factory.call,
        initialLinkReader: _noLink,
        linkStream: _noStream,
        appFloorFetcher: () async => floor,
        appBuildReader: () => build,
        appNoticeFetcher: notice,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

Future<void> _resumeApp(WidgetTester tester) async {
  for (final AppLifecycleState state in <AppLifecycleState>[
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  final Finder finder = find.byKey(key);
  expect(finder, findsOneWidget, reason: 'expected one $key on screen');
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _flushRequests(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 11));
  await tester.pump();
}

Future<void> _openJoinSheet(WidgetTester tester, String scenario) async {
  await enterName(tester, 'Sam');
  await _tapKey(tester, homeFriendsButtonKey);
  await pumpUntilAtRest(
    tester,
    find.byKey(joinSheetKey),
    what: 'join-sheet. $scenario',
  );
}

AppLocalizations _loc(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(Scaffold).first));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    currentAppNotice.value = AppNotice.defaults;
    appNoticeFetcherOverride = () async => AppNotice.defaults;
    appFloorFetcherOverride = () async => 0;
  });

  tearDown(() {
    currentAppNotice.value = AppNotice.defaults;
    appNoticeFetcherOverride = null;
    appFloorFetcherOverride = null;
  });

  group('maintenance banner', () {
    for (final (Locale locale, String title, String body)
        in <(Locale, String, String)>[
          (const Locale('en'), _enTitle, _enBody),
          (const Locale('ar'), _arTitle, _arBody),
        ]) {
      final String lang = locale.languageCode;
      testWidgets('maintenance on, $lang: banner with the pinned title and '
          'body, first on home', (tester) async {
        final String scenario = _scenario('banner-$lang', lang);
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: locale,
          notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
          factory: factory,
        );

        final Finder banner = find.byKey(_maintenanceKey);
        expect(
          banner,
          findsOneWidget,
          reason: '$scenario: expected the maintenance banner, found none',
        );
        expect(
          find.descendant(of: banner, matching: find.text(title)),
          findsOneWidget,
          reason: '$scenario: expected the title "$title" inside the banner',
        );
        expect(
          find.descendant(of: banner, matching: find.text(body)),
          findsOneWidget,
          reason: '$scenario: expected the body "$body" inside the banner',
        );
        expect(_loc(tester).noticeMaintenanceTitle, title, reason: scenario);
        expect(_loc(tester).noticeMaintenanceBody, body, reason: scenario);
        expect(
          tester.getTopLeft(banner).dy,
          lessThan(tester.getTopLeft(find.byKey(homeRandomButtonKey)).dy),
          reason: '$scenario: the banner must come before the play buttons',
        );
        expect(
          currentAppNotice.value,
          _maintenanceOn,
          reason: '$scenario: home must store the answer in currentAppNotice',
        );
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    testWidgets('no banner with defaults, and the control creates a room', (
      tester,
    ) async {
      final String scenario = _scenario('banner-control', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[AppNotice.defaults]).call,
        factory: factory,
      );
      expect(find.byKey(_maintenanceKey), findsNothing, reason: scenario);
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: Create must build one controller with defaults',
      );
      await _flushRequests(tester);
    });

    testWidgets('the banner is a live region carrying its text', (
      tester,
    ) async {
      final String scenario = _scenario('banner-live', 'en');
      final SemanticsHandle handle = tester.ensureSemantics();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
      );
      final List<String> live = <String>[];
      void walk(SemanticsNode node) {
        if (node.flagsCollection.isLiveRegion) live.add(node.label);
        node.visitChildren((SemanticsNode child) {
          walk(child);
          return true;
        });
      }

      walk(
        tester
            .binding
            .renderViews
            .first
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!,
      );
      expect(
        live.any((String l) => l.contains(_enTitle) || l.contains(_enBody)),
        isTrue,
        reason:
            '$scenario: expected a live region with the banner text, live '
            'nodes: $live',
      );
      handle.dispose();
    });

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('text scale 2.0 $lang: no overflow, banner inside the '
          'width', (tester) async {
        final String scenario = _scenario('banner-2x-$lang', lang);
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
          factory: factory,
          textScale: 2.0,
        );
        expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
        final Object? exception = tester.takeException();
        expect(exception, isNull, reason: '$scenario: layout threw $exception');
        final Rect rect = tester.getRect(find.byKey(_maintenanceKey));
        expect(
          rect.left >= 0 && rect.right <= 360,
          isTrue,
          reason: '$scenario: banner spills sideways, rect $rect',
        );
      });
    }

    testWidgets('arabic banner: its icon sits on the right of the title', (
      tester,
    ) async {
      final String scenario = _scenario('banner-mirror', 'ar');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('ar'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
      );
      final Finder icon = find.descendant(
        of: find.byKey(_maintenanceKey),
        matching: find.byType(Icon),
      );
      expect(
        icon,
        findsWidgets,
        reason: '$scenario: colour is never the only signal, need an icon',
      );
      final double iconX = tester.getCenter(icon.first).dx;
      final double titleX = tester
          .getCenter(
            find.descendant(
              of: find.byKey(_maintenanceKey),
              matching: find.text(_arTitle),
            ),
          )
          .dx;
      expect(
        iconX,
        greaterThan(titleX),
        reason: '$scenario: icon x $iconX must be right of title x $titleX',
      );
    });

    testWidgets('the banner goes when a later answer lifts maintenance', (
      tester,
    ) async {
      final String scenario = _scenario('banner-lifts', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[
        _maintenanceOn,
        AppNotice.defaults,
      ]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
      await _resumeApp(tester);
      expect(
        notice.calls,
        2,
        reason: '$scenario: expected a refetch on resume',
      );
      expect(
        find.byKey(_maintenanceKey),
        findsNothing,
        reason: '$scenario: banner must go once maintenance is off',
      );
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: Create must work at once after the lift',
      );
      await _flushRequests(tester);
    });
  });

  group('maintenance refuses new games and keeps joins', () {
    for (final String lang in <String>['en', 'ar']) {
      testWidgets('$lang: create taps open no room and build no controller', (
        tester,
      ) async {
        final String scenario = _scenario('create-refused-$lang', lang);
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
          factory: factory,
        );
        expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
        await enterName(tester, 'Sam');
        await _tapKey(tester, homeFriendsButtonKey);
        await pumpUntilAtRest(
          tester,
          find.byKey(friendsCreateTileKey),
          what: 'friends-create-tile. $scenario',
        );
        await _tapKey(tester, friendsCreateTileKey);
        expect(
          find.byKey(const Key('friends-create-why')),
          findsOneWidget,
          reason: '$scenario: the refused create tile must say why',
        );
        // If a create sheet did open, push through its tiles too: no tile may
        // start a room while maintenance is on.
        for (final Key tile in <Key>[createFriendsTileKey, createOpenTileKey]) {
          if (find.byKey(tile).evaluate().isNotEmpty) {
            await tester.tap(find.byKey(tile), warnIfMissed: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
          }
        }
        expect(
          factory.controllers,
          isEmpty,
          reason:
              '$scenario: Create built ${factory.controllers.length} '
              'controller(s) during maintenance, expected none',
        );
        expect(
          find.byKey(const Key('lobby-room-code')),
          findsNothing,
          reason: '$scenario: a lobby route was pushed during maintenance',
        );
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    testWidgets('home keeps the random button visible but inert', (
      tester,
    ) async {
      final String scenario = _scenario('random-refused', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
      );
      await enterName(tester, 'Sam');
      expect(
        find.byKey(homeRandomButtonKey),
        findsOneWidget,
        reason:
            '$scenario: during maintenance the random button stays, refused '
            '(the banner above says why), it is not removed',
      );
      await _tapKey(tester, homeRandomButtonKey);
      expect(
        factory.controllers,
        isEmpty,
        reason:
            '$scenario: the random button built ${factory.controllers.length} '
            'controller(s) during maintenance, expected none',
      );
      expect(
        find.byKey(const Key('queue-sheet')),
        findsNothing,
        reason: '$scenario: the waiting window opened during maintenance',
      );
      expect(tester.takeException(), isNull, reason: scenario);
    });

    testWidgets('control: with defaults the random button starts the line', (
      tester,
    ) async {
      final String scenario = _scenario('random-control', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[AppNotice.defaults]).call,
        factory: factory,
      );
      await enterName(tester, 'Sam');
      await _tapKey(tester, homeRandomButtonKey);
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: the random button must build one controller',
      );
      await _flushRequests(tester);
    });

    for (final (String label, AppNotice notice) in <(String, AppNotice)>[
      ('control, defaults', AppNotice.defaults),
      ('maintenance on', _maintenanceOn),
    ]) {
      testWidgets('join by code, $label: offered and joins', (tester) async {
        final String scenario = _scenario('code-join $label', 'en');
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: const Locale('en'),
          notice: _FakeNotice(<AppNotice?>[notice]).call,
          factory: factory,
        );
        await _openJoinSheet(tester, scenario);
        expect(
          find.byKey(joinCodeTileKey),
          findsOneWidget,
          reason: '$scenario: join by code must stay offered (48.1 item 4)',
        );
        await _tapKey(tester, joinCodeTileKey);
        await pumpUntilAtRest(
          tester,
          find.byKey(roomCodeFieldKey),
          what: 'room-code-field. $scenario',
        );
        await tester.enterText(find.byKey(roomCodeFieldKey), 'K7M2QP');
        await tester.pump();
        await pumpUntilAtRest(
          tester,
          find.byKey(joinRoomButtonKey),
          what: 'join-room-button. $scenario',
        );
        await tester.ensureVisible(find.byKey(joinRoomButtonKey));
        await tester.pump();
        await tester.tap(find.byKey(joinRoomButtonKey));
        await tester.pump();
        for (int i = 0; i < 60 && factory.controllers.isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(
          factory.controllers,
          hasLength(1),
          reason:
              '$scenario: joining a lobby by code must build one controller '
              'within 3 s, built ${factory.controllers.length}',
        );
        await _flushRequests(tester);
      });
    }

    testWidgets('rejoin of a saved seat is still offered', (tester) async {
      final String scenario = _scenario('rejoin-kept', 'en');
      SharedPreferences.setMockInitialValues(<String, Object>{
        'session.seat': <String>['K7M2QP', '2', 'tok-c782-seed-001'],
      });
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
      );
      await enterName(tester, 'Sam');
      await _tapKey(tester, const Key('home-rejoin-button'));
      expect(
        factory.controllers,
        hasLength(1),
        reason:
            '$scenario: resume always works (48.1 item 4); rejoin built '
            '${factory.controllers.length} controller(s)',
      );
      final List<String> sent = factory.transports.single.sentRaw;
      expect(
        sent.any((String s) => s.contains('"resume"')),
        isTrue,
        reason: '$scenario: expected a resume frame, sent $sent',
      );
      await _flushRequests(tester);
    });
  });

  group('matching off', () {
    testWidgets('the random button is not on home; the code tile is', (
      tester,
    ) async {
      final String scenario = _scenario('matching-off', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_matchingOff]).call,
        factory: factory,
      );
      expect(
        find.byKey(_maintenanceKey),
        findsNothing,
        reason: '$scenario: matching off is not maintenance',
      );
      expect(
        find.byKey(homeRandomButtonKey),
        findsNothing,
        reason: '$scenario: with matching off the random button must be absent',
      );
      await _openJoinSheet(tester, scenario);
      expect(
        find.byKey(joinCodeTileKey),
        findsOneWidget,
        reason: '$scenario: join by code must stay',
      );
    });

    testWidgets('control: matching on shows the random button', (tester) async {
      final String scenario = _scenario('matching-on', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[AppNotice.defaults]).call,
        factory: factory,
      );
      expect(find.byKey(homeRandomButtonKey), findsOneWidget, reason: scenario);
    });

    testWidgets('create still works with matching off', (tester) async {
      final String scenario = _scenario('matching-off-create', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_matchingOff]).call,
        factory: factory,
      );
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: matching off must not stop creating a room',
      );
      await _flushRequests(tester);
    });

    testWidgets('maintenance and matching off together: banner, no extra '
        'surprise', (tester) async {
      final String scenario = _scenario('both-off', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[
          const AppNotice(
            maintenance: true,
            chat: false,
            matching: false,
            computer: false,
          ),
        ]).call,
        factory: factory,
      );
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
      expect(tester.takeException(), isNull, reason: scenario);
      await _openJoinSheet(tester, scenario);
      expect(find.byKey(joinCodeTileKey), findsOneWidget, reason: scenario);
    });
  });

  group('computer off', () {
    for (final (String label, bool on) in <(String, bool)>[
      ('computer off', false),
      ('control, computer on', true),
    ]) {
      testWidgets('$label: the play-the-computer button '
          '${on ? 'shows' : 'is not on home'}', (tester) async {
        final String scenario = _scenario('computer-$on', 'en');
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: const Locale('en'),
          notice: _FakeNotice(<AppNotice?>[
            AppNotice(
              maintenance: false,
              chat: true,
              matching: true,
              computer: on,
            ),
          ]).call,
          factory: factory,
        );
        expect(
          find.byKey(homeComputerButtonKey),
          on ? findsOneWidget : findsNothing,
          reason: scenario,
        );
        expect(
          find.byKey(homeRandomButtonKey),
          findsOneWidget,
          reason: scenario,
        );
        expect(
          find.byKey(homeFriendsButtonKey),
          findsOneWidget,
          reason: scenario,
        );
      });
    }

    testWidgets('maintenance keeps the computer button but inert', (
      tester,
    ) async {
      final String scenario = _scenario('computer-maintenance', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
      );
      await enterName(tester, 'Sam');
      await _tapKey(tester, homeComputerButtonKey);
      expect(factory.controllers, isEmpty, reason: scenario);
      expect(
        find.byKey(const Key('queue-sheet')),
        findsNothing,
        reason: '$scenario: the computer choice opened during maintenance',
      );
      expect(tester.takeException(), isNull, reason: scenario);
    });
  });

  group('below the floor', () {
    testWidgets('floor plus maintenance shows only the update banner', (
      tester,
    ) async {
      final String scenario = _scenario(
        'floor-wins',
        'en',
        floor: 610,
        build: 603,
      );
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
        floor: 610,
        build: 603,
      );
      expect(
        find.byKey(_updateBannerKey),
        findsOneWidget,
        reason: '$scenario: expected the update banner',
      );
      expect(
        find.byKey(_maintenanceKey),
        findsNothing,
        reason: '$scenario: the update banner wins, no maintenance banner',
      );
    });

    testWidgets('floor satisfied plus maintenance shows the maintenance '
        'banner only', (tester) async {
      final String scenario = _scenario(
        'floor-met',
        'en',
        floor: 610,
        build: 610,
      );
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_maintenanceOn]).call,
        factory: factory,
        floor: 610,
        build: 610,
      );
      expect(find.byKey(_updateBannerKey), findsNothing, reason: scenario);
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
    });
  });

  group('announcement', () {
    for (final (Locale locale, String text, TextDirection dir)
        in <(Locale, String, TextDirection)>[
          (const Locale('en'), 'Server work at noon', TextDirection.ltr),
          (const Locale('ar'), 'صيانة عند الظهر', TextDirection.rtl),
        ]) {
      final String lang = locale.languageCode;
      testWidgets('$lang: the card shows the $lang text in $dir', (
        tester,
      ) async {
        final String scenario = _scenario('announcement-$lang', lang);
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: locale,
          notice: _FakeNotice(<AppNotice?>[
            _withAnnouncement('Server work at noon', 'صيانة عند الظهر'),
          ]).call,
          factory: factory,
        );
        expect(
          find.byKey(_announcementKey),
          findsOneWidget,
          reason: '$scenario: expected the announcement card',
        );
        final Finder textFinder = find.byKey(_announcementTextKey);
        expect(textFinder, findsOneWidget, reason: scenario);
        expect(
          tester.widget<Text>(textFinder).data,
          text,
          reason: '$scenario: the card must carry the $lang text',
        );
        final String other = lang == 'en'
            ? 'صيانة عند الظهر'
            : 'Server work at noon';
        expect(
          find.text(other),
          findsNothing,
          reason: '$scenario: the other language must not show',
        );
        expect(
          Directionality.of(tester.element(textFinder)),
          dir,
          reason: '$scenario: expected $dir around the announcement text',
        );
        expect(
          find.descendant(
            of: find.byKey(_announcementKey),
            matching: find.byKey(_announcementCloseKey),
          ),
          findsOneWidget,
          reason: '$scenario: expected the close control inside the card',
        );
        expect(
          find
                  .descendant(
                    of: find.byKey(_announcementCloseKey),
                    matching: find.text(lang == 'en' ? _enClose : _arClose),
                  )
                  .evaluate()
                  .length +
              find
                  .byTooltip(lang == 'en' ? _enClose : _arClose)
                  .evaluate()
                  .length,
          greaterThan(0),
          reason: '$scenario: close must be worded "$_enClose" / "$_arClose"',
        );
        expect(
          _loc(tester).homeAnnouncementClose,
          lang == 'en' ? _enClose : _arClose,
          reason: scenario,
        );
        final Size closeSize = tester.getSize(
          find.byKey(_announcementCloseKey),
        );
        expect(
          closeSize.width >= 48 && closeSize.height >= 48,
          isTrue,
          reason: '$scenario: close target is $closeSize, expected 48dp',
        );
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    testWidgets('no announcement key when the notice carries none', (
      tester,
    ) async {
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[AppNotice.defaults]).call,
        factory: factory,
      );
      expect(find.byKey(_announcementKey), findsNothing);
    });

    testWidgets('the announcement never blocks Create', (tester) async {
      final String scenario = _scenario('announcement-nonblocking', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[_withAnnouncement('Hi', 'اهلا')]).call,
        factory: factory,
      );
      expect(find.byKey(_announcementKey), findsOneWidget, reason: scenario);
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: an announcement must block nothing',
      );
      await _flushRequests(tester);
    });

    testWidgets('maintenance banner and announcement show together, banner '
        'first', (tester) async {
      final String scenario = _scenario('banner-and-card', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[
          const AppNotice(
            maintenance: true,
            chat: true,
            matching: true,
            computer: true,
            announcement: AppNoticeAnnouncement(en: 'Hi', ar: 'اهلا'),
          ),
        ]).call,
        factory: factory,
      );
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
      expect(find.byKey(_announcementKey), findsOneWidget, reason: scenario);
      expect(
        tester.getTopLeft(find.byKey(_announcementKey)).dy,
        greaterThan(tester.getTopLeft(find.byKey(_maintenanceKey)).dy),
        reason: '$scenario: the announcement sits below the banner slot',
      );
    });

    testWidgets('close hides it, stores en + newline + ar, and the same '
        'texts stay hidden on the next fetch', (tester) async {
      final String scenario = _scenario('dismiss-same', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final AppNotice same = _withAnnouncement('Server work', 'صيانة');
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[same, same]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      expect(find.byKey(_announcementKey), findsOneWidget, reason: scenario);
      await _tapKey(tester, _announcementCloseKey);
      await tester.pumpAndSettle();
      expect(
        find.byKey(_announcementKey),
        findsNothing,
        reason: '$scenario: one tap on close must hide the card',
      );
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(_dismissedKey),
        'Server work\nصيانة',
        reason: '$scenario: expected en + "\\n" + ar under $_dismissedKey',
      );
      await _resumeApp(tester);
      expect(notice.calls, 2, reason: '$scenario: expected a refetch');
      expect(
        find.byKey(_announcementKey),
        findsNothing,
        reason: '$scenario: the same two texts must not show again',
      );
    });

    testWidgets('a changed en text shows it again', (tester) async {
      final String scenario = _scenario('dismiss-en-changed', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[
        _withAnnouncement('Server work', 'صيانة'),
        _withAnnouncement('Server work today', 'صيانة'),
      ]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      await _tapKey(tester, _announcementCloseKey);
      await tester.pumpAndSettle();
      expect(find.byKey(_announcementKey), findsNothing, reason: scenario);
      await _resumeApp(tester);
      expect(
        find.byKey(_announcementKey),
        findsOneWidget,
        reason: '$scenario: a changed en text must show the card again',
      );
    });

    testWidgets('a changed ar text shows it again', (tester) async {
      final String scenario = _scenario('dismiss-ar-changed', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[
        _withAnnouncement('Server work', 'صيانة'),
        _withAnnouncement('Server work', 'صيانة اليوم'),
      ]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      await _tapKey(tester, _announcementCloseKey);
      await tester.pumpAndSettle();
      expect(find.byKey(_announcementKey), findsNothing, reason: scenario);
      await _resumeApp(tester);
      expect(
        find.byKey(_announcementKey),
        findsOneWidget,
        reason: '$scenario: a changed ar text must show the card again',
      );
    });

    testWidgets('a changed until alone does not bring it back', (tester) async {
      final String scenario = _scenario('dismiss-until-changed', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[
        _withAnnouncement('Server work', 'صيانة', until: 1798000000000),
        _withAnnouncement('Server work', 'صيانة', until: 1798000999999),
      ]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      await _tapKey(tester, _announcementCloseKey);
      await tester.pumpAndSettle();
      await _resumeApp(tester);
      expect(
        find.byKey(_announcementKey),
        findsNothing,
        reason:
            '$scenario: only the two texts identify an announcement (order '
            '782 item 5), a new until must not bring it back',
      );
    });

    testWidgets('a dismissal stored earlier hides the card on a fresh mount', (
      tester,
    ) async {
      final String scenario = _scenario('dismiss-persisted', 'en');
      SharedPreferences.setMockInitialValues(<String, Object>{
        _dismissedKey: 'Server work\nصيانة',
      });
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[
          _withAnnouncement('Server work', 'صيانة'),
        ]).call,
        factory: factory,
      );
      expect(
        find.byKey(_announcementKey),
        findsNothing,
        reason: '$scenario: a stored dismissal of the same texts must hold',
      );
    });

    testWidgets('a stored dismissal of other texts does not hide a new one', (
      tester,
    ) async {
      final String scenario = _scenario('dismiss-other-stored', 'en');
      SharedPreferences.setMockInitialValues(<String, Object>{
        _dismissedKey: 'Old news\nقديم',
      });
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[
          _withAnnouncement('Server work', 'صيانة'),
        ]).call,
        factory: factory,
      );
      expect(find.byKey(_announcementKey), findsOneWidget, reason: scenario);
    });

    testWidgets('the announcement going away removes the card', (tester) async {
      final String scenario = _scenario('announcement-ends', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[
        _withAnnouncement('Server work', 'صيانة'),
        AppNotice.defaults,
      ]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      expect(find.byKey(_announcementKey), findsOneWidget, reason: scenario);
      await _resumeApp(tester);
      expect(
        find.byKey(_announcementKey),
        findsNothing,
        reason: '$scenario: a null announcement from the server removes it',
      );
    });
  });

  group('fetching', () {
    testWidgets('a null answer leaves currentAppNotice as it was', (
      tester,
    ) async {
      final String scenario = _scenario('null-keeps', 'en');
      currentAppNotice.value = _maintenanceOn;
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[null, null]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      expect(notice.calls, 1, reason: '$scenario: one request at mount');
      expect(
        currentAppNotice.value,
        _maintenanceOn,
        reason: '$scenario: a null answer must not change the notice',
      );
      expect(
        find.byKey(_maintenanceKey),
        findsOneWidget,
        reason: '$scenario: home paints what currentAppNotice holds',
      );
      await _resumeApp(tester);
      expect(
        currentAppNotice.value,
        _maintenanceOn,
        reason: '$scenario: still unchanged after a second null',
      );
    });

    testWidgets('a null answer at the defaults blocks nothing', (tester) async {
      final String scenario = _scenario('null-blocks-nothing', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[null]).call,
        factory: factory,
      );
      expect(currentAppNotice.value, AppNotice.defaults, reason: scenario);
      expect(find.byKey(_maintenanceKey), findsNothing, reason: scenario);
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(factory.controllers, hasLength(1), reason: scenario);
      await _flushRequests(tester);
    });

    testWidgets('a good answer after a null replaces the notice', (
      tester,
    ) async {
      final String scenario = _scenario('null-then-good', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: _FakeNotice(<AppNotice?>[null, _maintenanceOn]).call,
        factory: factory,
      );
      expect(find.byKey(_maintenanceKey), findsNothing, reason: scenario);
      await _resumeApp(tester);
      expect(currentAppNotice.value, _maintenanceOn, reason: scenario);
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
    });

    testWidgets('one request at mount, one per return to the foreground', (
      tester,
    ) async {
      final String scenario = _scenario('one-per-moment', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _FakeNotice notice = _FakeNotice(<AppNotice?>[AppNotice.defaults]);
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: notice.call,
        factory: factory,
      );
      expect(notice.calls, 1, reason: '$scenario: mount');
      await _resumeApp(tester);
      expect(notice.calls, 2, reason: '$scenario: first resume');
      await _resumeApp(tester);
      expect(notice.calls, 3, reason: '$scenario: second resume');
    });

    testWidgets('a resume while a request is in flight starts none', (
      tester,
    ) async {
      final String scenario = _scenario('in-flight', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _HeldNotice held = _HeldNotice();
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: held.call,
        factory: factory,
      );
      expect(held.calls, 1, reason: '$scenario: one request at mount');
      await _resumeApp(tester);
      await _resumeApp(tester);
      expect(
        held.calls,
        1,
        reason:
            '$scenario: a resume in flight must start none, saw '
            '${held.calls}',
      );
      held.pending.first.complete(_maintenanceOn);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(_maintenanceKey), findsOneWidget, reason: scenario);
      await _resumeApp(tester);
      expect(
        held.calls,
        2,
        reason: '$scenario: after the answer the next resume asks again',
      );
      held.pending.last.complete(null);
      await tester.pump();
    });

    testWidgets('home paints before the notice answers and never waits on it', (
      tester,
    ) async {
      final String scenario = _scenario('paint-first', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _HeldNotice held = _HeldNotice();
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: held.call,
        factory: factory,
      );
      expect(
        find.byKey(homeNameChipKey),
        findsOneWidget,
        reason: '$scenario: home must be on screen with the notice pending',
      );
      expect(find.byKey(_maintenanceKey), findsNothing, reason: scenario);
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: Create must not wait for the notice',
      );
      held.pending.first.complete(null);
      await _flushRequests(tester);
    });

    testWidgets('an answer that lands after dispose throws nothing', (
      tester,
    ) async {
      final String scenario = _scenario('late-after-dispose', 'en');
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      final _HeldNotice held = _HeldNotice();
      await _mount(
        tester,
        locale: const Locale('en'),
        notice: held.call,
        factory: factory,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      held.pending.first.complete(_maintenanceOn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        tester.takeException(),
        isNull,
        reason: '$scenario: a late answer after dispose threw',
      );
    });

    testWidgets('the default fetcher answers the override when one is set', (
      tester,
    ) async {
      appNoticeFetcherOverride = () async => _maintenanceOn;
      expect(
        await defaultAppNoticeFetcher(),
        _maintenanceOn,
        reason: 'defaultAppNoticeFetcher must answer the override first',
      );
    });
  });

  group('error words (pure)', () {
    final Map<String, (String, String)> words = <String, (String, String)>{
      'MAINTENANCE': (_enMaintenance, _arMaintenance),
      'MATCHING_UNAVAILABLE': (_enMatching, _arMatching),
      'COMPUTER_UNAVAILABLE': (_enComputer, _arComputer),
    };
    for (final MapEntry<String, (String, String)> e in words.entries) {
      for (final String lang in <String>['en', 'ar']) {
        test('lobbyErrorMessage ${e.key} in $lang', () {
          final AppLocalizations loc = lookupAppLocalizations(Locale(lang));
          final String expected = lang == 'en' ? e.value.$1 : e.value.$2;
          final String got = lobbyErrorMessage(loc, e.key);
          expect(
            got,
            expected,
            reason:
                'scenario "${e.key} $lang": expected "$expected", got "$got"; '
                "rerun: cd packages/ludo_client && flutter test test/$_file "
                "--plain-name 'lobbyErrorMessage ${e.key} in $lang'",
          );
          expect(
            got,
            isNot(loc.lobbyErrorGeneric),
            reason: '${e.key} must never fall to the generic line in $lang',
          );
        });
      }
    }

    test('the three codes read differently from each other', () {
      for (final String lang in <String>['en', 'ar']) {
        final AppLocalizations loc = lookupAppLocalizations(Locale(lang));
        final Set<String> seen = <String>{
          for (final String code in words.keys) lobbyErrorMessage(loc, code),
        };
        expect(seen, hasLength(3), reason: 'three distinct lines in $lang');
      }
    });

    test('the arb getters carry the pinned texts', () {
      final AppLocalizations en = lookupAppLocalizations(const Locale('en'));
      final AppLocalizations ar = lookupAppLocalizations(const Locale('ar'));
      expect(en.errorMaintenance, _enMaintenance);
      expect(ar.errorMaintenance, _arMaintenance);
      expect(en.errorMatchingUnavailable, _enMatching);
      expect(ar.errorMatchingUnavailable, _arMatching);
      expect(en.errorComputerUnavailable, _enComputer);
      expect(ar.errorComputerUnavailable, _arComputer);
      expect(en.noticeMaintenanceTitle, _enTitle);
      expect(ar.noticeMaintenanceTitle, _arTitle);
      expect(en.noticeMaintenanceBody, _enBody);
      expect(ar.noticeMaintenanceBody, _arBody);
      expect(en.homeAnnouncementClose, _enClose);
      expect(ar.homeAnnouncementClose, _arClose);
    });

    test('an unknown code and null still read the generic line', () {
      final AppLocalizations loc = lookupAppLocalizations(const Locale('en'));
      expect(lobbyErrorMessage(loc, 'NOT_A_CODE'), loc.lobbyErrorGeneric);
      expect(lobbyErrorMessage(loc, null), loc.lobbyErrorGeneric);
    });
  });
}
