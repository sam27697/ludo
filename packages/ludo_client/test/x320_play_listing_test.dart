// Order 800 (X320), part A: "Update on Google Play" opens the Play listing in
// the Play Store app itself, on the update card and on the home banner.
// Written from the order's ruling and its channel contract:
//
//   app.fayad.ludo/app, method openPlayListing, no arguments, answers true
//   (started), false (no Play app) or a platform error. false, null,
//   PlatformException and MissingPluginException each fall through to one
//   https launch. The market: address is never handed to url_launcher.
//
// No case injects a launcher: the default one is what is under test. The app
// channel is mocked, and url_launcher's platform instance is replaced by a
// recorder that accepts every address, as a phone with another store does for
// market:.
//
// Reproduce: flutter test test/x320_play_listing_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/app_build.dart' show appBuildChannel;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:ludo_client/src/update_required_view.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
// Already resolved through url_launcher; the pubspec stays as it is.
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'net/fake_transport.dart';

const String _webListing =
    'https://play.google.com/store/apps/details?id=app.fayad.ludo';

const Timeout _caseTimeout = Timeout(Duration(seconds: 30));

/// Records every address url_launcher is asked for and accepts it.
class _RecordingUrlLauncher extends UrlLauncherPlatform {
  final List<String> asked = <String>[];
  final Completer<void> firstAsk = Completer<void>();

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    asked.add(url);
    if (!firstAsk.isCompleted) {
      firstAsk.complete();
    }
    return true;
  }
}

/// What the platform side does when asked for openPlayListing.
enum _Answer { yes, no, nothing, platformError, missingPlugin }

/// The openPlayListing calls the app channel received.
final List<MethodCall> _playCalls = <MethodCall>[];

late _RecordingUrlLauncher _urls;

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

void _mockAppChannel(_Answer answer) {
  _messenger.setMockMethodCallHandler(appBuildChannel, (MethodCall call) async {
    switch (call.method) {
      case 'openPlayListing':
        _playCalls.add(call);
        switch (answer) {
          case _Answer.yes:
            return true;
          case _Answer.no:
            return false;
          case _Answer.nothing:
            return null;
          case _Answer.platformError:
            throw PlatformException(
              code: 'play_listing_unavailable',
              message: 'x320 seeded platform error',
            );
          case _Answer.missingPlugin:
            // The test messenger turns this into the empty reply a platform
            // side without the method sends.
            throw MissingPluginException('x320 seeded missing method');
        }
      case 'build':
        return 603;
      case 'micGranted':
      case 'micRationale':
      case 'hasMicrophone':
        return false;
      default:
        return null;
    }
  });
}

/// One place the player can tap to update.
class _Surface {
  const _Surface(this.name, this.button, this.mount);

  final String name;
  final Key button;
  final Future<void> Function(WidgetTester tester) mount;
}

Widget _app(Widget home) => MaterialApp(
  theme: buildAppTheme(),
  locale: const Locale('en'),
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const [
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void _usePhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _mountCard(WidgetTester tester) async {
  _usePhone(tester);
  await tester.pumpWidget(
    _app(Scaffold(body: UpdateRequiredView(onHome: () {}))),
  );
  await tester.pumpAndSettle();
}

/// Home below the floor (build 603, floor 610), with no updateLauncher.
Future<void> _mountHome(WidgetTester tester) async {
  _usePhone(tester);
  final List<RoomController> controllers = <RoomController>[];
  addTearDown(() {
    for (final RoomController controller in controllers) {
      controller.dispose();
    }
  });
  await tester.pumpWidget(
    _app(
      HomeScreen(
        onToggleLocale: () {},
        controllerFactory: () {
          final RoomController controller = RoomController(
            serverUrl: Uri.parse('wss://x320-play-listing.invalid/ws'),
            connect: (Uri url) async => FakeTransport(),
          );
          controllers.add(controller);
          return controller;
        },
        initialLinkReader: () => Future<Uri?>.value(),
        linkStream: () => const Stream<Uri>.empty(),
        appFloorFetcher: () async => 610,
        appBuildReader: () => 603,
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

const List<_Surface> _surfaces = <_Surface>[
  _Surface('update card', Key('update-required-store-button'), _mountCard),
  _Surface('home banner', Key('home-update-banner-button'), _mountHome),
];

Future<Finder> _button(WidgetTester tester, _Surface surface) async {
  await surface.mount(tester);
  final Finder button = find.byKey(surface.button);
  expect(
    button,
    findsOneWidget,
    reason: '${surface.name}: expected one ${surface.button} to tap',
  );
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  return button;
}

void _expectOnePlayCall(String scenario) {
  expect(
    _playCalls.length,
    1,
    reason:
        '$scenario: expected exactly one openPlayListing on '
        '${appBuildChannel.name}, got ${_playCalls.length}; url_launcher was '
        'asked for ${_urls.asked}',
  );
  expect(
    _playCalls.single.arguments,
    isNull,
    reason:
        '$scenario: openPlayListing takes no arguments, got '
        '${_playCalls.single.arguments}',
  );
}

void _expectWebListingOnce(String scenario) {
  expect(
    _urls.asked,
    <String>[_webListing],
    reason:
        '$scenario: expected url_launcher to be asked once, for $_webListing '
        'and nothing with market:, got ${_urls.asked} after '
        '${_playCalls.length} openPlayListing call(s)',
  );
}

Directory _findPackageRoot() {
  bool isLudoClient(Directory dir) {
    final File pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    return pubspec.existsSync() &&
        pubspec
            .readAsStringSync()
            .split('\n')
            .any((String line) => line.trim() == 'name: ludo_client');
  }

  Directory dir = Directory.current;
  while (true) {
    if (isLudoClient(dir)) {
      return dir;
    }
    final Directory nested = Directory(
      p.join(dir.path, 'packages', 'ludo_client'),
    );
    if (isLudoClient(nested)) {
      return nested;
    }
    if (dir.parent.path == dir.path) {
      throw StateError(
        'no ludo_client package root at or above ${Directory.current.path}',
      );
    }
    dir = dir.parent;
  }
}

/// MainActivity.kt without its whole-line comments, so that a comment cannot
/// stand in for the code.
String _mainActivityCode() {
  final File file = File(
    p.join(
      _findPackageRoot().path,
      'android',
      'app',
      'src',
      'main',
      'kotlin',
      'app',
      'fayad',
      'ludo',
      'MainActivity.kt',
    ),
  );
  return file
      .readAsLinesSync()
      .where((String line) {
        final String t = line.trimLeft();
        return !t.startsWith('//') && !t.startsWith('*') && !t.startsWith('/*');
      })
      .join('\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late UrlLauncherPlatform previousLauncher;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _playCalls.clear();
    previousLauncher = UrlLauncherPlatform.instance;
    _urls = _RecordingUrlLauncher();
    UrlLauncherPlatform.instance = _urls;
  });

  tearDown(() {
    UrlLauncherPlatform.instance = previousLauncher;
    _messenger.setMockMethodCallHandler(appBuildChannel, null);
  });

  for (final _Surface surface in _surfaces) {
    group(surface.name, () {
      testWidgets(
        'channel answers true: one openPlayListing, url_launcher not asked',
        (WidgetTester tester) async {
          final String scenario = '${surface.name}, openPlayListing -> true';
          _mockAppChannel(_Answer.yes);
          await tester.tap(await _button(tester, surface));
          await tester.pumpAndSettle();

          _expectOnePlayCall(scenario);
          expect(
            _urls.asked,
            isEmpty,
            reason:
                '$scenario: the Play Store app was started, expected no '
                'url_launcher request, got ${_urls.asked}',
          );
        },
        timeout: _caseTimeout,
      );

      for (final (String label, _Answer answer) in <(String, _Answer)>[
        ('false', _Answer.no),
        ('null', _Answer.nothing),
        ('PlatformException', _Answer.platformError),
        ('MissingPluginException', _Answer.missingPlugin),
      ]) {
        testWidgets(
          'channel answers $label: https listing asked once, no market:',
          (WidgetTester tester) async {
            final String scenario =
                '${surface.name}, openPlayListing -> $label';
            _mockAppChannel(answer);
            await tester.tap(await _button(tester, surface));
            await tester.pumpAndSettle();

            _expectWebListingOnce(scenario);
            _expectOnePlayCall(scenario);
            expect(
              tester.takeException(),
              isNull,
              reason: '$scenario: the tap let an exception escape',
            );
          },
          timeout: _caseTimeout,
        );
      }

      testWidgets(
        'channel has no handler: https listing asked once, no market:',
        (WidgetTester tester) async {
          final String scenario =
              '${surface.name}, no handler on ${appBuildChannel.name}';
          _messenger.setMockMethodCallHandler(appBuildChannel, null);
          final Finder button = await _button(tester, surface);
          // The empty reply of an unhandled channel only arrives in real
          // async, so the tap and the wait for the launch both run there.
          await tester.runAsync(() async {
            await tester.tap(button);
            await _urls.firstAsk.future.timeout(
              const Duration(seconds: 10),
              onTimeout: () {},
            );
          });
          await tester.pumpAndSettle();

          _expectWebListingOnce(scenario);
        },
        timeout: _caseTimeout,
      );
    });
  }

  group('MainActivity.kt', () {
    test('the app channel has an openPlayListing branch', () {
      final String code = _mainActivityCode();
      final int channel = code.indexOf('appChannelName)');
      final int branch = code.indexOf(RegExp(r'"openPlayListing"\s*->'));
      expect(
        channel,
        isNonNegative,
        reason: 'MainActivity.kt: expected a handler on appChannelName',
      );
      expect(
        branch,
        greaterThan(channel),
        reason:
            'MainActivity.kt: expected a "openPlayListing" -> branch in the '
            '${appBuildChannel.name} handler, found '
            '${branch < 0 ? 'none' : 'one outside it'}',
      );
    });

    test('the listing is opened in the Play Store package', () {
      expect(
        _mainActivityCode().contains('setPackage("com.android.vending")'),
        isTrue,
        reason:
            'MainActivity.kt: expected setPackage("com.android.vending") so no '
            'store chooser is shown, not found',
      );
    });

    test('the address is the market: listing of this app', () {
      expect(
        _mainActivityCode().contains('market://details?id=app.fayad.ludo'),
        isTrue,
        reason:
            'MainActivity.kt: expected market://details?id=app.fayad.ludo, '
            'not found',
      );
    });
  });
}
