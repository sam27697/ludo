// C-737t: a small country flag on each seat (X227, docs/PROTOCOL.md section
// 39 items 4 and 8). Written from work/ludo/orders/737-country-flags-client.md,
// before the implementation exists.
//
// Real screens over a real RoomController on FakeTransport, every state a
// decoded wire frame; nothing is mocked but the socket.
//   - pure: countryFlagEmoji, SeatState.fromJson, Knock.fromJson;
//   - the lobby seat cards and the host's knock bar (LobbyScreen as host);
//   - the table: name chips in play (GameScreen, PLAYING) and the place rows
//     of the end card (GameScreen, FINISHED).
//
// Frozen names under test: lib/src/country_flag.dart (countryFlagEmoji,
// CountryFlag), SeatState.country, Knock.country, and the keys
// lobby-seat-flag-<seat>, board-seat-flag-<seat>, end-card-flag-<seat>,
// knock-flag-<knockId>.
//
// The expected pair is built here from code points, never read from the lib.
// Time is the test clock in explicit pumps; never pumpAndSettle. Every failure
// line names the case, the locale, the surface, what was expected and what
// was observed. There is no random seed: the scenario is the case name.
// Rerun one case:
//   cd packages/ludo_client && flock /tmp/ludo-suite.lock flutter test \
//     test/c737_country_flag_test.dart --plain-name '<case name>'

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/country_flag.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart' show GameScreen;
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/snapshot.dart';
import 'package:ludo_client/src/net/transport.dart';

import 'net/fake_transport.dart';
import 'support/roll_tray_harness.dart';

const String _file = 'test/c737_country_flag_test.dart';

const Locale _en = Locale('en');
const Locale _ar = Locale('ar');
const List<Locale> _locales = <Locale>[_en, _ar];

const List<int> _yard = <int>[-1, -1, -1, -1];

/// The pair the spec names for [code], built from code points here.
String _pair(String code) => String.fromCharCodes(<int>[
  for (final int u in code.toUpperCase().codeUnits) 0x1F1E6 + (u - 0x41),
]);

bool _hasRegionalIndicator(String s) =>
    s.runes.any((int r) => r >= 0x1F1E6 && r <= 0x1F1FF);

// --- wire helpers ------------------------------------------------------------

int _idSeq = 0;

String _wire(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c737t-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

Map<String, Object?> _decode(String raw) =>
    jsonDecode(raw) as Map<String, Object?>;

String _typeOf(String raw) => _decode(raw)['t']! as String;

/// One seat as the wire writes it. [country] goes out as the `country` key
/// unless [noCountryKey] is set (an older server). [bot] makes it a computer
/// seat.
class _Seat {
  const _Seat(
    this.seat,
    this.name, {
    this.country,
    this.noCountryKey = false,
    this.bot,
  });

  final int seat;
  final String name;
  final Object? country;
  final bool noCountryKey;
  final int? bot;

  Map<String, Object?> toJson() => <String, Object?>{
    'seat': seat,
    'name': name,
    'connected': true,
    'tokens': _yard,
    'client_seed': null,
    'seed_origin': bot != null ? 'server' : null,
    'drought': 0,
    'via': bot != null ? 'bot' : (seat == 0 ? 'host' : 'link'),
    'bot': ?bot,
    if (!noCountryKey) 'country': country,
  };

  @override
  String toString() =>
      '$seat:$name/${bot != null ? 'bot' : country}'
      '${noCountryKey ? '/nokey' : ''}';
}

/// Host AE, a guest SY, a guest with a null country, a computer seat.
List<_Seat> _mixed({
  String host = 'Sam',
  String ann = 'Ann',
  String bob = 'Bob',
  String bot = 'Nono',
}) => <_Seat>[
  _Seat(0, host, country: 'AE'),
  _Seat(1, ann, country: 'SY'),
  _Seat(2, bob),
  _Seat(3, bot, bot: 2),
];

/// The seats of [seats] that carry a valid code, with their code.
Map<int, String> _coded(List<_Seat> seats) => <int, String>{
  for (final _Seat s in seats)
    if (s.country is String && (s.country! as String).length == 2)
      s.seat: s.country! as String,
};

Map<String, Object?> _room({
  required List<_Seat> seats,
  required String state,
  List<int> placings = const <int>[],
  List<Map<String, Object?>> knocks = const <Map<String, Object?>>[],
}) {
  final bool playing = state == 'PLAYING';
  final bool finished = state == 'FINISHED';
  return <String, Object?>{
    'code': 'K7M2QP',
    'state': state,
    'host_seat': 0,
    'players': seats.length,
    'open': false,
    'rules': <String, Object?>{
      'blocks': true,
      'capture_bonus': true,
      'turn_seconds': 45,
      'ruleset': '2026-11',
    },
    'chain_commit': 'a' * 64,
    'chain_index': 0,
    'game_id': finished ? 'aaaaaaaaaaaaaaaa' : null,
    'client_seeds': null,
    'seats': <Map<String, Object?>>[for (final _Seat s in seats) s.toJson()],
    'turn': playing
        ? <String, Object?>{
            'seat': 1,
            'phase': 'await_roll',
            'deadline_ms': rollTrayDeadlineMs,
            'k': 0,
            'queue': const <int>[],
          }
        : null,
    'winner': finished ? placings.first : null,
    'seq': 1,
    'placings': placings,
    'retired': const <int>[],
    'link_id': 't5k2q9a-x7m3pd',
    'guest_approval': false,
    'knocks': knocks,
    'verify_url': ?(finished ? 'https://c737t.invalid/verify/1' : null),
  };
}

// --- text and geometry helpers ---------------------------------------------------

List<String> _textsUnder(Finder of) => <String>[
  for (final Element e
      in find
          .descendant(of: of, matching: find.byType(RichText), matchRoot: true)
          .evaluate())
    (e.widget as RichText).text.toPlainText(),
];

List<String> _screenTexts() => <String>[
  for (final Element e in find.byType(RichText).evaluate())
    (e.widget as RichText).text.toPlainText(),
];

String _fmt(Rect r) =>
    '(${r.left.toStringAsFixed(1)},${r.top.toStringAsFixed(1)} '
    '${r.width.toStringAsFixed(1)}x${r.height.toStringAsFixed(1)})';

bool _inside(Rect inner, Rect outer) =>
    inner.left >= outer.left - 0.5 &&
    inner.top >= outer.top - 0.5 &&
    inner.right <= outer.right + 0.5 &&
    inner.bottom <= outer.bottom + 0.5;

/// Every label and value in the semantics tree, joined.
String _allSemanticsText(WidgetTester tester) {
  final StringBuffer out = StringBuffer();
  void walk(SemanticsNode node) {
    out
      ..write(node.label)
      ..write('|')
      ..write(node.value)
      ..write('|')
      ..write(node.hint)
      ..write('\n');
    node.visitChildren((SemanticsNode c) {
      walk(c);
      return true;
    });
  }

  // The semantics tree lives on each render view's own pipeline owner, not
  // on the binding's root owner. Walk every view; finding none is a rig
  // failure, never an empty (and so passing) text.
  int roots = 0;
  for (final view in tester.binding.renderViews) {
    final SemanticsNode? root = view.owner?.semanticsOwner?.rootSemanticsNode;
    if (root != null) {
      roots += 1;
      walk(root);
    }
  }
  expect(
    roots,
    greaterThan(0),
    reason:
        'rig: no semantics tree found; testWidgets semantics must be enabled',
  );
  return out.toString();
}

// --- the rig --------------------------------------------------------------------------

class _Rig {
  _Rig(this.tester, this.name, this.locale, this.surface, this.setup);

  final WidgetTester tester;
  final String name;
  final Locale locale;
  final String surface;
  final String setup;
  late FakeTransport transport;
  late RoomController controller;
  RollTrayDrive? drive;

  List<String> get sentTypes => <String>[
    for (final String raw in transport.sentRaw) _typeOf(raw),
  ];

  String why(String expected) =>
      'C-737t "$name" [${locale.languageCode}] surface $surface: expected '
      '$expected. Setup: $setup. Sent: $sentTypes. On screen: '
      '${_screenTexts()}. No seed, the scenario is the case name; rerun: cd '
      'packages/ludo_client && flock /tmp/ludo-suite.lock flutter test '
      "$_file --plain-name '$name'";

  Future<void> pump(int ms) async {
    int left = ms;
    while (left > 0) {
      final int d = left < 100 ? left : 100;
      await tester.pump(Duration(milliseconds: d));
      left -= d;
    }
  }
}

Widget _lobbyApp(Locale locale, Widget home) => MaterialApp(
  locale: locale,
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void _surface(WidgetTester tester, Size size, double dpr) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(size.width * dpr, size.height * dpr);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

RoomController _controller(FakeTransport transport, String tag) {
  bool first = true;
  final RoomController controller = RoomController(
    serverUrl: Uri.parse('wss://c737t-$tag.invalid/ws'),
    connect: (Uri url) async {
      if (!first) {
        throw StateError('c737t $tag: a second connect was not expected');
      }
      first = false;
      return transport as WireTransport;
    },
    autoReconnectDelays: const <Duration>[],
  );
  return controller;
}

/// LobbyScreen as host (create), the room frame carrying [seats].
Future<_Rig> _lobby(
  WidgetTester tester, {
  required String name,
  required Locale locale,
  required List<_Seat> seats,
  List<Map<String, Object?>> knocks = const <Map<String, Object?>>[],
  Size size = const Size(412, 915),
  double dpr = 1.0,
}) async {
  _surface(tester, size, dpr);
  final FakeTransport transport = FakeTransport();
  final RoomController controller = _controller(transport, 'lobby');
  addTearDown(controller.dispose);
  final _Rig rig = _Rig(
    tester,
    name,
    locale,
    'lobby ${size.width.toInt()}x${size.height.toInt()} dpr $dpr',
    'lobby, host seat 0, seats $seats, knocks ${knocks.length}',
  );
  rig.transport = transport;
  rig.controller = controller;
  await tester.pumpWidget(
    _lobbyApp(
      locale,
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: RecordingFeedback(),
        child: LobbyScreen(
          controller: controller,
          action: LobbyAction.create,
          playerName: seats.first.name,
          players: seats.length,
          open: false,
        ),
      ),
    ),
  );
  for (int i = 0; i < 40 && !rig.sentTypes.contains('create_room'); i += 1) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(
    rig.sentTypes,
    contains('create_room'),
    reason: rig.why('fixture: the lobby sent create_room'),
  );
  final String id =
      _decode(
            transport.sentRaw.lastWhere(
              (String r) => _typeOf(r) == 'create_room',
            ),
          )['id']!
          as String;
  transport.pushText(
    _wire('seat_assigned', <String, Object?>{
      'seat': 0,
      'seat_token': 'tok-c737t-0',
    }),
  );
  transport.pushText(
    _wire(
      'room',
      _room(seats: seats, state: 'LOBBY', knocks: knocks),
      re: id,
    ),
  );
  await tester.pump();
  await tester.pump();
  await rig.pump(900);
  expect(
    controller.phase,
    RoomPhase.connected,
    reason: rig.why('fixture: the controller is connected'),
  );
  return rig;
}

/// GameScreen over a room in [state] (PLAYING, or FINISHED with [placings]).
Future<_Rig> _table(
  WidgetTester tester, {
  required String name,
  required Locale locale,
  required List<_Seat> seats,
  required Size size,
  double dpr = 3.0,
  double textScale = 1.0,
  String state = 'PLAYING',
  List<int> placings = const <int>[],
}) async {
  _surface(tester, size, dpr);
  final FakeTransport transport = FakeTransport();
  final RoomController controller = _controller(transport, 'table');
  final Future<void> created = controller.createRoom(
    name: seats.first.name,
    players: seats.length,
  );
  await tester.runAsync(() => pumpEventQueue());
  await tester.pump();
  final String id = requestIdOf(transport.sentRaw.last);
  transport.pushText(
    _wire('seat_assigned', <String, Object?>{
      'seat': 0,
      'seat_token': 'tok-c737t-0',
    }),
  );
  transport.pushText(
    _wire(
      'room',
      _room(seats: seats, state: state, placings: placings),
      re: id,
    ),
  );
  await created;
  final RollTrayDrive drive = RollTrayDrive(
    controller: controller,
    transport: transport,
    feedback: RecordingFeedback(),
    lastSeq: controller.room!.seq,
    enqueueTransport: (FakeTransport t) {},
  );
  await mountGame(tester, drive, locale: locale, textScale: textScale);
  // A case that released the table in its body has disposed the controller.
  addTearDown(() async {
    if (!controller.isDisposed) {
      await releaseGame(tester, drive);
    }
  });
  final _Rig rig = _Rig(
    tester,
    name,
    locale,
    '$state ${size.width.toInt()}x${size.height.toInt()} dpr $dpr '
        'text scale $textScale',
    'game table, me seat 0 host, seats $seats, placings $placings',
  );
  rig.transport = transport;
  rig.controller = controller;
  rig.drive = drive;
  await rig.pump(state == 'FINISHED' ? 2000 : 1000);
  return rig;
}

void _row(String row, Future<void> Function(WidgetTester, Locale, String) b) {
  for (final Locale l in _locales) {
    final String name = '$row [${l.languageCode}]';
    testWidgets(name, (WidgetTester tester) => b(tester, l, name));
  }
}

/// The shared assertions for one surface: a flag under [keyOf] for exactly
/// the seats of [coded], carrying the right pair, inside [containerOf]'s rect;
/// no flag key and no CountryFlag for the other seats; no `?`.
void _expectFlags(
  _Rig rig, {
  required String what,
  required List<_Seat> seats,
  required Key Function(int seat) keyOf,
  required Finder Function(int seat) containerOf,
  required Finder scope,
}) {
  final Map<int, String> coded = _coded(seats);
  for (final _Seat s in seats) {
    final Finder flag = find.byKey(keyOf(s.seat));
    final String? code = coded[s.seat];
    if (code == null) {
      expect(
        flag,
        findsNothing,
        reason: rig.why('$what: no flag for seat ${s.seat} ($s), it has none'),
      );
      final Finder box = containerOf(s.seat);
      if (box.evaluate().isNotEmpty) {
        expect(
          find.descendant(of: box, matching: find.byType(CountryFlag)),
          findsNothing,
          reason: rig.why(
            '$what: no CountryFlag of any key under the seat ${s.seat} box',
          ),
        );
        expect(
          _textsUnder(box).any((String t) => t.contains('?')),
          isFalse,
          reason: rig.why(
            '$what: no "?" placeholder under the seat ${s.seat} box, it '
            'reads ${_textsUnder(box)}',
          ),
        );
      }
      continue;
    }
    expect(
      flag,
      findsOneWidget,
      reason: rig.why('$what: one flag for seat ${s.seat} ($s), code $code'),
    );
    final List<String> shown = _textsUnder(flag);
    expect(
      shown.any((String t) => t.contains(_pair(code))),
      isTrue,
      reason: rig.why(
        '$what: flag of seat ${s.seat} reads the pair for $code '
        '(${_pair(code).runes.map((int r) => r.toRadixString(16)).toList()}), '
        'it reads ${shown.map((String t) => t.runes.map((int r) => r.toRadixString(16)).toList()).toList()}',
      ),
    );
    final Finder box = containerOf(s.seat);
    expect(
      box,
      findsOneWidget,
      reason: rig.why('$what: the seat ${s.seat} box exists'),
    );
    final Rect flagRect = rig.tester.getRect(flag);
    final Rect boxRect = rig.tester.getRect(box);
    expect(
      _inside(flagRect, boxRect),
      isTrue,
      reason: rig.why(
        '$what: flag of seat ${s.seat} ${_fmt(flagRect)} inside its box '
        '${_fmt(boxRect)}',
      ),
    );
  }
  expect(
    find.descendant(of: scope, matching: find.byType(CountryFlag)),
    findsNWidgets(coded.length),
    reason: rig.why(
      '$what: exactly ${coded.length} CountryFlag widgets (seats '
      '${coded.keys.toList()}), no placeholder for the others',
    ),
  );
}

void main() {
  // ===========================================================================
  // Cases 1 and 2: the pure parts
  // ===========================================================================
  group('countryFlagEmoji (case 1)', () {
    test('a valid code gives its two regional indicators, any case', () {
      expect(
        countryFlagEmoji('DE'),
        '\u{1F1E9}\u{1F1EA}',
        reason: 'case 1: DE is U+1F1E9 U+1F1EA. rerun: $_file',
      );
      expect(
        countryFlagEmoji('us'),
        '\u{1F1FA}\u{1F1F8}',
        reason: 'case 1: us is U+1F1FA U+1F1F8. rerun: $_file',
      );
      expect(
        countryFlagEmoji('Sy'),
        _pair('SY'),
        reason: 'case 1: mixed case Sy is the SY pair. rerun: $_file',
      );
      expect(
        countryFlagEmoji('ZZ'),
        '\u{1F1FF}\u{1F1FF}',
        reason:
            'case 1: ZZ is still two letters, the client does not '
            'filter it. rerun: $_file',
      );
      expect(
        countryFlagEmoji('AZ'),
        '\u{1F1E6}\u{1F1FF}',
        reason: 'case 1: the first and last letters (A, Z). rerun: $_file',
      );
    });

    test('anything that is not exactly two ASCII letters gives null', () {
      const List<String?> bad = <String?>[
        null,
        '',
        'D',
        'USA',
        'D1',
        '1D',
        'ÄB',
        'D E',
        ' DE',
        'DE ',
        'DE\n',
        'ＤＥ',
        '--',
        '\u{1F1E9}\u{1F1EA}',
        '\u{1F1E9}',
      ];
      for (final String? input in bad) {
        expect(
          countryFlagEmoji(input),
          isNull,
          reason:
              'case 1: ${jsonEncode(input)} '
              '(${input?.runes.map((int r) => r.toRadixString(16)).toList()}) '
              'must give null. rerun: $_file',
        );
      }
    });
  });

  group('SeatState.country (case 2)', () {
    Map<String, Object?> seatJson({Object? country, bool key = true}) =>
        <String, Object?>{
          'seat': 1,
          'name': 'Ann',
          'connected': true,
          'tokens': _yard,
          'client_seed': null,
          'seed_origin': null,
          if (key) 'country': country,
        };

    test('valid values parse upper case', () {
      expect(SeatState.fromJson(seatJson(country: 'SY')).country, 'SY');
      expect(
        SeatState.fromJson(seatJson(country: 'sy')).country,
        'SY',
        reason: 'case 2: a lower-case code is upper-cased on read. $_file',
      );
      expect(SeatState.fromJson(seatJson(country: 'Ae')).country, 'AE');
    });

    test('absent, null and invalid parse as null and never throw', () {
      final List<(String, Map<String, Object?>)> inputs =
          <(String, Map<String, Object?>)>[
            ('key absent', seatJson(key: false)),
            ('null', seatJson()),
            ('"SYR"', seatJson(country: 'SYR')),
            ('5', seatJson(country: 5)),
            ('""', seatJson(country: '')),
            ('"D1"', seatJson(country: 'D1')),
            ('true', seatJson(country: true)),
            ('a list', seatJson(country: <Object?>['SY'])),
            ('a map', seatJson(country: <String, Object?>{'cc': 'SY'})),
            ('3.5', seatJson(country: 3.5)),
          ];
      for (final (String label, Map<String, Object?> json) in inputs) {
        SeatState? seat;
        Object? thrown;
        try {
          seat = SeatState.fromJson(json);
        } on Object catch (e) {
          thrown = e;
        }
        expect(
          thrown,
          isNull,
          reason:
              'case 2: country $label must not break the seat. threw '
              '$thrown. rerun: $_file',
        );
        expect(
          seat?.country,
          isNull,
          reason: 'case 2: country $label parses as null. rerun: $_file',
        );
        expect(
          seat?.name,
          'Ann',
          reason:
              'case 2: the rest of the seat survives country $label. '
              'rerun: $_file',
        );
      }
    });

    test('the constructor defaults to null and copyWith keeps and sets it', () {
      const SeatState plain = SeatState(
        seat: 0,
        name: 'Sam',
        connected: true,
        tokens: _yard,
        clientSeed: null,
        seedOrigin: null,
      );
      expect(plain.country, isNull, reason: 'case 2: default null. $_file');
      const SeatState withCountry = SeatState(
        seat: 0,
        name: 'Sam',
        connected: true,
        tokens: _yard,
        clientSeed: null,
        seedOrigin: null,
        country: 'AE',
      );
      expect(withCountry.country, 'AE');
      expect(
        withCountry.copyWith(name: 'Samir').country,
        'AE',
        reason: 'case 2: copyWith of another field keeps the country. $_file',
      );
      expect(withCountry.copyWith().country, 'AE');
      expect(
        withCountry.copyWith(country: 'DE').country,
        'DE',
        reason: 'case 2: copyWith(country:) sets it. $_file',
      );
    });
  });

  group('Knock.country (case 2)', () {
    Map<String, Object?> knockJson({Object? country, bool key = true}) =>
        <String, Object?>{
          'knock_id': 'kn-0001',
          'name': 'Ann',
          'expires_ms': 60000,
          if (key) 'country': country,
        };

    test('valid values parse upper case', () {
      expect(Knock.fromJson(knockJson(country: 'TR')).country, 'TR');
      expect(
        Knock.fromJson(knockJson(country: 'tr')).country,
        'TR',
        reason: 'case 2: a lower-case knock code is upper-cased. $_file',
      );
    });

    test('absent, null and invalid parse as null and never throw', () {
      final List<(String, Map<String, Object?>)> inputs =
          <(String, Map<String, Object?>)>[
            ('key absent', knockJson(key: false)),
            ('null', knockJson()),
            ('"SYR"', knockJson(country: 'SYR')),
            ('5', knockJson(country: 5)),
            ('""', knockJson(country: '')),
            ('"1D"', knockJson(country: '1D')),
          ];
      for (final (String label, Map<String, Object?> json) in inputs) {
        Knock? knock;
        Object? thrown;
        try {
          knock = Knock.fromJson(json);
        } on Object catch (e) {
          thrown = e;
        }
        expect(
          thrown,
          isNull,
          reason:
              'case 2: knock country $label must not break the knock. '
              'threw $thrown. rerun: $_file',
        );
        expect(
          knock?.country,
          isNull,
          reason: 'case 2: knock country $label parses as null. $_file',
        );
        expect(knock?.id, 'kn-0001');
      }
    });

    test('the existing constructor call still compiles and defaults null', () {
      const Knock k = Knock(id: 'kn-0001', name: 'Ann', expiresMs: 1000);
      expect(k.country, isNull, reason: 'case 2: default null. $_file');
    });
  });

  // ===========================================================================
  // Case 3: the lobby seat cards
  // ===========================================================================
  group('lobby seat cards (case 3)', () {
    _row('case 3: flags on the seats with a code only', (
      tester,
      locale,
      name,
    ) async {
      final List<_Seat> seats = _mixed();
      final _Rig rig = await _lobby(
        tester,
        name: name,
        locale: locale,
        seats: seats,
      );
      _expectFlags(
        rig,
        what: 'lobby',
        seats: seats,
        keyOf: (int s) => Key('lobby-seat-flag-$s'),
        containerOf: (int s) => find.byKey(Key('lobby-seat-$s')),
        scope: find.byType(LobbyScreen),
      );
      expect(
        _allSemanticsText(tester),
        isNot(predicate<String>(_hasRegionalIndicator)),
        reason: rig.why(
          'lobby: no regional-indicator character anywhere in the semantics '
          'tree (the flag is excluded from semantics)',
        ),
      );
    });

    _row('case 3b: an older server with no country key shows no flag', (
      tester,
      locale,
      name,
    ) async {
      final List<_Seat> seats = <_Seat>[
        const _Seat(0, 'Sam', noCountryKey: true),
        const _Seat(1, 'Ann', noCountryKey: true),
      ];
      final _Rig rig = await _lobby(
        tester,
        name: name,
        locale: locale,
        seats: seats,
      );
      expect(
        find.byType(CountryFlag),
        findsNothing,
        reason: rig.why('lobby: no CountryFlag when no seat has a country'),
      );
      expect(
        find.byKey(const Key('lobby-seat-0')),
        findsOneWidget,
        reason: rig.why('lobby: the seat card still draws'),
      );
    });

    _row('case 3c: an invalid code on the wire shows no flag and no error', (
      tester,
      locale,
      name,
    ) async {
      final List<_Seat> seats = <_Seat>[
        const _Seat(0, 'Sam', country: 'AE'),
        const _Seat(1, 'Ann', country: 'SYR'),
        const _Seat(2, 'Bob', country: 5),
        const _Seat(3, 'Dan', country: ''),
      ];
      final _Rig rig = await _lobby(
        tester,
        name: name,
        locale: locale,
        seats: seats,
      );
      expect(
        find.byType(CountryFlag),
        findsOneWidget,
        reason: rig.why('lobby: only the valid AE seat shows a flag'),
      );
      expect(
        find.byKey(const Key('lobby-seat-flag-0')),
        findsOneWidget,
        reason: rig.why('lobby: seat 0 AE flagged'),
      );
      expect(
        tester.takeException(),
        isNull,
        reason: rig.why('lobby: no exception for invalid codes'),
      );
    });
  });

  // ===========================================================================
  // Case 4: the board's name chips in play
  // ===========================================================================
  group('board name chips (case 4)', () {
    const String w16 = 'WWWWWWWWWWWWWWWW';
    const String w24 = 'WWWWWWWWWWWWWWWWWWWWWWWW';
    final List<(String, List<_Seat>, double)> variants =
        <(String, List<_Seat>, double)>[
          ('normal names', _mixed(), 1.0),
          (
            '16 char names',
            _mixed(host: w16, ann: w16, bob: w16, bot: w16),
            1.0,
          ),
          (
            '24 char names (the server limit), text scale 1.3',
            _mixed(host: w24, ann: w24, bob: w24, bot: w24),
            1.3,
          ),
          (
            '16 char names, text scale 1.3',
            _mixed(host: w16, ann: w16, bob: w16, bot: w16),
            1.3,
          ),
        ];
    for (final Size size in const <Size>[Size(360, 640), Size(320, 640)]) {
      final String dim = '${size.width.toInt()}x${size.height.toInt()}';
      for (final (String label, List<_Seat> seats, double scale) in variants) {
        _row('case 4: $label at $dim dpr 3', (tester, locale, name) async {
          final _Rig rig = await _table(
            tester,
            name: name,
            locale: locale,
            seats: seats,
            size: size,
            textScale: scale,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: rig.why('play: no exception while building the table'),
          );
          _expectFlags(
            rig,
            what: 'play',
            seats: seats,
            keyOf: (int s) => Key('board-seat-flag-$s'),
            containerOf: (int s) => find.byKey(Key('board-seat-name-$s')),
            scope: find.byType(GameScreen),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: rig.why('play: no overflow or other exception'),
          );
          expect(
            _allSemanticsText(tester),
            isNot(predicate<String>(_hasRegionalIndicator)),
            reason: rig.why(
              'play: no regional-indicator character in the semantics tree',
            ),
          );
        });
      }
    }
  });

  // ===========================================================================
  // Case 5: the end card's place rows
  // ===========================================================================
  group('end card place rows (case 5)', () {
    for (final Size size in const <Size>[Size(360, 1400), Size(320, 1400)]) {
      final String dim = '${size.width.toInt()}x${size.height.toInt()}';
      _row('case 5: place rows at $dim', (tester, locale, name) async {
        final List<_Seat> seats = _mixed(ann: 'Ann', bob: 'Bob');
        final _Rig rig = await _table(
          tester,
          name: name,
          locale: locale,
          seats: seats,
          size: size,
          dpr: 1.0,
          state: 'FINISHED',
          placings: const <int>[1, 0, 3, 2],
        );
        expect(
          find.byKey(const Key('end-card-places')),
          findsOneWidget,
          reason: rig.why('fixture: the end card lists its places'),
        );
        _expectFlags(
          rig,
          what: 'end card',
          seats: seats,
          keyOf: (int s) => Key('end-card-flag-$s'),
          containerOf: (int s) => find.byKey(Key('end-card-place-$s')),
          scope: find.byKey(const Key('end-card-places')),
        );
        expect(
          tester.takeException(),
          isNull,
          reason: rig.why('end card: no exception'),
        );
        expect(
          _allSemanticsText(tester),
          isNot(predicate<String>(_hasRegionalIndicator)),
          reason: rig.why(
            'end card: no regional-indicator character in the semantics tree',
          ),
        );
        // The finished table and its controller run their own timers;
        // release in the body, before the pending-timer check, as
        // support/roll_tray_harness.dart releaseGame asks.
        await releaseGame(tester, rig.drive!);
      });
    }
  });

  // ===========================================================================
  // Case 6: the host's knock bar
  // ===========================================================================
  group('knock bar (case 6)', () {
    Map<String, Object?> knockFrame(
      String id,
      String name,
      int seq, {
      Object? country,
      bool key = true,
    }) => <String, Object?>{
      'knock_id': id,
      'name': name,
      'expires_ms': 60000,
      'seq': seq,
      if (key) 'country': country,
    };

    _row('case 6: a knock push shows its country flag, a null or missing one '
        'shows none', (tester, locale, name) async {
      final _Rig rig = await _lobby(
        tester,
        name: name,
        locale: locale,
        seats: <_Seat>[
          const _Seat(0, 'Sam', country: 'AE'),
          const _Seat(1, 'Ann'),
        ],
      );
      rig.transport.pushText(
        _wire('knock', knockFrame('kn-0001', 'Tarik', 2, country: 'TR')),
      );
      rig.transport.pushText(_wire('knock', knockFrame('kn-0002', 'Nul', 3)));
      rig.transport.pushText(
        _wire('knock', knockFrame('kn-0003', 'Old', 4, key: false)),
      );
      await rig.tester.pump();
      await rig.pump(600);
      expect(
        rig.controller.room!.knocks.map((Knock k) => k.id).toList(),
        <String>['kn-0001', 'kn-0002', 'kn-0003'],
        reason: rig.why('fixture: three knocks applied in order'),
      );
      expect(
        rig.controller.room!.knocks.map((Knock k) => k.country).toList(),
        <String?>['TR', null, null],
        reason: rig.why('the controller kept the knock countries'),
      );
      final Finder flag = find.byKey(const Key('knock-flag-kn-0001'));
      expect(
        flag,
        findsOneWidget,
        reason: rig.why('knock bar: knock-flag-kn-0001 for country TR'),
      );
      final List<String> shown = _textsUnder(flag);
      expect(
        shown.any((String t) => t.contains(_pair('TR'))),
        isTrue,
        reason: rig.why('knock bar: the TR pair, it reads $shown'),
      );
      final Finder card = find.byKey(const Key('knock-card-kn-0001'));
      expect(
        card,
        findsOneWidget,
        reason: rig.why('knock bar: the card for kn-0001'),
      );
      expect(
        _inside(rig.tester.getRect(flag), rig.tester.getRect(card)),
        isTrue,
        reason: rig.why(
          'knock bar: flag ${_fmt(rig.tester.getRect(flag))} inside its card '
          '${_fmt(rig.tester.getRect(card))}',
        ),
      );
      for (final String id in <String>['kn-0002', 'kn-0003']) {
        expect(
          find.byKey(Key('knock-flag-$id')),
          findsNothing,
          reason: rig.why('knock bar: no flag for $id (null or no key)'),
        );
        final Finder other = find.byKey(Key('knock-card-$id'));
        expect(
          other,
          findsOneWidget,
          reason: rig.why('knock bar: the card for $id still draws'),
        );
        expect(
          find.descendant(of: other, matching: find.byType(CountryFlag)),
          findsNothing,
          reason: rig.why('knock bar: no CountryFlag under $id'),
        );
        expect(
          _textsUnder(other).any((String t) => t.contains('?')),
          isFalse,
          reason: rig.why('knock bar: no "?" placeholder under $id'),
        );
      }
      expect(
        find.descendant(
          of: find.byKey(const Key('knock-bar')),
          matching: find.byType(CountryFlag),
        ),
        findsOneWidget,
        reason: rig.why('knock bar: exactly one flag in the bar'),
      );
      expect(
        tester.takeException(),
        isNull,
        reason: rig.why('knock bar: no exception'),
      );
      expect(
        _allSemanticsText(tester),
        isNot(predicate<String>(_hasRegionalIndicator)),
        reason: rig.why('knock bar: no regional-indicator in semantics'),
      );
    });

    _row('case 6b: knocks listed in the room snapshot carry their country', (
      tester,
      locale,
      name,
    ) async {
      final _Rig rig = await _lobby(
        tester,
        name: name,
        locale: locale,
        seats: <_Seat>[
          const _Seat(0, 'Sam', country: 'AE'),
          const _Seat(1, 'Ann'),
        ],
        knocks: <Map<String, Object?>>[
          <String, Object?>{
            'knock_id': 'kn-0007',
            'name': 'Dieter',
            'expires_ms': 30000,
            'country': 'de',
          },
          <String, Object?>{
            'knock_id': 'kn-0008',
            'name': 'Nobody',
            'expires_ms': 30000,
            'country': null,
          },
        ],
      );
      final Finder flag = find.byKey(const Key('knock-flag-kn-0007'));
      expect(
        flag,
        findsOneWidget,
        reason: rig.why('knock bar: snapshot knock kn-0007 shows a flag'),
      );
      expect(
        _textsUnder(flag).any((String t) => t.contains(_pair('DE'))),
        isTrue,
        reason: rig.why(
          'knock bar: the DE pair, it reads ${_textsUnder(flag)}',
        ),
      );
      expect(
        find.byKey(const Key('knock-flag-kn-0008')),
        findsNothing,
        reason: rig.why('knock bar: a null country shows no flag'),
      );
    });
  });
}
