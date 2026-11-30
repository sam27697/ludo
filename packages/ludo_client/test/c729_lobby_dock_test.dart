// Order 729t: the lobby's docked controls, from the contract of order 729
// (work/ludo/orders/729-lobby-dock-and-notice-client.md, items 1 to 4).
//
//   X242  the host's start-asked notice is a calm status card, not a button
//         lookalike: paperElevated surface, low elevation, a bell in the
//         action colour, ink text, nothing tappable inside it.
//   X243  the guest dock is short: Ask and Join sit side by side when both
//         labels fit and stack above 48 dp targets when they do not.
//   X237  the host dock folds a fill refusal into the fill control's slot.
//   Own seat: the viewer's own seat card is inside the scroll viewport at
//         offset 0 in the tall states.
//
// A real RoomController over FakeTransport, a real LobbyScreen, frames pushed
// one by one. The dock is found by Key('lobby-dock'), which the contract adds.
// There are no random inputs: a scenario is named by its test name, and every
// failure carries that name, the frames pushed, the frames sent and the exact
// command to replay it:
//   cd packages/ludo_client && flutter test test/c729_lobby_dock_test.dart \
//     --plain-name '<test name>'

import 'dart:convert';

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
import 'package:ludo_client/src/lobby_closing_banner.dart' show AskStartControl;
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show LudoColors, buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c729_lobby_dock_test.dart';
const String _code = 'K7M2QP';
const Key _dockKey = Key('lobby-dock');
const Key _noticeKey = Key('lobby-start-asked-notice');
const Key _fillKey = Key('lobby-fill-computer');
const Key _fillErrorKey = Key('lobby-fill-computer-error');
const Key _joinKey = Key('lobby-join-another-button');
const Key _askResultKey = Key('lobby-ask-start-result');
const Key _startWithPresentKey = Key('lobby-start-with-present-button');

int _idSeq = 0;
String _frame(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c729-srv-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

Map<String, Object?> _roomJson({
  required int seq,
  required bool open,
  required bool host,
}) => <String, Object?>{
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
    for (final int s in <int>[0, 1])
      <String, Object?>{
        'seat': s,
        'name': s == 0 ? 'Sam' : 'Bob',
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
  'open': open,
  if (open && host) 'fill_ms': 0,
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
      throw StateError('c729 rig: a second connect was not expected');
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
    this.clock,
    this.locale,
    this.host,
    this.open,
  );

  final String name;
  final WidgetTester tester;
  final RoomController controller;
  final FakeTransport transport;
  final _Clock clock;
  final Locale locale;
  final bool host;
  final bool open;
  final List<String> pushed = <String>[];
  int seq = 1;

  AppLocalizations get loc => lookupAppLocalizations(locale);

  String get why =>
      'scenario "$name"; pushed ${pushed.join(' | ')}; sent '
      '${transport.sentRaw.map((String r) => _decode(r)['t']).toList()}. '
      "reproduce: cd packages/ludo_client && flutter test test/$_file "
      "--plain-name '$name'";

  static Future<_Rig> open_(
    WidgetTester tester,
    String name, {
    required bool host,
    required Locale locale,
    required Size size,
    double textScale = 1.0,
    bool open = false,
  }) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = Size(size.width * 3, size.height * 3);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final FakeTransport transport = FakeTransport();
    final _Connector connector = _Connector(transport);
    final _Clock clock = _Clock(DateTime.utc(2026, 11, 29, 9));
    final RoomController controller = RoomController(
      serverUrl: Uri.parse('wss://c729.invalid/ws'),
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
            open: host && open,
          ),
        ),
      ),
    );
    await tester.pump();
    final _Rig r = _Rig._(
      name,
      tester,
      controller,
      transport,
      clock,
      locale,
      host,
      open,
    );
    final String reqId = _decode(transport.sentRaw.last)['id']! as String;
    transport.pushText(
      _frame('seat_assigned', <String, Object?>{
        'seat': host ? 0 : 1,
        'seat_token': 'tok-c729-001',
      }),
    );
    transport.pushText(
      _frame(
        'room',
        _roomJson(seq: r.seq, open: host && open, host: host),
        re: reqId,
      ),
    );
    r.pushed.add('seat_assigned + room(2 of 4 seated, open ${host && open})');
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

  String _idOfLast(String type) =>
      _decode(
            transport.sentRaw.lastWhere((String s) => _decode(s)['t'] == type),
          )['id']!
          as String;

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
    await push('ask_start_ok', <String, Object?>{
      'delivered': true,
      'next_in_s': 60,
    }, re: _idOfLast('ask_start'));
    expect(
      find.byKey(_askResultKey),
      findsOneWidget,
      reason: 'fixture: the ask result line is not showing. $why',
    );
  }

  /// The host taps the fill control and the server refuses.
  Future<void> fillRefusal() async {
    expect(
      find.byKey(_fillKey),
      findsOneWidget,
      reason: 'fixture: the fill control is not offered. $why',
    );
    pushed.add('<tap fill>');
    await tester.tap(find.byKey(_fillKey), warnIfMissed: false);
    await tester.pump();
    await tester.pump();
    await push('error', <String, Object?>{
      'code': 'WRONG_PHASE',
      'message': 'not yet',
    }, re: _idOfLast('fill_computer'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(_fillErrorKey),
      findsOneWidget,
      reason: 'fixture: the fill refusal is not showing. $why',
    );
  }

  Future<void> startAsked() =>
      push('start_asked', <String, Object?>{'seat': 1, 'name': 'Zaidx'});

  Rect dock() {
    expect(
      find.byKey(_dockKey),
      findsOneWidget,
      reason:
          'expected exactly one widget with Key(lobby-dock), the decorated '
          'box that wraps the docked controls (contract item 4); found '
          '${find.byKey(_dockKey).evaluate().length}. $why',
    );
    return tester.getRect(find.byKey(_dockKey));
  }

  Rect askButton() {
    final Finder f = find.descendant(
      of: find.byType(AskStartControl),
      matching: find.byKey(const Key('lobby-ask-start-button')),
    );
    expect(f, findsOneWidget, reason: 'expected one Ask button. $why');
    return tester.getRect(f);
  }

  Rect joinButton() {
    expect(
      find.byKey(_joinKey),
      findsOneWidget,
      reason: 'expected one lobby-join-another-button. $why',
    );
    return tester.getRect(find.byKey(_joinKey));
  }

  Rect ownSeat() {
    final Finder f = find.byKey(Key('lobby-seat-${host ? 0 : 1}'));
    expect(f, findsOneWidget, reason: 'expected the own seat card. $why');
    return tester.getRect(f);
  }

  Rect viewport() {
    final Finder own = find.byKey(Key('lobby-seat-${host ? 0 : 1}'));
    final Finder sc = find
        .ancestor(of: own, matching: find.byType(Scrollable))
        .first;
    return tester.getRect(sc);
  }
}

/// The colour a [Text] or [Icon] under [of] is actually drawn in.
Color? _paintedColor(WidgetTester tester, Finder of) {
  final RenderObject ro = tester.renderObject(of);
  if (ro is RenderParagraph) {
    return ro.text.style?.color;
  }
  fail('expected a paragraph render object for $of, got ${ro.runtimeType}');
}

/// The app's own faces, as test/header_fits_test.dart loads them: the dock's
/// fit rule measures real label widths, which Ahem squares do not have.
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

  const Size tall = Size(360, 640);
  const Size short = Size(360, 616);

  for (final (String tag, Locale locale) in locales) {
    testWidgets('X242 start-asked notice is a calm status card [$tag]', (
      WidgetTester tester,
    ) async {
      final String name =
          'X242 start-asked notice is a calm status card [$tag]';
      final _Rig h = await _Rig.open_(
        tester,
        name,
        host: true,
        locale: locale,
        size: tall,
      );
      await h.startAsked();
      final Finder notice = find.byKey(_noticeKey);
      expect(
        notice,
        findsOneWidget,
        reason: 'expected the notice after start_asked. ${h.why}',
      );
      final Widget w = tester.widget(notice);
      expect(
        w,
        isA<Material>(),
        reason:
            'Key(lobby-start-asked-notice) must sit on a Material. ${h.why}',
      );
      final Material m = w as Material;
      expect(
        m.color,
        LudoColors.paperElevated,
        reason: 'expected the paperElevated surface, got ${m.color}. ${h.why}',
      );
      expect(
        m.color,
        isNot(LudoColors.action),
        reason: 'the notice is filled with the action colour. ${h.why}',
      );
      expect(
        m.elevation,
        lessThanOrEqualTo(2),
        reason: 'expected elevation <= 2, got ${m.elevation}. ${h.why}',
      );
      final Finder name_ = find.descendant(
        of: notice,
        matching: find.textContaining('Zaidx'),
      );
      expect(
        name_,
        findsOneWidget,
        reason: 'the notice no longer names the asker. ${h.why}',
      );
      expect(
        _paintedColor(
          tester,
          find.descendant(of: name_, matching: find.byType(RichText)).first,
        ),
        LudoColors.ink,
        reason: 'expected the notice text in the ink colour. ${h.why}',
      );
      final Finder icons = find.descendant(
        of: notice,
        matching: find.byType(Icon),
      );
      expect(
        icons,
        findsWidgets,
        reason: 'expected the bell icon under the notice. ${h.why}',
      );
      for (final Element e in icons.evaluate()) {
        final Finder para = find.descendant(
          of: find.byWidget(e.widget),
          matching: find.byType(RichText),
        );
        expect(
          _paintedColor(tester, para.first),
          LudoColors.action,
          reason:
              'expected the bell ${(e.widget as Icon).icon} drawn in the '
              'action colour. ${h.why}',
        );
      }
      for (final (String what, Finder f) in <(String, Finder)>[
        (
          'InkWell',
          find.descendant(of: notice, matching: find.byType(InkWell)),
        ),
        (
          'GestureDetector',
          find.descendant(of: notice, matching: find.byType(GestureDetector)),
        ),
        (
          'ButtonStyleButton',
          find.descendant(
            of: notice,
            matching: find.byWidgetPredicate(
              (Widget x) => x is ButtonStyleButton,
            ),
          ),
        ),
        (
          'IconButton',
          find.descendant(of: notice, matching: find.byType(IconButton)),
        ),
      ]) {
        expect(
          f,
          findsNothing,
          reason: 'the notice must not be interactive, found a $what. ${h.why}',
        );
      }
      expect(tester.takeException(), isNull, reason: h.why);
    });

    testWidgets('X243 guest dock height at most 132 [$tag]', (
      WidgetTester tester,
    ) async {
      final String name = 'X243 guest dock height at most 132 [$tag]';
      final _Rig g = await _Rig.open_(
        tester,
        name,
        host: false,
        locale: locale,
        size: tall,
      );
      await g.askAndCooldown();
      final double hgt = g.dock().height;
      expect(
        hgt,
        lessThanOrEqualTo(132),
        reason:
            'expected the guest dock (2 of 4 seated, cooldown, result line) '
            'at most 132 logical px at 360x640 scale 1.0, got $hgt. ${g.why}',
      );
      expect(tester.takeException(), isNull, reason: g.why);
    });

    testWidgets('X243 Ask and Join share one row [$tag]', (
      WidgetTester tester,
    ) async {
      final String name = 'X243 Ask and Join share one row [$tag]';
      final _Rig g = await _Rig.open_(
        tester,
        name,
        host: false,
        locale: locale,
        size: tall,
      );
      await g.askAndCooldown();
      final Rect a = g.askButton();
      final Rect j = g.joinButton();
      expect(
        (a.center.dy - j.center.dy).abs(),
        lessThanOrEqualTo(1),
        reason:
            'expected Ask and Join on one row (centres within 1 px), Ask '
            '$a, Join $j. ${g.why}',
      );
      expect(a.height, greaterThanOrEqualTo(48), reason: 'Ask $a. ${g.why}');
      expect(j.height, greaterThanOrEqualTo(48), reason: 'Join $j. ${g.why}');
      if (tag == 'ar') {
        expect(
          a.center.dx,
          greaterThan(j.center.dx),
          reason:
              'RTL: Ask is first so it must sit right of Join; Ask $a, '
              'Join $j. ${g.why}',
        );
      } else {
        expect(
          a.center.dx,
          lessThan(j.center.dx),
          reason:
              'LTR: Ask is first so it must sit left of Join; Ask $a, '
              'Join $j. ${g.why}',
        );
      }
      expect(tester.takeException(), isNull, reason: g.why);
    });

    testWidgets('X243 Ask and Join stack at text scale 1.6 [$tag]', (
      WidgetTester tester,
    ) async {
      final String name = 'X243 Ask and Join stack at text scale 1.6 [$tag]';
      final _Rig g = await _Rig.open_(
        tester,
        name,
        host: false,
        locale: locale,
        size: tall,
        textScale: 1.6,
      );
      await g.askAndCooldown();
      final Object? err = tester.takeException();
      expect(
        err,
        isNull,
        reason: 'expected no overflow at scale 1.6, got $err. ${g.why}',
      );
      final Rect a = g.askButton();
      final Rect j = g.joinButton();
      expect(a.height, greaterThanOrEqualTo(48), reason: 'Ask $a. ${g.why}');
      expect(j.height, greaterThanOrEqualTo(48), reason: 'Join $j. ${g.why}');
      expect(
        a.center.dy,
        lessThan(j.center.dy),
        reason:
            'expected Ask stacked above Join at scale 1.6; Ask $a, '
            'Join $j. ${g.why}',
      );
    });

    testWidgets(
      'X237 host dock height at most 140 with a fill refusal [$tag]',
      (WidgetTester tester) async {
        final String name =
            'X237 host dock height at most 140 with a fill refusal [$tag]';
        final _Rig h = await _Rig.open_(
          tester,
          name,
          host: true,
          locale: locale,
          size: tall,
          open: true,
        );
        await h.fillRefusal();
        final double hgt = h.dock().height;
        expect(
          hgt,
          lessThanOrEqualTo(140),
          reason:
              'expected the host dock (fill control, refusal, start with 2) '
              'at most 140 logical px at 360x640 scale 1.0, got $hgt. ${h.why}',
        );
        expect(
          find.byKey(_startWithPresentKey),
          findsOneWidget,
          reason: 'the start with 2 players button is gone. ${h.why}',
        );
        final String words = lobbyErrorMessage(h.loc, 'WRONG_PHASE');
        expect(
          find.descendant(
            of: find.byKey(_fillErrorKey),
            matching: find.text(words),
          ),
          findsOneWidget,
          reason:
              'expected Key(lobby-fill-computer-error) to hold the refusal '
              'text "$words". ${h.why}',
        );
        final Finder fill = find.byKey(_fillKey);
        expect(
          fill,
          findsOneWidget,
          reason: 'the fill control vanished while the refusal shows. ${h.why}',
        );
        final Widget fw = tester.widget(fill);
        final ButtonStyleButton btn = fw is ButtonStyleButton
            ? fw
            : tester.widget<ButtonStyleButton>(
                find.descendant(
                  of: fill,
                  matching: find.byWidgetPredicate(
                    (Widget x) => x is ButtonStyleButton,
                  ),
                ),
              );
        expect(
          btn.onPressed,
          isNotNull,
          reason: 'the fill control must stay tappable for a retry. ${h.why}',
        );
        expect(tester.takeException(), isNull, reason: h.why);
      },
    );

    testWidgets('own seat visible: guest, cooldown and result [$tag]', (
      WidgetTester tester,
    ) async {
      final String name = 'own seat visible: guest, cooldown and result [$tag]';
      final _Rig g = await _Rig.open_(
        tester,
        name,
        host: false,
        locale: locale,
        size: short,
      );
      await g.askAndCooldown();
      _expectInside(g, 'guest with cooldown and result line');
    });

    testWidgets('own seat visible: host, fill and refusal [$tag]', (
      WidgetTester tester,
    ) async {
      final String name = 'own seat visible: host, fill and refusal [$tag]';
      final _Rig h = await _Rig.open_(
        tester,
        name,
        host: true,
        locale: locale,
        size: short,
        open: true,
      );
      await h.fillRefusal();
      _expectInside(h, 'host with fill control and refusal');
    });

    testWidgets('own seat visible: host, fill, refusal and notice [$tag]', (
      WidgetTester tester,
    ) async {
      final String name =
          'own seat visible: host, fill, refusal and notice [$tag]';
      final _Rig h = await _Rig.open_(
        tester,
        name,
        host: true,
        locale: locale,
        size: short,
        open: true,
      );
      await h.fillRefusal();
      await h.startAsked();
      expect(
        find.byKey(_noticeKey),
        findsOneWidget,
        reason: 'fixture: the notice is not up. ${h.why}',
      );
      _expectInside(h, 'host with fill control, refusal and notice');
    });
  }
}

void _expectInside(_Rig r, String state) {
  final Rect seat = r.ownSeat();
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
        'offset 0 ($state, 360x616); seat $seat, viewport $view. ${r.why}',
  );
  expect(r.tester.takeException(), isNull, reason: r.why);
}
