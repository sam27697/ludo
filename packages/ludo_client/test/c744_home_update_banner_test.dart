// Proof of docs/PROTOCOL.md section 40 rules 2 to 6, the update floor on the
// home screen, written from the section and order 744's pinned interface, not
// from home_screen.dart. HomeScreen's `appFloorFetcher`, `appBuildReader` and
// `updateLauncher` parameters and the two banner keys do not exist on this
// branch, so this file does not compile here until order 744c is merged. That
// is expected.
//
// Every case mounts HomeScreen alone in a 360 x 640 view with fakes for the
// floor fetch, the build, the store launcher and the controller factory, over
// a mock SharedPreferences store (without one a widget test that joins hangs
// on CI, lesson 203). The fakes are this file's own: nothing touches the
// network, a platform channel or a real socket.
//
// Two rules of this project are kept:
//   - pumpAndSettle only runs while Home is the only route; after a tap that
//     can push a lobby every pump is bounded, and a request left armed is
//     flushed past RoomConnection's ten second timeout before the case ends;
//   - a case that says "builds no controller" is paired, in the same group,
//     with a control that builds one, so the absence is not vacuous.
//
// The "visibly disabled" half of rule 5 is asserted by behaviour (a tap opens
// no sheet and builds no controller); how the dimming is drawn is left to the
// implementation, because the section does not name a widget for it.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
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

const Key _bannerKey = Key('home-update-banner');
const Key _bannerButtonKey = Key('home-update-banner-button');
const Key _rejoinKey = Key('home-rejoin-button');

const String _testUrl = 'wss://c744-update-banner.invalid/ws';
const String _kCode = 'K7M2QP';
const int _kSeat = 2;
const String _kToken = 'tok-c744-seed-001';
const String _seatPrefsKey = 'session.seat';

final Uri _marketUri = Uri.parse('market://details?id=app.fayad.ludo');
final Uri _webUri = Uri.parse(
  'https://play.google.com/store/apps/details?id=app.fayad.ludo',
);

const String _enTitle = 'A new version is out';
const String _enBody = 'Update ProveFair Ludo to create or join a game.';
const String _arTitle = 'طلعت نسخة جديدة';
const String _arBody = 'حدّث ProveFair Ludo لتقدر تفتح غرفة أو تفوت على لعبة.';

/// Answers the floor from [answers] in order, repeating the last one when
/// they run out, and counts the calls.
class _FakeFloor {
  _FakeFloor(this.answers);

  final List<int?> answers;
  int calls = 0;

  Future<int?> call() async {
    final int index = calls < answers.length ? calls : answers.length - 1;
    calls += 1;
    return answers[index];
  }
}

/// A floor fetcher whose every answer is released by the test.
class _HeldFloor {
  final List<Completer<int?>> pending = <Completer<int?>>[];
  int get calls => pending.length;

  Future<int?> call() {
    final Completer<int?> completer = Completer<int?>();
    pending.add(completer);
    return completer.future;
  }
}

/// Records the urls handed to the launcher and answers them in order.
class _FakeLauncher {
  _FakeLauncher(this.answers);

  final List<bool> answers;
  final List<Uri> urls = <Uri>[];

  Future<bool> call(Uri url) async {
    final int index = urls.length < answers.length
        ? urls.length
        : answers.length - 1;
    urls.add(url);
    return answers[index];
  }
}

/// Builds a controller over a fresh FakeTransport on every call.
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

String _scenario(
  String name, {
  required String locale,
  int? floor,
  int? build,
  double textScale = 1.0,
}) =>
    'scenario "$name": locale $locale, floor $floor, build $build, '
    'text scale $textScale, view 360x640';

void _usePhone(WidgetTester tester, {double textScale = 1.0}) {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Widget _app({
  required Locale locale,
  required Future<int?> Function() fetcher,
  required int? build,
  required _CountingFactory factory,
  _FakeLauncher? launcher,
  Future<Uri?> Function() initialLink = _noLink,
  Stream<Uri> Function() linkStream = _noStream,
}) {
  return MaterialApp(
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
      initialLinkReader: initialLink,
      linkStream: linkStream,
      appFloorFetcher: fetcher,
      appBuildReader: () => build,
      updateLauncher: launcher?.call,
    ),
  );
}

Future<Uri?> _noLink() => Future<Uri?>.value();
Stream<Uri> _noStream() => const Stream<Uri>.empty();

/// Mounts [_app] and lets the first frame, the session load and the floor
/// answer settle. Home is the only route here, so pumpAndSettle is safe.
Future<void> _mount(
  WidgetTester tester, {
  required Locale locale,
  required Future<int?> Function() fetcher,
  required int? build,
  required _CountingFactory factory,
  _FakeLauncher? launcher,
  Future<Uri?> Function() initialLink = _noLink,
  Stream<Uri> Function() linkStream = _noStream,
  double textScale = 1.0,
}) async {
  _usePhone(tester, textScale: textScale);
  await tester.pumpWidget(
    _app(
      locale: locale,
      fetcher: fetcher,
      build: build,
      factory: factory,
      launcher: launcher,
      initialLink: initialLink,
      linkStream: linkStream,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pumpAndSettle();
}

/// The app coming back to the foreground. The binding starts in `resumed`, so
/// the app is sent away first, then back, one legal step at a time.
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

AppLocalizations _loc(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(Scaffold).first));

/// Gives a link join the time the real flow takes (install id read, then the
/// controller): 1.5 s of bounded 50 ms frames, so "built nothing" is measured
/// after a join would have started.
Future<void> _letLinkRun(WidgetTester tester) async {
  for (int i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Flushes a request a case left armed on purpose.
Future<void> _flushRequests(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 11));
  await tester.pump();
}

Future<void> _seedSeat() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  await prefs.setStringList(_seatPrefsKey, <String>[
    _kCode,
    _kSeat.toString(),
    _kToken,
  ]);
}

Future<List<String>?> _storedSeat() async {
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(_seatPrefsKey);
}

/// A tap on [key] after scrolling it into view, with a bounded pump. A
/// disabled control may swallow the hit test, so a miss is not a warning.
Future<void> _tapKey(WidgetTester tester, Key key) async {
  final Finder finder = find.byKey(key);
  expect(finder, findsOneWidget, reason: 'expected one $key on home');
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Gated tap on Random game with a name saved, so an empty name cannot be
/// the reason nothing opened.
Future<void> _expectCreateInert(
  WidgetTester tester,
  _CountingFactory factory,
  String scenario,
) async {
  await enterName(tester, 'Sam');
  await _tapKey(tester, homeRandomButtonKey);
  expect(
    find.byKey(const Key('queue-sheet')),
    findsNothing,
    reason:
        '$scenario: home-random-button opened the queue sheet while below '
        'the floor',
  );
  expect(
    factory.controllers,
    isEmpty,
    reason:
        '$scenario: home-random-button built ${factory.controllers.length} '
        'controller(s) while below the floor, expected none',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('banner shown below the floor (rule 5)', () {
    for (final (Locale locale, String title, String body)
        in <(Locale, String, String)>[
          (const Locale('en'), _enTitle, _enBody),
          (const Locale('ar'), _arTitle, _arBody),
        ]) {
      final String lang = locale.languageCode;

      testWidgets('floor 610 build 603 $lang: banner with the pinned title and '
          'body, inside 360x640 without scrolling, above the play buttons', (
        tester,
      ) async {
        final String scenario = _scenario(
          'banner-$lang',
          locale: lang,
          floor: 610,
          build: 603,
        );
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: locale,
          fetcher: _FakeFloor(<int?>[610]).call,
          build: 603,
          factory: factory,
        );

        final Finder banner = find.byKey(_bannerKey);
        expect(
          banner,
          findsOneWidget,
          reason: '$scenario: expected the update banner, found none',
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
        expect(
          _loc(tester).homeUpdateBannerTitle,
          title,
          reason: '$scenario: arb homeUpdateBannerTitle is not the pinned text',
        );
        expect(
          _loc(tester).homeUpdateBannerBody,
          body,
          reason: '$scenario: arb homeUpdateBannerBody is not the pinned text',
        );
        expect(
          find.descendant(
            of: find.byKey(_bannerButtonKey),
            matching: find.text(_loc(tester).updateRequiredStoreButton),
          ),
          findsOneWidget,
          reason:
              '$scenario: the banner button must reuse '
              'updateRequiredStoreButton',
        );

        const Rect view = Rect.fromLTWH(0, 0, 360, 640);
        for (final Key key in <Key>[_bannerKey, _bannerButtonKey]) {
          final Rect rect = tester.getRect(find.byKey(key));
          expect(
            view.contains(rect.topLeft) && view.contains(rect.bottomRight),
            isTrue,
            reason:
                '$scenario: $key must lie inside the 360x640 view with no '
                'scrolling, its rect is '
                '(${rect.left}, ${rect.top}, ${rect.right}, ${rect.bottom})',
          );
        }
        final double bannerTop = tester.getTopLeft(banner).dy;
        for (final Key other in <Key>[
          homeRandomButtonKey,
          homeFriendsButtonKey,
          homeComputerButtonKey,
        ]) {
          expect(
            bannerTop,
            lessThan(tester.getTopLeft(find.byKey(other)).dy),
            reason:
                '$scenario: the banner (top $bannerTop) must come before '
                '$other',
          );
        }
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    testWidgets('arabic banner is mirrored: its icon sits on the right of the '
        'title', (tester) async {
      const String scenario =
          'scenario "banner-mirror": locale ar, floor 610, '
          'build 603';
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('ar'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
      );

      final Finder icon = find.descendant(
        of: find.byKey(_bannerKey),
        matching: find.byType(Icon),
      );
      expect(
        icon,
        findsWidgets,
        reason:
            '$scenario: colour is never the only signal, the banner needs an '
            'icon',
      );
      final double iconCentre = tester.getCenter(icon.first).dx;
      final double titleCentre = tester
          .getCenter(
            find.descendant(
              of: find.byKey(_bannerKey),
              matching: find.text(_arTitle),
            ),
          )
          .dx;
      expect(
        iconCentre,
        greaterThan(titleCentre),
        reason:
            '$scenario: in Arabic the leading icon sits to the right of the '
            'title; icon x $iconCentre, title x $titleCentre',
      );
    });

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('text scale 2.0 $lang: no overflow exception, banner and its '
          'button still on screen horizontally', (tester) async {
        final String scenario = _scenario(
          'banner-2x-$lang',
          locale: lang,
          floor: 610,
          build: 603,
          textScale: 2.0,
        );
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          fetcher: _FakeFloor(<int?>[610]).call,
          build: 603,
          factory: factory,
          textScale: 2.0,
        );

        expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);
        final Object? exception = tester.takeException();
        expect(
          exception,
          isNull,
          reason: '$scenario: expected no layout exception, got $exception',
        );
        for (final Key key in <Key>[_bannerKey, _bannerButtonKey]) {
          final Rect rect = tester.getRect(find.byKey(key));
          expect(
            rect.left >= 0 && rect.right <= 360,
            isTrue,
            reason:
                '$scenario: $key spills sideways, rect '
                '(${rect.left}, ${rect.top}, ${rect.right}, ${rect.bottom})',
          );
        }
        expect(
          tester.getTopLeft(find.byKey(_bannerKey)).dy,
          lessThan(tester.getTopLeft(find.byKey(homeRandomButtonKey)).dy),
          reason: '$scenario: the banner must stay first at 2.0',
        );
      });
    }

    testWidgets('the banner is a live region and announces once when it '
        'appears, not again on an unchanged refetch', (tester) async {
      const String scenario =
          'scenario "banner-live": locale en, floors 0 then 610 then 610, '
          'build 603';
      final SemanticsHandle handle = tester.ensureSemantics();
      final List<String> said = <String>[];
      tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<
        dynamic
      >(SystemChannels.accessibility, (dynamic message) async {
        final Map<Object?, Object?> event = message as Map<Object?, Object?>;
        if (event['type'] == 'announce') {
          final Map<Object?, Object?> data =
              event['data'] as Map<Object?, Object?>;
          said.add(data['message'] as String);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              null,
            ),
      );
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[0, 610, 610]).call,
        build: 603,
        factory: factory,
      );
      expect(
        find.byKey(_bannerKey),
        findsNothing,
        reason: '$scenario: floor 0 first, expected no banner yet',
      );
      expect(
        said,
        isEmpty,
        reason: '$scenario: nothing to announce before the banner, said $said',
      );

      await _resumeApp(tester);
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);
      expect(
        said,
        hasLength(1),
        reason:
            '$scenario: expected exactly one announcement when the banner '
            'appears, said $said',
      );

      final List<SemanticsNode> live = <SemanticsNode>[];
      void walk(SemanticsNode node) {
        if (node.flagsCollection.isLiveRegion) {
          live.add(node);
        }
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
        live.any(
          (SemanticsNode n) =>
              n.label.contains(_enTitle) || n.label.contains(_enBody),
        ),
        isTrue,
        reason:
            '$scenario: expected a live-region semantics node carrying the '
            'banner text, live nodes: '
            '${live.map((SemanticsNode n) => n.label).toList()}',
      );

      await _resumeApp(tester);
      expect(
        said,
        hasLength(1),
        reason:
            '$scenario: a refetch that leaves the banner as it was must not '
            'announce it again, said $said',
      );
      handle.dispose();
    });
  });

  group('no banner when not below the floor (rules 3 and 4)', () {
    final List<(String, int? floor, int? build)> cases =
        <(String, int? floor, int? build)>[
          ('floor null', null, 603),
          ('floor 0', 0, 603),
          ('build 610 at floor 610', 610, 610),
          ('build 700 above floor 610', 610, 700),
        ];
    for (final (String name, int? floor, int? build) in cases) {
      testWidgets('$name: no banner and Create builds a controller', (
        tester,
      ) async {
        final String scenario = _scenario(
          name,
          locale: 'en',
          floor: floor,
          build: build,
        );
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: const Locale('en'),
          fetcher: _FakeFloor(<int?>[floor]).call,
          build: build,
          factory: factory,
        );

        expect(
          find.byKey(_bannerKey),
          findsNothing,
          reason: '$scenario: expected no banner',
        );
        await enterName(tester, 'Sam');
        await tapCreateRoom(tester);
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          factory.controllers,
          hasLength(1),
          reason:
              '$scenario: Create must build one controller when not below '
              'the floor, built ${factory.controllers.length}',
        );
        await _flushRequests(tester);
      });
    }

    testWidgets('a floor that never arrives (fetcher gives null) blocks '
        'nothing', (tester) async {
      final String scenario = _scenario(
        'never-learned',
        locale: 'en',
        floor: null,
        build: null,
      );
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[null]).call,
        build: null,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsNothing, reason: scenario);
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason: '$scenario: an unlearned floor blocks nothing (rule 3)',
      );
      await _flushRequests(tester);
    });
  });

  testWidgets('build null with floor 5: banner shown (an unknown build is '
      'below any floor above 0)', (tester) async {
    final String scenario = _scenario(
      'build-unknown',
      locale: 'en',
      floor: 5,
      build: null,
    );
    final _CountingFactory factory = _CountingFactory();
    addTearDown(factory.disposeAll);
    await _mount(
      tester,
      locale: const Locale('en'),
      fetcher: _FakeFloor(<int?>[5]).call,
      build: null,
      factory: factory,
    );

    expect(
      find.byKey(_bannerKey),
      findsOneWidget,
      reason: '$scenario: expected the banner, found none',
    );
    await _expectCreateInert(tester, factory, scenario);
  });

  group('gated controls are inert (rule 5)', () {
    for (final String lang in <String>['en', 'ar']) {
      testWidgets('$lang: create, join and rejoin taps build no controller '
          'and open nothing', (tester) async {
        final String scenario = _scenario(
          'inert-$lang',
          locale: lang,
          floor: 610,
          build: 603,
        );
        await _seedSeat();
        final _CountingFactory factory = _CountingFactory();
        addTearDown(factory.disposeAll);
        await _mount(
          tester,
          locale: Locale(lang),
          fetcher: _FakeFloor(<int?>[610]).call,
          build: 603,
          factory: factory,
        );
        expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);
        expect(
          find.byKey(_rejoinKey),
          findsOneWidget,
          reason:
              '$scenario: the rejoin button must stay on screen (disabled), '
              'the saved seat is kept',
        );

        await enterName(tester, 'Sam');

        await _tapKey(tester, homeRandomButtonKey);
        expect(
          find.byKey(const Key('queue-sheet')),
          findsNothing,
          reason: '$scenario: home-random-button opened the queue sheet',
        );
        await _tapKey(tester, homeFriendsButtonKey);
        expect(
          find.byKey(joinSheetKey),
          findsNothing,
          reason: '$scenario: home-friends-button opened the friends sheet',
        );
        await _tapKey(tester, homeComputerButtonKey);
        expect(
          find.byKey(const Key('queue-sheet')),
          findsNothing,
          reason: '$scenario: home-computer-button opened the computer sheet',
        );
        await _tapKey(tester, _rejoinKey);

        expect(
          factory.controllers,
          isEmpty,
          reason:
              '$scenario: taps built ${factory.controllers.length} '
              'controller(s) while below the floor, expected none',
        );
        expect(
          find.byKey(const Key('lobby-room-code')),
          findsNothing,
          reason: '$scenario: a lobby was pushed while below the floor',
        );
        expect(tester.takeException(), isNull, reason: scenario);
      });
    }

    testWidgets('the saved seat record survives every gated tap, byte for '
        'byte', (tester) async {
      final String scenario = _scenario(
        'seat-survives',
        locale: 'en',
        floor: 610,
        build: 603,
      );
      await _seedSeat();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
      );

      await enterName(tester, 'Sam');
      await _tapKey(tester, _rejoinKey);
      await _tapKey(tester, homeRandomButtonKey);
      await _tapKey(tester, homeFriendsButtonKey);
      await _tapKey(tester, homeComputerButtonKey);
      await tester.pump(const Duration(seconds: 1));

      expect(
        await _storedSeat(),
        <String>[_kCode, _kSeat.toString(), _kToken],
        reason:
            '$scenario: the gate must clear no seat record (section 40 rule '
            '5), the store now reads ${await _storedSeat()}',
      );
      expect(
        find.byKey(_rejoinKey),
        findsOneWidget,
        reason: '$scenario: the rejoin button must still be offered',
      );
    });

    testWidgets('after the floor drops, the same saved seat rejoins with a '
        'resume carrying its code and token', (tester) async {
      final String scenario = _scenario(
        'seat-rejoins-after',
        locale: 'en',
        floor: 610,
        build: 603,
      );
      await _seedSeat();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610, 0]).call,
        build: 603,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      await _resumeApp(tester);
      expect(
        find.byKey(_bannerKey),
        findsNothing,
        reason: '$scenario: floor 0 on resume must remove the banner',
      );
      await _tapKey(tester, _rejoinKey);

      expect(
        factory.controllers,
        hasLength(1),
        reason:
            '$scenario: rejoin after the gate lifted must build one '
            'controller, built ${factory.controllers.length}',
      );
      final List<String> sent = factory.transports.single.sentRaw;
      expect(
        sent.any((String s) => s.contains('"resume"') && s.contains(_kToken)),
        isTrue,
        reason:
            '$scenario: expected a resume frame with the stored token, sent '
            '$sent',
      );
      await _flushRequests(tester);
    });
  });

  group('the banner button opens the store (rule 5)', () {
    testWidgets('market refused: market first, then the https listing', (
      tester,
    ) async {
      const String scenario =
          'scenario "store-fallback": launcher answers false, false';
      final _FakeLauncher launcher = _FakeLauncher(<bool>[false, false]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
        launcher: launcher,
      );
      expect(
        launcher.urls,
        isEmpty,
        reason:
            '$scenario: nothing may open before the tap, saw ${launcher.urls}',
      );

      await _tapKey(tester, _bannerButtonKey);

      expect(
        launcher.urls,
        <Uri>[_marketUri, _webUri],
        reason:
            '$scenario: expected market:// then the https listing, in that '
            'order, got ${launcher.urls}',
      );
      expect(factory.controllers, isEmpty, reason: scenario);
    });

    testWidgets('market handled: only market is asked', (tester) async {
      const String scenario = 'scenario "store-market": launcher answers true';
      final _FakeLauncher launcher = _FakeLauncher(<bool>[true]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('ar'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
        launcher: launcher,
      );

      await _tapKey(tester, _bannerButtonKey);

      expect(
        launcher.urls,
        <Uri>[_marketUri],
        reason:
            '$scenario: expected only the market:// url, got ${launcher.urls}',
      );
    });

    testWidgets('two taps open the store twice, never a game', (tester) async {
      const String scenario = 'scenario "store-twice": launcher answers true';
      final _FakeLauncher launcher = _FakeLauncher(<bool>[true]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
        launcher: launcher,
      );

      await _tapKey(tester, _bannerButtonKey);
      await _tapKey(tester, _bannerButtonKey);

      expect(launcher.urls, <Uri>[
        _marketUri,
        _marketUri,
      ], reason: '$scenario: got ${launcher.urls}');
      expect(factory.controllers, isEmpty, reason: scenario);
    });
  });

  group('refetch on resume (rules 2, 3 and 6)', () {
    testWidgets('the first answer is asked for once at mount', (tester) async {
      const String scenario = 'scenario "one-ask": floors [0]';
      final _FakeFloor floor = _FakeFloor(<int?>[0]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(
        floor.calls,
        1,
        reason: '$scenario: expected one request at mount, saw ${floor.calls}',
      );
    });

    testWidgets('0 then 700 on resume: the banner appears and Create is '
        'inert', (tester) async {
      const String scenario =
          'scenario "resume-up": floors [0, 700], build 603';
      final _FakeFloor floor = _FakeFloor(<int?>[0, 700]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsNothing, reason: scenario);

      await _resumeApp(tester);

      expect(floor.calls, 2, reason: '$scenario: expected a refetch on resume');
      expect(
        find.byKey(_bannerKey),
        findsOneWidget,
        reason: '$scenario: expected the banner after the floor rose to 700',
      );
      await _expectCreateInert(tester, factory, scenario);
    });

    testWidgets('700 then 0 on resume: the banner goes and Create works', (
      tester,
    ) async {
      const String scenario =
          'scenario "resume-down": floors [700, 0], build 603';
      final _FakeFloor floor = _FakeFloor(<int?>[700, 0]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      await _resumeApp(tester);

      expect(
        find.byKey(_bannerKey),
        findsNothing,
        reason: '$scenario: expected the banner gone once the floor is 0',
      );
      await enterName(tester, 'Sam');
      await tapCreateRoom(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        factory.controllers,
        hasLength(1),
        reason:
            '$scenario: Create must work at once after the gate lifts, '
            'built ${factory.controllers.length}',
      );
      await _flushRequests(tester);
    });

    testWidgets('700 then 610 on resume with build 610: the gate lifts', (
      tester,
    ) async {
      const String scenario =
          'scenario "resume-equal": floors [700, 610], build 610';
      final _FakeFloor floor = _FakeFloor(<int?>[700, 610]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 610,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      await _resumeApp(tester);

      expect(
        find.byKey(_bannerKey),
        findsNothing,
        reason: '$scenario: a floor equal to the build is not below it',
      );
    });

    testWidgets('700 then null on resume: the known floor stays, the banner '
        'stays and Create stays inert', (tester) async {
      const String scenario =
          'scenario "resume-null": floors [700, null], build 603';
      final _FakeFloor floor = _FakeFloor(<int?>[700, null]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      await _resumeApp(tester);

      expect(floor.calls, 2, reason: '$scenario: expected a refetch');
      expect(
        find.byKey(_bannerKey),
        findsOneWidget,
        reason:
            '$scenario: a request that gives no floor changes nothing '
            '(rule 3), the banner must stay',
      );
      await _expectCreateInert(tester, factory, scenario);
    });

    testWidgets('null then 700: an unlearned floor blocks nothing until it is '
        'learned', (tester) async {
      const String scenario =
          'scenario "null-then-700": floors [null, 700], build 603';
      final _FakeFloor floor = _FakeFloor(<int?>[null, 700]);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(find.byKey(_bannerKey), findsNothing, reason: scenario);

      await _resumeApp(tester);

      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);
    });

    testWidgets('a resume while a request is in flight starts none; the '
        'late answer still lands', (tester) async {
      const String scenario = 'scenario "in-flight": one held fetch, build 603';
      final _HeldFloor floor = _HeldFloor();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      expect(floor.calls, 1, reason: '$scenario: one request at mount');

      await _resumeApp(tester);
      await _resumeApp(tester);
      expect(
        floor.calls,
        1,
        reason:
            '$scenario: a resume while a request is in flight must start '
            'none, saw ${floor.calls}',
      );

      floor.pending.first.complete(700);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      await _resumeApp(tester);
      expect(
        floor.calls,
        2,
        reason:
            '$scenario: once the first answer is in, the next resume asks '
            'again, saw ${floor.calls}',
      );
      floor.pending.last.complete(null);
      await tester.pump();
    });

    testWidgets('an answer that lands after dispose changes nothing and '
        'throws nothing', (tester) async {
      const String scenario = 'scenario "late-after-dispose": held fetch';
      final _HeldFloor floor = _HeldFloor();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: floor.call,
        build: 603,
        factory: factory,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      floor.pending.first.complete(700);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final Object? exception = tester.takeException();
      expect(
        exception,
        isNull,
        reason: '$scenario: a late answer after dispose threw $exception',
      );
    });
  });

  group('room links while below the floor (rule 5)', () {
    const String link = 'https://ludo.provefair.app/r/t5k2q9a-x7m3pd';

    testWidgets('control: floor 0 with a stored name, a warm link joins and '
        'builds a controller', (tester) async {
      const String scenario =
          'scenario "link-control": floor 0, stored name Sam, warm link';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'session.lastName': 'Sam',
      });
      final StreamController<Uri> links = StreamController<Uri>.broadcast();
      addTearDown(links.close);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[0]).call,
        build: 603,
        factory: factory,
        linkStream: () => links.stream,
      );

      links.add(Uri.parse(link));
      await _letLinkRun(tester);
      if (factory.controllers.isEmpty) {
        await submitName(tester, 'Sam');
        await _letLinkRun(tester);
      }

      expect(
        factory.controllers,
        hasLength(1),
        reason:
            '$scenario: an ungated link must build one controller, built '
            '${factory.controllers.length}',
      );
      await _flushRequests(tester);
    });

    testWidgets('warm link while below: no controller, the banner stays, even '
        'after a name is submitted', (tester) async {
      const String scenario =
          'scenario "link-warm": floor 610, build 603, stored name Sam';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'session.lastName': 'Sam',
      });
      final StreamController<Uri> links = StreamController<Uri>.broadcast();
      addTearDown(links.close);
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
        linkStream: () => links.stream,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      links.add(Uri.parse(link));
      await _letLinkRun(tester);
      await submitName(tester, 'Sam');
      await _letLinkRun(tester);

      expect(
        factory.controllers,
        isEmpty,
        reason:
            '$scenario: a room link below the floor must open no socket, '
            'built ${factory.controllers.length} controller(s)',
      );
      expect(
        find.byKey(_bannerKey),
        findsOneWidget,
        reason: '$scenario: the banner must stay',
      );
      expect(tester.takeException(), isNull, reason: scenario);
    });

    testWidgets('cold-start link that arrives after the floor is known: no '
        'controller, the banner stays', (tester) async {
      const String scenario =
          'scenario "link-cold": floor 610, build 603, stored name Sam, '
          'initial link released after the banner shows';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'session.lastName': 'Sam',
      });
      final Completer<Uri?> release = Completer<Uri?>();
      final _CountingFactory factory = _CountingFactory();
      addTearDown(factory.disposeAll);
      await _mount(
        tester,
        locale: const Locale('en'),
        fetcher: _FakeFloor(<int?>[610]).call,
        build: 603,
        factory: factory,
        initialLink: () => release.future,
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);

      release.complete(Uri.parse(link));
      await _letLinkRun(tester);
      await submitName(tester, 'Sam');
      await _letLinkRun(tester);

      expect(
        factory.controllers,
        isEmpty,
        reason:
            '$scenario: a cold-start room link below the floor must open no '
            'socket, built ${factory.controllers.length} controller(s)',
      );
      expect(find.byKey(_bannerKey), findsOneWidget, reason: scenario);
      expect(tester.takeException(), isNull, reason: scenario);
    });
  });
}
