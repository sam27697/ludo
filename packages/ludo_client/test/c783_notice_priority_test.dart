// Order 783T: which notice home shows when several apply. The order, from the
// spec (docs/PROTOCOL.md section 40 rules 5, 8 and 9, section 48):
//
//   required update banner > maintenance banner > soft update banner >
//   announcement card
//
// Every case mounts HomeScreen alone in a 360 x 640 view through its own
// injected fetchers (floor info, app notice, build reader, dismissal store)
// over a mock SharedPreferences store. Nothing touches the network or the
// device's storage. Floor 668, latest 671 throughout, build as the case says.
//
// Rules kept: pumps are bounded or settle only against a screen with no
// running countdown; the notice overrides and currentAppNotice are reset
// around every case; each assertion names the scenario that reproduces it.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/home_flow.dart';

const String _file = 'c783_notice_priority_test.dart';

const Key _requiredKey = Key('home-update-banner');
const Key _maintenanceKey = Key('home-maintenance-banner');
const Key _softKey = Key('home-soft-update-banner');
const Key _softCloseKey = Key('home-soft-update-banner-close');
const Key _announcementKey = Key('home-announcement');

const int _floor = 668;
const int _latest = 671;

const AppNotice _maintenanceOn = AppNotice(
  maintenance: true,
  chat: true,
  matching: true,
  computer: true,
);

const AppNotice _withAnnouncement = AppNotice(
  maintenance: false,
  chat: true,
  matching: true,
  computer: true,
  announcement: AppNoticeAnnouncement(en: 'Server work', ar: 'صيانة'),
);

class _MemoryDismissals extends SoftUpdateDismissals {
  _MemoryDismissals();

  int? value;
  final List<int> writes = <int>[];

  @override
  Future<int?> read() async => value;

  @override
  Future<void> write(int latest) async {
    writes.add(latest);
    value = latest;
  }
}

class _Factory {
  final List<RoomController> controllers = <RoomController>[];

  RoomController call() {
    final RoomController c = RoomController(
      serverUrl: Uri.parse('wss://c783-priority.invalid/ws'),
      connect: (Uri url) async => FakeTransport(),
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

String _scenario(String name, String lang, {required int build}) =>
    'scenario "$name": locale $lang, floor $_floor, latest $_latest, build '
    "$build, view 360x640; rerun: cd packages/ludo_client && flutter test "
    "test/$_file --plain-name '$name'";

Future<Uri?> _noLink() => Future<Uri?>.value();
Stream<Uri> _noStream() => const Stream<Uri>.empty();

Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required int build,
  required AppNotice notice,
  required _Factory factory,
  required _MemoryDismissals dismissals,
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
        appFloorInfoFetcher: () async =>
            AppFloorInfo(floor: _floor, latest: _latest),
        appBuildReader: () => build,
        appNoticeFetcher: () async => notice,
        softUpdateDismissals: dismissals,
        updateLauncher: (Uri url) async => true,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

/// The app's own faces, so wrapping matches a device. The Ahem test font is
/// wider than Poppins and Noto Sans Arabic and would make the banners taller.
Future<void> _loadAppFonts() async {
  final FontLoader poppins = FontLoader('Poppins');
  for (final String asset in const <String>[
    'fonts/Poppins-Regular.ttf',
    'fonts/Poppins-Medium.ttf',
    'fonts/Poppins-SemiBold.ttf',
    'fonts/Poppins-Bold.ttf',
  ]) {
    poppins.addFont(rootBundle.load(asset));
  }
  await poppins.load();
  final FontLoader arabic = FontLoader('Noto Sans Arabic');
  for (final String asset in const <String>[
    'fonts/NotoSansArabic-Regular.ttf',
    'fonts/NotoSansArabic-Bold.ttf',
  ]) {
    arabic.addFont(rootBundle.load(asset));
  }
  await arabic.load();
}

/// The two play buttons (Random game, Play with friends) fully inside 360x640 and clear of [bannerKeys], with the
/// measured rects in every message.
void _expectFits(WidgetTester tester, String scenario, List<Key> bannerKeys) {
  const Rect viewport = Rect.fromLTWH(0, 0, 360, 640);
  final List<String> seen = <String>[];
  for (final Key k in bannerKeys) {
    expect(find.byKey(k), findsOneWidget, reason: '$scenario: expected $k');
    seen.add('$k ${tester.getRect(find.byKey(k))}');
  }
  for (final (String name, Key key) in <(String, Key)>[
    ('Random game', homeRandomButtonKey),
    ('Play with friends', homeFriendsButtonKey),
  ]) {
    expect(find.byKey(key), findsOneWidget, reason: '$scenario: $name');
    final Rect r = tester.getRect(find.byKey(key));
    final bool inside =
        r.left >= viewport.left &&
        r.top >= viewport.top &&
        r.right <= viewport.right &&
        r.bottom <= viewport.bottom;
    expect(
      inside,
      isTrue,
      reason:
          '$scenario: $name at $r is not fully inside $viewport without '
          'scrolling; banners: $seen',
    );
    for (final Key k in bannerKeys) {
      expect(
        r.overlaps(tester.getRect(find.byKey(k))),
        isFalse,
        reason: '$scenario: $name at $r overlaps $k; banners: $seen',
      );
    }
  }
}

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
    appFloorInfoFetcherOverride = null;
  });

  testWidgets('1 below the floor: only the required banner, maintenance on '
      'and soft would be due', (tester) async {
    final String scenario = _scenario('1 below floor', 'en', build: 662);
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      build: 662,
      notice: _maintenanceOn,
      factory: factory,
      dismissals: _MemoryDismissals(),
    );
    expect(
      find.byKey(_requiredKey),
      findsOneWidget,
      reason: '$scenario: expected the required update banner, found none',
    );
    expect(
      find.byKey(_softKey),
      findsNothing,
      reason: '$scenario: the soft banner must not show below the floor',
    );
    expect(
      find.byKey(_maintenanceKey),
      findsNothing,
      reason: '$scenario: the maintenance banner must not show below the floor',
    );
    expect(tester.takeException(), isNull, reason: scenario);
  });

  testWidgets('2 maintenance on and soft due: maintenance banner, no soft '
      'banner', (tester) async {
    final String scenario = _scenario(
      '2 maintenance over soft',
      'en',
      build: 668,
    );
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      build: 668,
      notice: _maintenanceOn,
      factory: factory,
      dismissals: _MemoryDismissals(),
    );
    expect(
      find.byKey(_maintenanceKey),
      findsOneWidget,
      reason: '$scenario: expected the maintenance banner, found none',
    );
    expect(
      find.byKey(_softKey),
      findsNothing,
      reason: '$scenario: the soft banner must give way to maintenance',
    );
    expect(
      find.byKey(_requiredKey),
      findsNothing,
      reason: '$scenario: build is at the floor, no required banner',
    );
    expect(tester.takeException(), isNull, reason: scenario);
  });

  testWidgets('3 soft due and an announcement, maintenance off: soft banner, '
      'no announcement card', (tester) async {
    final String scenario = _scenario(
      '3 soft over announcement',
      'en',
      build: 668,
    );
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      build: 668,
      notice: _withAnnouncement,
      factory: factory,
      dismissals: _MemoryDismissals(),
    );
    expect(
      find.byKey(_softKey),
      findsOneWidget,
      reason: '$scenario: expected the soft banner, found none',
    );
    expect(
      find.byKey(_announcementKey),
      findsNothing,
      reason:
          '$scenario: the announcement must wait while the soft banner is up',
    );
    expect(
      find.byKey(_maintenanceKey),
      findsNothing,
      reason: '$scenario: maintenance is off',
    );
    expect(tester.takeException(), isNull, reason: scenario);
  });

  testWidgets('4 closing the soft banner: it goes, the announcement appears, '
      'the store holds latest', (tester) async {
    final String scenario = _scenario(
      '4 close reveals announcement',
      'en',
      build: 668,
    );
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    final _MemoryDismissals dismissals = _MemoryDismissals();
    await _mount(
      tester,
      locale: const Locale('en'),
      build: 668,
      notice: _withAnnouncement,
      factory: factory,
      dismissals: dismissals,
    );
    expect(
      find.byKey(_softKey),
      findsOneWidget,
      reason: '$scenario: precondition, expected the soft banner before close',
    );
    expect(
      find.byKey(_announcementKey),
      findsNothing,
      reason: '$scenario: precondition, announcement hidden before close',
    );
    await tester.tap(find.byKey(_softCloseKey));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      find.byKey(_softKey),
      findsNothing,
      reason: '$scenario: one tap on close must remove the soft banner',
    );
    expect(
      find.byKey(_announcementKey),
      findsOneWidget,
      reason:
          '$scenario: the announcement must appear once the soft banner '
          'is closed',
    );
    expect(
      dismissals.writes,
      <int>[_latest],
      reason:
          '$scenario: expected the dismissal store to record latest '
          '$_latest, recorded ${dismissals.writes}',
    );
    expect(tester.takeException(), isNull, reason: scenario);
  });

  testWidgets('5 build equal to latest: no soft banner, announcement shown', (
    tester,
  ) async {
    final String scenario = _scenario('5 at latest', 'en', build: _latest);
    final _Factory factory = _Factory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      build: _latest,
      notice: _withAnnouncement,
      factory: factory,
      dismissals: _MemoryDismissals(),
    );
    expect(
      find.byKey(_softKey),
      findsNothing,
      reason: '$scenario: build is the latest, no soft banner',
    );
    expect(
      find.byKey(_announcementKey),
      findsOneWidget,
      reason: '$scenario: expected the announcement card, found none',
    );
    expect(tester.takeException(), isNull, reason: scenario);
  });

  group('layout with the app fonts', () {
    setUpAll(_loadAppFonts);

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('6 $lang: soft due at 360x640, Create and Join inside the '
          'viewport and clear of the banner', (tester) async {
        final String scenario = _scenario('6 fit $lang', lang, build: 668);
        final _Factory factory = _Factory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          build: 668,
          notice: AppNotice.defaults,
          factory: factory,
          dismissals: _MemoryDismissals(),
        );
        expect(
          find.byKey(_softKey),
          findsOneWidget,
          reason: '$scenario: precondition, expected the soft banner',
        );
        _expectFits(tester, scenario, <Key>[_softKey]);
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('7 $lang: baseline, maintenance banner plus announcement at '
          '360x640, Create and Join inside the viewport', (tester) async {
        final String scenario = _scenario(
          '7 baseline $lang',
          lang,
          build: _latest,
        );
        final _Factory factory = _Factory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          build: _latest,
          notice: const AppNotice(
            maintenance: true,
            chat: true,
            matching: true,
            computer: true,
            announcement: AppNoticeAnnouncement(en: 'Server work', ar: 'صيانة'),
          ),
          factory: factory,
          dismissals: _MemoryDismissals(),
        );
        expect(
          find.byKey(_maintenanceKey),
          findsOneWidget,
          reason: '$scenario: precondition, expected the maintenance banner',
        );
        expect(
          find.byKey(_announcementKey),
          findsOneWidget,
          reason: '$scenario: precondition, expected the announcement card',
        );
        _expectFits(tester, scenario, <Key>[_maintenanceKey, _announcementKey]);
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }
  });
}
