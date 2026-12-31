// Proof of docs/PROTOCOL.md section 55 on the client (X330c): the `ads` key of
// `/app-notice` is read fail-closed, home starts the ad service only while the
// server's switch is on, and the Privacy choices button shows only when the
// consent form says the player must be offered it.
//
// The ad service is a fake; nothing here touches the AdMob plugin or the
// network.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/ads/ad_service.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_floor.dart';
import 'package:ludo_client/src/app_notice.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const Key _choicesKey = Key('home-privacy-choices');

const String _base =
    '"maintenance":false,"chat":true,"matching":true,"computer":true,'
    '"announcement":null';

const AdLimits _limits = AdLimits(
  graceGames: 2,
  everyGames: 3,
  gapSeconds: 300,
  daily: 6,
);

class _FakeAds implements AdService {
  final ValueNotifier<bool> choices = ValueNotifier<bool>(false);
  int prepares = 0;
  int choiceForms = 0;

  @override
  bool get ready => prepares > 0;

  @override
  ValueListenable<bool> get privacyChoicesNeeded => choices;

  @override
  Future<void> prepare() async {
    prepares += 1;
  }

  @override
  Future<void> showPrivacyChoices() async {
    choiceForms += 1;
  }

  @override
  void preloadInterstitial() {}

  @override
  Future<bool> showInterstitial() async => false;
}

Future<void> _mount(WidgetTester tester, AppNotice notice) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      locale: const Locale('en'),
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: HomeScreen(
        onToggleLocale: () {},
        controllerFactory: () => RoomController(
          serverUrl: Uri.parse('wss://x330c.invalid/ws'),
          connect: (Uri url) async => FakeTransport(),
        ),
        initialLinkReader: () => Future<Uri?>.value(),
        linkStream: () => const Stream<Uri>.empty(),
        appFloorFetcher: () async => 0,
        appBuildReader: () => 603,
        appNoticeFetcher: () async => notice,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

void main() {
  group('parse', () {
    test('ads absent or null is off and the rest still reads', () {
      final AppNotice? absent = parseAppNoticeBody('{$_base}');
      expect(absent, isNotNull);
      expect(absent!.ads, isNull);
      final AppNotice? off = parseAppNoticeBody('{$_base,"ads":null}');
      expect(off, AppNotice.defaults);
    });

    test('the four limits read as the server sends them', () {
      final AppNotice? on = parseAppNoticeBody(
        '{$_base,"ads":{"grace_games":2,"every_games":3,'
        '"gap_seconds":300,"daily":6}}',
      );
      expect(on!.ads, _limits);
    });

    test('a malformed ads value is off, never a null notice', () {
      for (final String bad in <String>[
        '"ads":true',
        '"ads":{}',
        '"ads":{"grace_games":2,"every_games":3,"gap_seconds":300}',
        '"ads":{"grace_games":2,"every_games":0,"gap_seconds":300,"daily":6}',
        '"ads":{"grace_games":-1,"every_games":3,"gap_seconds":300,"daily":6}',
        '"ads":{"grace_games":2,"every_games":3,"gap_seconds":300,"daily":0}',
        '"ads":{"grace_games":2,"every_games":3.5,"gap_seconds":300,"daily":6}',
        '"ads":{"grace_games":"2","every_games":3,"gap_seconds":300,"daily":6}',
      ]) {
        final AppNotice? notice = parseAppNoticeBody('{$_base,$bad}');
        expect(notice, isNotNull, reason: bad);
        expect(notice!.ads, isNull, reason: bad);
      }
    });

    test('the default service shows nothing and asks for nothing', () async {
      final AdService none = NoAdService();
      await none.prepare();
      expect(none.ready, isFalse);
      expect(none.privacyChoicesNeeded.value, isFalse);
      expect(await none.showInterstitial(), isFalse);
    });

    test('the build asks for Google\'s test unit unless one is passed', () {
      expect(kInterstitialUnitId, kTestInterstitialUnitId);
    });
  });

  group('home', () {
    late _FakeAds fake;

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      currentAppNotice.value = AppNotice.defaults;
      appNoticeFetcherOverride = () async => AppNotice.defaults;
      appFloorFetcherOverride = () async => 0;
      fake = _FakeAds();
      adService = fake;
    });

    tearDown(() {
      currentAppNotice.value = AppNotice.defaults;
      appNoticeFetcherOverride = null;
      appFloorFetcherOverride = null;
      adService = NoAdService();
    });

    testWidgets('switch off: the ad service is never started', (tester) async {
      await _mount(tester, AppNotice.defaults);
      expect(fake.prepares, 0);
      expect(find.byKey(_choicesKey), findsNothing);
    });

    testWidgets('switch on: home starts the ad service', (tester) async {
      await _mount(
        tester,
        const AppNotice(
          maintenance: false,
          chat: true,
          matching: true,
          computer: true,
          ads: _limits,
        ),
      );
      expect(fake.prepares, greaterThanOrEqualTo(1));
    });

    testWidgets('Privacy choices shows only when required, and opens the '
        'form', (tester) async {
      await _mount(tester, AppNotice.defaults);
      expect(find.byKey(_choicesKey), findsNothing);
      fake.choices.value = true;
      await tester.pump();
      expect(find.byKey(_choicesKey), findsOneWidget);
      expect(find.byTooltip('Privacy choices'), findsOneWidget);
      await tester.tap(find.byKey(_choicesKey));
      await tester.pump();
      expect(fake.choiceForms, 1);
      fake.choices.value = false;
      await tester.pump();
      expect(find.byKey(_choicesKey), findsNothing);
    });
  });
}
