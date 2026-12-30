// Test support for the section 48 switches suite (order 779, X266 phase A
// part 2). Built on the rig of order 778 (`x266a_harness.dart`), which stays
// untouched: a real WireServer on an ephemeral loopback port, a FakeClock
// moved by hand, a real temporary admin directory, real HTTP and real game
// sockets. Nothing here sleeps.
//
// Failure messages built by `SwitchRig.why2` carry the scenario, the seed and
// the command that reruns the one case of the section 48 suite.

import 'dart:convert';

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'c720_jwt.dart' show testNow;
import 'test_install.dart';
import 'x266a_harness.dart';

export 'x266a_harness.dart';

/// The keys of `/app-notice` (48.3, and `ads` from 55.2), in the order the
/// spec prints them.
const List<String> noticeKeys = <String>[
  'maintenance',
  'chat',
  'matching',
  'computer',
  'ads',
  'announcement',
];

/// The body of `/app-notice` with every setting at its default (48.3).
const Map<String, Object?> noticeDefaults = <String, Object?>{
  'maintenance': false,
  'chat': true,
  'matching': true,
  'computer': true,
  'ads': null,
  'announcement': null,
};

/// The labels 48.4 item 1 and 55.4 item 1 add to the live page, in order.
const List<String> newLiveLabels = <String>[
  'Chat',
  'Matching',
  'Computer play',
  'Maintenance',
  'Ads',
  'Announcement',
];

/// Every form field the settings page must carry after 48.4 item 2.
const List<String> switchFields = <String>[
  'chat',
  'matching',
  'computer',
  'maintenance',
  'announce_en',
  'announce_ar',
  'announce_from',
  'announce_until',
];

/// `YYYY-MM-DDTHH:MM` in UTC, the value a `datetime-local` input sends.
String formTime(DateTime t) {
  final DateTime u = t.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final String year = u.year.toString().padLeft(4, '0');
  return '$year-${two(u.month)}-${two(u.day)}T${two(u.hour)}:${two(u.minute)}';
}

/// [t] cut down to the whole minute, the precision of the form.
DateTime wholeMinute(DateTime t) {
  final DateTime u = t.toUtc();
  return DateTime.utc(u.year, u.month, u.day, u.hour, u.minute);
}

/// A string built from UTF-16 code units, so the source holds no literal
/// astral character.
String units(List<int> codeUnits) => String.fromCharCodes(codeUnits);

/// One astral code point written as its surrogate pair (two UTF-16 units).
String get astral => units(const <int>[0xD83D, 0xDE00]);

extension SwitchRig on AdminRig {
  /// A failure message naming the scenario, the seed and the rerun command.
  String why2(String what) =>
      '[$scenario] seed=$rigSeed (server Random($rigSeed), fixed key pair, '
      'FakeClock from ${testNow.toIso8601String()}): $what. Reproduce: cd '
      'packages/ludo_server && flock /tmp/ludo-suite.lock dart test '
      'test/x266a2_admin_switches_test.dart -n "$scenario"';

  /// `GET /app-notice` and its decoded body.
  Future<Map<String, Object?>> notice({String path = '/app-notice'}) async {
    final Res res = await get(path);
    expect(
      res.status,
      200,
      reason: why2('GET $path must answer 200; got ${res.shown}'),
    );
    final Object? doc = jsonDecode(res.body);
    if (doc is! Map<String, Object?>) {
      fail(why2('GET $path must answer a JSON object; got ${res.shown}'));
    }
    return doc;
  }

  /// Polls [cond] until it holds, failing after five real seconds. A wait on a
  /// condition, never a fixed pause.
  Future<void> waitUntil(Future<bool> Function() cond, String what) async {
    final Stopwatch sw = Stopwatch()..start();
    while (!await cond()) {
      if (sw.elapsedMilliseconds > 5000) {
        fail(why2('waited 5 s for: $what'));
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// A signed-in admin with a write token.
  Future<Panel> openPanel() async {
    final AdminSession session = await login();
    final String t = await writeToken(session);
    return Panel(this, session, t);
  }

  /// The labels of every `<dt>` of the live page, in page order.
  List<String> liveLabels(Res page) => RegExp(r'<dt>(.*?)</dt>')
      .allMatches(page.body)
      .map((Match m) => m.group(1)!)
      .toList();

  /// The text of `<dt>label</dt><dd>TEXT</dd>` on the live page.
  String liveText(Res page, String label) {
    final Match? m = RegExp(
      '<dt>${RegExp.escape(label)}</dt><dd>([^<]*)</dd>',
    ).firstMatch(page.body);
    if (m == null) {
      fail(why2('the live page must hold <dt>$label</dt><dd>TEXT</dd>; got '
          '${page.shown}'));
    }
    return m.group(1)!;
  }

  /// Sends [type] with [data] on [wire] and returns the frame answering it.
  Future<Map<String, Object?>> ask(
    AdminWire wire,
    String type,
    Map<String, Object?> data,
  ) async {
    final String id = wire.send(type, data);
    return wire.answerTo(id);
  }

  /// Fails unless [frame] is an `error` frame carrying [code].
  void expectError(Map<String, Object?> frame, String code, String what) {
    final Object? d = frame['d'];
    final Object? got = d is Map<String, Object?> ? d['code'] : null;
    expect(
      frame['t'] == 'error' && got == code,
      isTrue,
      reason: why2('$what: expected an error frame with code $code; got '
          't=${frame['t']} code=$got frame=$frame'),
    );
  }

  /// Fails when [frame] is an `error` frame.
  void expectNoError(Map<String, Object?> frame, String what) {
    expect(
      frame['t'],
      isNot('error'),
      reason: why2('$what: expected an admitted answer; got an error frame '
          '$frame'),
    );
  }

  /// The error code of an `error` frame, or null.
  String? errorCode(Map<String, Object?> frame) {
    final Object? d = frame['d'];
    return frame['t'] == 'error' && d is Map<String, Object?>
        ? d['code'] as String?
        : null;
  }

  /// A fresh socket that created a room with one human, token captured.
  Future<SeatedRoom> hostRoom({
    int players = 2,
    bool open = false,
  }) async {
    final AdminWire host = await openWire();
    final String install = freshTestInstall();
    host.send('create_room', <String, Object?>{
      'name': 'Host${wires.length}',
      'players': players,
      'install': install,
      if (open) 'open': true,
    });
    final Map<String, Object?> seat = await host.untilType('seat_assigned');
    final Map<String, Object?> room = await host.untilType('room');
    await host.sync();
    return SeatedRoom(
      host: host,
      hostToken: (seat['d']! as Map<String, Object?>)['seat_token']! as String,
      code: (room['d']! as Map<String, Object?>)['code']! as String,
      hostInstall: install,
    );
  }

  /// Seats a second human in [room] by its code.
  Future<void> joinGuest(SeatedRoom room) async {
    final AdminWire guest = await openWire();
    final String install = freshTestInstall();
    guest.send('join_room', <String, Object?>{
      'code': room.code,
      'name': 'Guest${wires.length}',
      'install': install,
    });
    final Map<String, Object?> seat = await guest.untilType('seat_assigned');
    await guest.untilType('room');
    await guest.sync();
    await room.host.sync();
    room.guest = guest;
    room.guestToken =
        (seat['d']! as Map<String, Object?>)['seat_token']! as String;
    room.guestInstall = install;
  }

  /// A full two-seat lobby with tokens, every frame drained.
  Future<SeatedRoom> fullLobby({bool open = false}) async {
    final SeatedRoom room = await hostRoom(open: open);
    await joinGuest(room);
    return room;
  }

  /// Starts the game of a full lobby and returns the seat on turn.
  Future<int> startGame(SeatedRoom room) async {
    room.host.send('start_game', <String, Object?>{});
    final Map<String, Object?> turn = await room.host.untilType('turn');
    await room.guest!.untilType('turn');
    await room.host.sync();
    await room.guest!.sync();
    return (turn['d']! as Map<String, Object?>)['seat']! as int;
  }

  /// A started two-seat room.
  Future<SeatedRoom> playingRoom() async {
    final SeatedRoom room = await fullLobby();
    room.turnSeat = await startGame(room);
    return room;
  }

  /// Forces the room FINISHED the way test/rematch_test.dart does: the state
  /// field and a hand-built finished board. Fixture only; no frame is sent.
  void forceFinished(String code, {int winner = 0}) {
    final Room? room = registry.lookup(code);
    if (room == null) {
      fail(why2('fixture: room $code must exist to be forced FINISHED'));
    }
    final engine.GameState base = room.game!;
    room.game = engine.GameState(
      config: base.config,
      tokens: base.tokens,
      currentSeat: winner,
      phase: engine.GamePhase.finished,
      roll: null,
      sixes: 0,
      winner: winner,
      seq: base.seq + 1,
      rngState: base.rngState,
    );
    room.state = RoomState.finished;
  }

  /// The wire of [seat] in a started room.
  AdminWire wireOfSeat(SeatedRoom room, int seat) =>
      seat == 0 ? room.host : room.guest!;
}

/// A room with tokens, as the harness of order 778 does not keep them.
class SeatedRoom {
  SeatedRoom({
    required this.host,
    required this.hostToken,
    required this.code,
    required this.hostInstall,
  });

  final AdminWire host;
  final String hostToken;
  final String code;
  final String hostInstall;
  AdminWire? guest;
  String? guestToken;
  String? guestInstall;
  int? turnSeat;
}

/// A signed-in admin with the write token of its session.
class Panel {
  Panel(this.rig, this.session, this.t);

  final AdminRig rig;
  final AdminSession session;
  final String t;

  /// POSTs the settings form with the token added.
  Future<Res> post(Map<String, String> fields, {bool space = true}) => rig.post(
        '/admin/settings',
        <String, String>{'t': t, ...fields},
        session: session,
        space: space,
      );

  /// A post that must be accepted (303 to the settings page).
  Future<Res> accept(Map<String, String> fields, String what) async {
    final Res res = await post(fields);
    expect(
      res.status,
      303,
      reason: rig.why2('$what: the form $fields must be accepted with 303; '
          'got ${res.shown}'),
    );
    return res;
  }

  /// A post that must be refused with 400 and change nothing on disk.
  Future<void> refuse(Map<String, String> fields, String what) async {
    final DirState before = rig.dirState();
    final Res res = await post(fields);
    expect(
      res.status,
      400,
      reason: rig.why2('$what: the form ${_brief(fields)} must be refused '
          'with 400; got ${res.shown}'),
    );
    expect(
      rig.dirState(),
      before,
      reason: rig.why2('$what: a refused form must change nothing; settings '
          'and audit were $before and are now ${rig.dirState()}'),
    );
  }

  /// All four announcement fields, valid unless overridden.
  Map<String, String> announcement({
    String en = 'Planned work tonight',
    String ar = 'صيانة الليلة',
    String from = '',
    String until = '',
  }) =>
      <String, String>{
        'announce_en': en,
        'announce_ar': ar,
        'announce_from': from,
        'announce_until': until,
      };

  static String _brief(Map<String, String> fields) {
    final String text = jsonEncode(fields);
    return text.length > 200 ? '${text.substring(0, 200)}...' : text;
  }
}
