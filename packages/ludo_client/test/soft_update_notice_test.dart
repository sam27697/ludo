// docs/PROTOCOL.md section 40 rules 8 and 9: the soft update notice. The
// server announces the newest live build as `latest_build`; below it but at
// or above the floor, home shows a soft banner that can be closed and blocks
// nothing. Below the floor the required banner of rule 5 alone shows.
//
// Every case mounts HomeScreen alone in a 360 x 640 view over a mock
// SharedPreferences store (lesson 203), with a fake floor fetch, build,
// launcher and dismissal store. Nothing touches the network.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

const Key _softKey = Key('home-soft-update-banner');
const Key _softButtonKey = Key('home-soft-update-banner-button');
const Key _softCloseKey = Key('home-soft-update-banner-close');
const Key _forcedKey = Key('home-update-banner');

class _MemoryDismissals extends SoftUpdateDismissals {
  _MemoryDismissals([this.value]);

  int? value;
  int reads = 0;
  final List<int> writes = <int>[];

  @override
  Future<int?> read() async {
    reads += 1;
    return value;
  }

  @override
  Future<void> write(int latest) async {
    writes.add(latest);
    value = latest;
  }
}

class _Infos {
  _Infos(this.answers);

  final List<AppFloorInfo?> answers;
  int calls = 0;

  Future<AppFloorInfo?> call() async {
    final int i = calls < answers.length ? calls : answers.length - 1;
    calls += 1;
    return answers[i];
  }
}

class _Factory {
  final List<RoomController> controllers = <RoomController>[];

  RoomController call() {
    final FakeTransport transport = FakeTransport();
    final RoomController c = RoomController(
      serverUrl: Uri.parse('wss://soft-update.invalid/ws'),
      connect: (Uri url) async => transport,
    );
    controllers.add(c);
    return c;
  }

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

Future<Uri?> _noLink() => Future<Uri?>.value();
Stream<Uri> _noStream() => const Stream<Uri>.empty();

Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required _Infos infos,
  required int? build,
  required _Factory factory,
  required _MemoryDismissals dismissals,
  List<Uri>? launched,
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const [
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
        appFloorInfoFetcher: infos.call,
        appBuildReader: () => build,
        softUpdateDismissals: dismissals,
        updateLauncher: (Uri url) async {
          launched?.add(url);
          return true;
        },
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

Future<void> _flushRequests(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 11));
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('parseAppFloorInfo (rules 3 and 9)', () {
    test('both keys', () {
      expect(
        parseAppFloorInfo('{"min_build":668,"latest_build":671}'),
        AppFloorInfo(floor: 668, latest: 671),
      );
    });
    test('latest absent: the floor', () {
      expect(
        parseAppFloorInfo('{"min_build":668}'),
        AppFloorInfo(floor: 668, latest: 668),
      );
    });
    test('latest not an int, or negative: the floor', () {
      for (final String bad in <String>['"671"', '671.5', '-1', 'null', '[]']) {
        expect(
          parseAppFloorInfo('{"min_build":668,"latest_build":$bad}'),
          AppFloorInfo(floor: 668, latest: 668),
          reason: 'latest_build $bad',
        );
      }
    });
    test('latest lower than the floor: the floor', () {
      expect(
        parseAppFloorInfo('{"min_build":668,"latest_build":645}')!.latest,
        668,
      );
    });
    test('no usable floor: null, whatever latest says', () {
      expect(parseAppFloorInfo('{"latest_build":671}'), isNull);
      expect(parseAppFloorInfo('not json'), isNull);
      expect(parseAppFloorBody('{"min_build":668,"latest_build":671}'), 668);
    });
  });

  group('isSoftUpdateDue', () {
    final AppFloorInfo info = AppFloorInfo(floor: 668, latest: 671);
    test('due between floor and latest', () {
      expect(
        isSoftUpdateDue(build: 668, info: info, dismissedLatest: null),
        isTrue,
      );
    });
    test('not at or above latest, not below floor, not unknown', () {
      expect(
        isSoftUpdateDue(build: 671, info: info, dismissedLatest: null),
        isFalse,
      );
      expect(
        isSoftUpdateDue(build: 662, info: info, dismissedLatest: null),
        isFalse,
      );
      expect(
        isSoftUpdateDue(build: null, info: info, dismissedLatest: null),
        isFalse,
      );
    });
    test('dismissed for this latest or a higher one', () {
      expect(
        isSoftUpdateDue(build: 668, info: info, dismissedLatest: 671),
        isFalse,
      );
      expect(
        isSoftUpdateDue(build: 668, info: info, dismissedLatest: 670),
        isTrue,
      );
    });
  });

  for (final String lang in <String>['en', 'ar']) {
    testWidgets('$lang: soft banner shows, fits 360x640, play stays on', (
      tester,
    ) async {
      final _Factory factory = _Factory();
      addTearDown(factory.disposeAll);
      final List<Uri> launched = <Uri>[];
      await _mount(
        tester,
        locale: Locale(lang),
        infos: _Infos(<AppFloorInfo?>[AppFloorInfo(floor: 668, latest: 671)]),
        build: 668,
        factory: factory,
        dismissals: _MemoryDismissals(),
        launched: launched,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(_softKey), findsOneWidget);
      expect(find.byKey(_forcedKey), findsNothing);
      final AppLocalizations loc = AppLocalizations.of(
        tester.element(find.byType(Scaffold).first),
      );
      expect(find.text(loc.homeSoftUpdateBannerTitle), findsOneWidget);
      expect(find.text(loc.homeSoftUpdateBannerBody), findsOneWidget);
      expect(find.byTooltip(loc.homeSoftUpdateBannerDismiss), findsOneWidget);
      for (final Key k in <Key>[_softKey, _softButtonKey, _softCloseKey]) {
        final Rect r = tester.getRect(find.byKey(k));
        expect(
          r.left >= 0 && r.right <= 360 && r.bottom <= 640,
          isTrue,
          reason: '$lang: $k at $r is not in view at 360x640',
        );
      }
      final Size close = tester.getSize(find.byKey(_softCloseKey));
      expect(
        close.width >= 48 && close.height >= 48,
        isTrue,
        reason: '$lang: close target $close',
      );

      await tester.tap(find.byKey(_softButtonKey));
      await tester.pump();
      expect(launched, isNotEmpty, reason: 'the store opens');

      await enterName(tester, 'Sam');
      // The banner pushes the play buttons lower; scroll into view as a
      // player would.
      await tester.ensureVisible(find.byKey(homeFriendsButtonKey));
      await tester.pumpAndSettle();
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$lang: Create must work with the soft banner up',
      );
      await _flushRequests(tester);
    });
  }

  testWidgets('closing it stores the latest and hides it', (tester) async {
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    final _MemoryDismissals dismissals = _MemoryDismissals();
    await _mount(
      tester,
      locale: const Locale('en'),
      infos: _Infos(<AppFloorInfo?>[AppFloorInfo(floor: 668, latest: 671)]),
      build: 668,
      factory: factory,
      dismissals: dismissals,
    );
    await tester.tap(find.byKey(_softCloseKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_softKey), findsNothing);
    expect(dismissals.writes, <int>[671]);

    await _resumeApp(tester);
    expect(
      find.byKey(_softKey),
      findsNothing,
      reason: 'the same latest on resume stays closed',
    );
  });

  testWidgets('a stored dismissal for this latest: never shown', (
    tester,
  ) async {
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      infos: _Infos(<AppFloorInfo?>[AppFloorInfo(floor: 668, latest: 671)]),
      build: 668,
      factory: factory,
      dismissals: _MemoryDismissals(671),
    );
    expect(find.byKey(_softKey), findsNothing);
  });

  testWidgets('it shows again when a higher latest is announced', (
    tester,
  ) async {
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    final _MemoryDismissals dismissals = _MemoryDismissals(671);
    await _mount(
      tester,
      locale: const Locale('en'),
      infos: _Infos(<AppFloorInfo?>[
        AppFloorInfo(floor: 668, latest: 671),
        AppFloorInfo(floor: 668, latest: 675),
      ]),
      build: 668,
      factory: factory,
      dismissals: dismissals,
    );
    expect(find.byKey(_softKey), findsNothing);
    await _resumeApp(tester);
    expect(find.byKey(_softKey), findsOneWidget);
  });

  testWidgets('below the floor the required banner alone shows', (
    tester,
  ) async {
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      infos: _Infos(<AppFloorInfo?>[AppFloorInfo(floor: 668, latest: 671)]),
      build: 662,
      factory: factory,
      dismissals: _MemoryDismissals(),
    );
    expect(find.byKey(_forcedKey), findsOneWidget);
    expect(find.byKey(_softKey), findsNothing);
    expect(
      find.byKey(_softCloseKey),
      findsNothing,
      reason: 'the required banner cannot be closed',
    );
  });

  testWidgets('at the latest, or with no latest announced: nothing, and the '
      'dismissal store is never read', (tester) async {
    for (final (int build, AppFloorInfo info) in <(int, AppFloorInfo)>[
      (671, AppFloorInfo(floor: 668, latest: 671)),
      (668, AppFloorInfo(floor: 668)),
    ]) {
      final _Factory factory = _Factory();
      addTearDown(factory.disposeAll);
      final _MemoryDismissals dismissals = _MemoryDismissals();
      await _mount(
        tester,
        locale: const Locale('en'),
        infos: _Infos(<AppFloorInfo?>[info]),
        build: build,
        factory: factory,
        dismissals: dismissals,
      );
      expect(find.byKey(_softKey), findsNothing, reason: '$build $info');
      expect(find.byKey(_forcedKey), findsNothing, reason: '$build $info');
      expect(dismissals.reads, 0, reason: '$build $info');
    }
  });

  testWidgets('a legacy floor-only fetcher never shows the soft banner', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final _MemoryDismissals dismissals = _MemoryDismissals();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        supportedLocales: appSupportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: HomeScreen(
          onToggleLocale: () {},
          initialLinkReader: _noLink,
          linkStream: _noStream,
          appFloorFetcher: () async => 600,
          appBuildReader: () => 668,
          softUpdateDismissals: dismissals,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(_softKey), findsNothing);
    expect(dismissals.reads, 0);
  });
}
