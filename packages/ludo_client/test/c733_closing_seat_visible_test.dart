// Order 733t: the own seat stays in sight while the lobby is closing or the
// host was asked to start (X244, doctrine P3).
//
// Spec, from work/ludo/orders/733-x244-host-seat-under-banner.md:
//   While the lobby is closing for anyone, or while the start-asked notice is
//   up for the host, the room-code block folds into the one-row code strip
//   (code, copy code, share, each target 48 dp) and the seats take the height
//   that frees. With the banner and the notice both gone the full block is
//   back.
//
// A real RoomController over FakeTransport, a real LobbyScreen, frames pushed
// one by one. No random inputs: a scenario is named by its test name, and
// every failure carries that name, the frames pushed, the frames sent and the
// exact command to replay it:
//   cd packages/ludo_client && flutter test test/c733_closing_seat_visible_test.dart \
//     --plain-name '<test name>'

import 'dart:convert';

import 'package:flutter/gestures.dart'
    show HitTestEntry, HitTestResult, HitTestTarget;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart' hide testWidgets;
import 'package:flutter_test/flutter_test.dart' as ft show testWidgets;
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/knock_bar.dart' show ApprovalSwitch;
import 'package:ludo_client/src/lobby_closing_banner.dart' show AskStartControl;
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c733_closing_seat_visible_test.dart';
const String _code = 'K7M2QP';
const Key _bannerKey = Key('lobby-closing-banner');
const Key _noticeKey = Key('lobby-start-asked-notice');
const Key _askResultKey = Key('lobby-ask-start-result');
const Key _roomCodeKey = Key('lobby-room-code');
const Key _copyCodeKey = Key('lobby-copy-code-button');
const Key _shareKey = Key('lobby-share-button');
const Key _copyLinkKey = Key('lobby-copy-link-button');

int _idSeq = 0;
String _frame(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c733-srv-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

Map<String, Object?> _roomJson({required int seq, required int seated}) =>
    <String, Object?>{
      'code': _code,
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
        for (int s = 0; s < seated; s++)
          <String, Object?>{
            'seat': s,
            'name': s == 0 ? 'Sam' : (s == 1 ? 'Bob' : 'Guest$s'),
            'connected': true,
            'tokens': const <int>[-1, -1, -1, -1],
            'client_seed': null,
            'seed_origin': null,
            'via': s == 0 ? 'host' : 'link',
          },
      ],
      'turn': null,
      'winner': null,
      'seq': seq,
      'open': false,
    };

class _Recording implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];
  @override
  void play(FeedbackCue cue) => played.add(cue);
}

class _Connector {
  _Connector(this.transport);
  final FakeTransport transport;
  bool used = false;
  Future<WireTransport> call(Uri url) async {
    if (used) {
      throw StateError('c733 rig: a second connect was not expected');
    }
    used = true;
    return transport;
  }
}

class _Clock {
  _Clock(this.now);
  DateTime now;
  DateTime call() => now;
}

final List<RoomController> _owned = <RoomController>[];

void testWidgets(
  String description,
  Future<void> Function(WidgetTester tester) body,
) {
  ft.testWidgets(description, (WidgetTester tester) async {
    _owned.clear();
    try {
      await body(tester);
    } finally {
      for (final RoomController c in _owned) {
        c.dispose();
      }
      _owned.clear();
      await tester.pump(const Duration(seconds: 11));
    }
  });
}

class _Rig {
  _Rig._(
    this.name,
    this.tester,
    this.controller,
    this.transport,
    this.host,
    this.seated,
  );

  final String name;
  final WidgetTester tester;
  final RoomController controller;
  final FakeTransport transport;
  final bool host;
  final int seated;
  final List<String> pushed = <String>[];
  int seq = 1;

  String get why =>
      'scenario "$name"; pushed ${pushed.join(' | ')}; sent '
      '${transport.sentRaw.map((String r) => _decode(r)['t']).toList()}. '
      'reproduce: cd packages/ludo_client && flutter test test/$_file '
      "--plain-name '$name'";

  static Future<_Rig> open_(
    WidgetTester tester,
    String name, {
    required bool host,
    required Locale locale,
    required Size size,
    bool insets = false,
    int seated = 2,
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = Size(size.width * 3, size.height * 3);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    if (insets) {
      // Nexus 5 profile: 24 dp status bar, 48 dp navigation bar, physical x3.
      const FakeViewPadding bars = FakeViewPadding(top: 72, bottom: 144);
      tester.view.padding = bars;
      tester.view.viewPadding = bars;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
    }
    final FakeTransport transport = FakeTransport();
    final _Connector connector = _Connector(transport);
    final _Clock clock = _Clock(DateTime.utc(2026, 12, 1, 9));
    final RoomController controller = RoomController(
      serverUrl: Uri.parse('wss://c733.invalid/ws'),
      connect: connector.call,
      autoReconnectDelays: const <Duration>[],
      clock: clock.call,
    );
    _owned.add(controller);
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
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: FeedbackScope(
          settings: FeedbackSettings.forTest(),
          service: _Recording(),
          child: LobbyScreen(
            controller: controller,
            action: host ? LobbyAction.create : LobbyAction.join,
            code: host ? null : _code,
            playerName: host ? 'Sam' : 'Bob',
            players: 4,
            open: false,
          ),
        ),
      ),
    );
    await tester.pump();
    final _Rig r = _Rig._(name, tester, controller, transport, host, seated);
    final String reqId = _decode(transport.sentRaw.last)['id']! as String;
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': host ? 0 : 1,
        'seat_token': 'tok-c733-001',
      }),
    );
    transport.pushText(
      _frame(
        'room',
        _roomJson(seq: r.seq, seated: seated),
        re: reqId,
      ),
    );
    r.pushed.add('seat_assigned + room($seated of 4 seated)');
    await tester.pump();
    await tester.pump();
    expect(
      controller.phase,
      RoomPhase.connected,
      reason: 'fixture: expected connected. ${r.why}',
    );
    return r;
  }

  Future<void> push(
    String type,
    Map<String, Object?> data, {
    String? re,
  }) async {
    pushed.add('$type${jsonEncode(data)}${re == null ? '' : ' (re)'}');
    transport.pushText(_frame(type, data, re: re));
    await tester.pump();
    await tester.pump();
  }

  /// Lets the banner's and the notice's AnimatedSize finish (280 ms each).
  /// Not pumpAndSettle: the banner's second ticker never goes idle.
  Future<void> settle() => tester.pump(const Duration(seconds: 1));

  Future<void> closing() async {
    await push('lobby_closing', <String, Object?>{'closes_in_s': 120});
    expect(
      find.byKey(_bannerKey),
      findsOneWidget,
      reason: 'fixture: the closing banner is not up. $why',
    );
    await settle();
  }

  Future<void> startAsked() async {
    await push('start_asked', <String, Object?>{'seat': 1, 'name': 'Zaidx'});
    expect(
      find.byKey(_noticeKey),
      findsOneWidget,
      reason: 'fixture: the start-asked notice is not up. $why',
    );
    await settle();
  }

  /// The guest asks once, the server answers with a cooldown of 60 s.
  Future<void> askAndCooldown() async {
    final Finder ask = find.descendant(
      of: find.byType(AskStartControl),
      matching: find.byKey(const Key('lobby-ask-start-button')),
    );
    expect(ask, findsOneWidget, reason: 'fixture: no Ask button. $why');
    pushed.add('<tap ask>');
    await tester.tap(ask);
    await tester.pump();
    final String id =
        _decode(
              transport.sentRaw.lastWhere(
                (String s) => _decode(s)['t'] == 'ask_start',
              ),
            )['id']!
            as String;
    await push('ask_start_ok', <String, Object?>{
      'delivered': true,
      'next_in_s': 60,
    }, re: id);
    expect(
      find.byKey(_askResultKey),
      findsOneWidget,
      reason: 'fixture: the ask result line is not showing. $why',
    );
    await settle();
  }

  /// The one path the controller clears the deadline by while the lobby stays
  /// a lobby: a rematch answer for a room that is still in LOBBY (the same
  /// reducer test/c727_controller_lobby_closing_test.dart drives).
  Future<void> serverAnswersRematch() async {
    final Future<void> done = controller.rematch();
    await tester.pump();
    await tester.pump();
    final String id = _decode(transport.sentRaw.last)['id']! as String;
    seq += 1;
    pushed.add('<rematch answer room seq $seq>');
    transport.pushText(
      _frame(
        'room',
        _roomJson(seq: seq, seated: seated),
        re: id,
      ),
    );
    await tester.pump();
    await tester.pump();
    await done;
  }

  Finder get ownSeatFinder => find.byKey(Key('lobby-seat-${host ? 0 : 1}'));

  Rect viewport() {
    final Finder sc = find
        .ancestor(of: ownSeatFinder, matching: find.byType(Scrollable))
        .first;
    return tester.getRect(sc);
  }
}

/// The app's own faces, as test/header_fits_test.dart loads them.
Future<void> _loadAppFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  final FontLoader notoSansArabic = FontLoader('Noto Sans Arabic');
  for (final String asset in const <String>[
    'fonts/NotoSansArabic-Regular.ttf',
    'fonts/NotoSansArabic-Bold.ttf',
  ]) {
    notoSansArabic.addFont(rootBundle.load(asset));
  }
  await notoSansArabic.load();
}

void _expectInside(_Rig r, String state) {
  final Finder own = r.ownSeatFinder;
  expect(
    own,
    findsOneWidget,
    reason: 'expected the own seat card on screen ($state). ${r.why}',
  );
  final Rect seat = r.tester.getRect(own);
  final Rect view = r.viewport();
  const double eps = 0.5;
  final bool inside =
      seat.left >= view.left - eps &&
      seat.right <= view.right + eps &&
      seat.top >= view.top - eps &&
      seat.bottom <= view.bottom + eps;
  expect(
    inside,
    isTrue,
    reason:
        'expected the own seat card fully inside the scroll viewport at '
        'offset 0 ($state); seat $seat, viewport $view. ${r.why}',
  );
  expect(r.tester.takeException(), isNull, reason: r.why);
}

/// True when a tap at the centre of [f] lands on [f] or something inside it.
bool _hitTestable(WidgetTester tester, Finder f) {
  final RenderObject target = tester.renderObject(f);
  final Offset at = tester.getCenter(f);
  final HitTestResult result = tester.hitTestOnBinding(at);
  for (final HitTestEntry e in result.path) {
    final HitTestTarget t = e.target;
    if (t is! RenderObject) {
      continue;
    }
    RenderObject? cur = t;
    while (cur != null) {
      if (identical(cur, target)) {
        return true;
      }
      cur = cur.parent;
    }
  }
  return false;
}

void main() {
  late String install;
  setUpAll(_loadAppFonts);
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    install = await installId();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kInstallIdKey: install,
    });
  });

  final List<(String, Locale)> locales = <(String, Locale)>[
    ('en', const Locale('en')),
    ('ar', const Locale('ar')),
  ];
  final List<(String, Size, bool)> sizes = <(String, Size, bool)>[
    ('360x616', const Size(360, 616), false),
    ('360x640', const Size(360, 640), false),
    ('320x640', const Size(320, 640), false),
    ('360x616 nexus5 insets', const Size(360, 616), true),
    ('360x640 nexus5 insets', const Size(360, 640), true),
    ('320x640 nexus5 insets', const Size(320, 640), true),
  ];

  for (final (String tag, Locale locale) in locales) {
    for (final (String sz, Size size, bool inset) in sizes) {
      final String at = '[$tag $sz]';

      testWidgets(
        'case 1 host, 2 seats, closing and asked: own seat inside $at',
        (WidgetTester tester) async {
          final String name =
              'case 1 host, 2 seats, closing and asked: own seat inside $at';
          final _Rig h = await _Rig.open_(
            tester,
            name,
            host: true,
            locale: locale,
            size: size,
            insets: inset,
          );
          await h.closing();
          await h.startAsked();
          _expectInside(h, 'host, 2 seats, banner and notice, $sz $tag');
        },
      );

      testWidgets(
        'case 2 host, 4 seats, closing and asked: own seat inside $at',
        (WidgetTester tester) async {
          final String name =
              'case 2 host, 4 seats, closing and asked: own seat inside $at';
          final _Rig h = await _Rig.open_(
            tester,
            name,
            host: true,
            locale: locale,
            size: size,
            insets: inset,
            seated: 4,
          );
          await h.closing();
          await h.startAsked();
          _expectInside(h, 'host, 4 seats, banner and notice, $sz $tag');
        },
      );

      testWidgets('case 3 host, 2 seats, closing only: own seat inside $at', (
        WidgetTester tester,
      ) async {
        final String name =
            'case 3 host, 2 seats, closing only: own seat inside $at';
        final _Rig h = await _Rig.open_(
          tester,
          name,
          host: true,
          locale: locale,
          size: size,
          insets: inset,
        );
        await h.closing();
        _expectInside(h, 'host, 2 seats, banner only, $sz $tag');
      });

      testWidgets(
        'case 4 guest, closing, ask and cooldown: own seat inside $at',
        (WidgetTester tester) async {
          final String name =
              'case 4 guest, closing, ask and cooldown: own seat inside $at';
          final _Rig g = await _Rig.open_(
            tester,
            name,
            host: false,
            locale: locale,
            size: size,
            insets: inset,
          );
          await g.closing();
          await g.askAndCooldown();
          _expectInside(g, 'guest, banner, cooldown and result line, $sz $tag');
        },
      );

      for (final bool host in <bool>[true, false]) {
        final String who = host ? 'host' : 'guest';
        testWidgets(
          'case 5 $who folded: code, copy and share stay reachable $at',
          (WidgetTester tester) async {
            final String name =
                'case 5 $who folded: code, copy and share stay reachable $at';
            final _Rig r = await _Rig.open_(
              tester,
              name,
              host: host,
              locale: locale,
              size: size,
              insets: inset,
            );
            await r.closing();
            if (host) {
              await r.startAsked();
            }
            final String state =
                '$who, banner${host ? ' and notice' : ''}, '
                '$sz $tag';
            final Rect screen = Offset.zero & size;
            for (final (String what, Key key) in <(String, Key)>[
              ('room code', _roomCodeKey),
              ('copy code button', _copyCodeKey),
              ('share button', _shareKey),
            ]) {
              final Finder f = find.byKey(key);
              expect(
                f,
                findsOneWidget,
                reason:
                    'expected the $what ($key) on screen ($state). ${r.why}',
              );
              final Rect rect = tester.getRect(f);
              expect(
                screen.contains(rect.center),
                isTrue,
                reason:
                    'the $what centre ${rect.center} is off the $size screen '
                    '($state). ${r.why}',
              );
              expect(
                _hitTestable(tester, f),
                isTrue,
                reason:
                    'a tap at the $what centre ${rect.center} does not reach '
                    'it ($state). ${r.why}',
              );
              expect(
                rect.width,
                greaterThanOrEqualTo(48),
                reason: 'the $what is $rect, under 48 wide ($state). ${r.why}',
              );
              if (key != _roomCodeKey) {
                expect(
                  rect.height,
                  greaterThanOrEqualTo(48),
                  reason:
                      'the $what is $rect, under 48 tall ($state). ${r.why}',
                );
              }
            }
            expect(
              find.byKey(_copyLinkKey),
              findsNothing,
              reason:
                  'expected the full code block folded into the one-row '
                  'strip (no copy-link button) ($state). ${r.why}',
            );
            expect(
              tester.widget<Text>(find.byKey(_roomCodeKey)).data,
              _code,
              reason:
                  'the room code text is not the room code ($state). '
                  '${r.why}',
            );
            expect(tester.takeException(), isNull, reason: r.why);
          },
        );
      }

      testWidgets('case 6 host restore: full block returns $at', (
        WidgetTester tester,
      ) async {
        final String name = 'case 6 host restore: full block returns $at';
        final _Rig h = await _Rig.open_(
          tester,
          name,
          host: true,
          locale: locale,
          size: size,
          insets: inset,
        );
        // Control inside the case: before the banner the full block is up.
        expect(
          find.byKey(_copyLinkKey),
          findsOneWidget,
          reason: 'fixture: no copy-link button before the banner. ${h.why}',
        );
        await h.closing();
        await h.startAsked();
        expect(
          h.controller.lobbyClosesAt,
          isNotNull,
          reason: 'fixture: the controller holds no deadline. ${h.why}',
        );
        expect(
          find.byKey(_copyLinkKey),
          findsNothing,
          reason:
              'expected the code block folded while the banner and notice '
              'are up (no copy-link button), so the restore means '
              'something ($sz $tag). ${h.why}',
        );
        await h.serverAnswersRematch();
        expect(
          h.controller.lobbyClosesAt,
          isNull,
          reason: 'fixture: the deadline was not cleared. ${h.why}',
        );
        await tester.pump(kStartAskedNoticeHold + const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(_bannerKey),
          findsNothing,
          reason: 'fixture: the banner is still up. ${h.why}',
        );
        expect(
          find.byKey(_noticeKey),
          findsNothing,
          reason: 'fixture: the notice is still up after the hold. ${h.why}',
        );
        expect(
          find.byKey(_copyLinkKey),
          findsOneWidget,
          reason:
              'expected the copy-link button back once banner and notice are '
              'gone (restore, $sz $tag). ${h.why}',
        );
        expect(
          find.byType(ApprovalSwitch),
          findsOneWidget,
          reason:
              'expected the host door switch back once banner and notice are '
              'gone (restore, $sz $tag). ${h.why}',
        );
        expect(tester.takeException(), isNull, reason: h.why);
      });

      for (final bool host in <bool>[true, false]) {
        final String who = host ? 'host' : 'guest';
        testWidgets(
          'case 7 control $who, no banner, no notice, no knocks $at',
          (WidgetTester tester) async {
            final String name =
                'case 7 control $who, no banner, no notice, no knocks $at';
            final _Rig r = await _Rig.open_(
              tester,
              name,
              host: host,
              locale: locale,
              size: size,
              insets: inset,
            );
            expect(
              find.byKey(_copyLinkKey),
              findsOneWidget,
              reason:
                  'expected the full block (copy-link button) with nothing '
                  'closing ($who, $sz $tag). ${r.why}',
            );
            expect(tester.takeException(), isNull, reason: r.why);
          },
        );
      }
    }

    testWidgets(
      'case 8 host, closing and asked, text scale 1.6 [$tag 360x640]',
      (WidgetTester tester) async {
        final String name =
            'case 8 host, closing and asked, text scale 1.6 [$tag 360x640]';
        final _Rig h = await _Rig.open_(
          tester,
          name,
          host: true,
          locale: locale,
          size: const Size(360, 640),
          textScale: 1.6,
        );
        await h.closing();
        await h.startAsked();
        expect(
          tester.takeException(),
          isNull,
          reason: 'expected no exception at text scale 1.6. ${h.why}',
        );
      },
    );
  }
}
