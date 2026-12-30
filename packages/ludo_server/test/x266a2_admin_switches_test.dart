// Proof for docs/PROTOCOL.md section 48 (order 779t, X266 phase A part 2):
// the chat, matching and computer switches, maintenance, the announcement and
// the public `/app-notice` route.
//
// Written from section 48 and the interface frozen in order 779, never from
// the implementation. Every case runs a real WireServer on a real HttpServer
// on an ephemeral loopback port, speaks plain HTTP (redirects off) and the
// real game socket to it, against a real temporary admin directory. Time is a
// FakeClock moved by hand; the only waits are polls on a condition. The
// server's `Random` is seeded with 266. A failure message names the
// scenario, the seed and the command that reruns the one case.
//
// Readings the spec leaves open, taken conservatively and listed once:
// - In `settings.json` the four switches hold the strings `on` and `off`
//   (48.1 table; `"maintenance": "yes"` is the example of a bad value), and an
//   audit line's `after` for a switch is that string.
// - An audit line's `before` for a key that was never set is only required to
//   be present, except for announcement keys, which are null (48.2 item 6).
// - A valid form that changes nothing is accepted (status below 400) and
//   writes no audit line; the exact status is not asserted.
// - The settings page is checked for an input named for each of the eight
//   fields, the word UTC, two `datetime-local` inputs and the words "no new
//   game" for maintenance; the markup of the controls is not asserted.
// - Calendar-impossible dates in the form shape (2026-02-30T10:00) are not
//   asserted either way.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/src/admin.dart';
import 'package:test/test.dart';

import 'support/c720_jwt.dart' show testNow;
import 'support/test_install.dart';
import 'support/x266a2_harness.dart';

const List<String> _oldLiveLabels = <String>[
  'Rooms in lobby',
  'Rooms playing',
  'Rooms finished',
  'Sockets open',
  'Computer seats',
  'Voice rooms',
  'Matching line',
  'Floor applied',
  'Floor env',
  'Floor file',
  'Floor admin',
];

/// The decoded `settings.json`, empty when the file does not exist.
Map<String, Object?> _settingsDoc(AdminRig rig) {
  final String? text = rig.dirState().settingsText;
  if (text == null) {
    return <String, Object?>{};
  }
  return jsonDecode(text) as Map<String, Object?>;
}

/// The audit lines after the first [skip], decoded.
List<Map<String, Object?>> _auditAfter(AdminRig rig, int skip) {
  final DirState state = rig.dirState();
  return <Map<String, Object?>>[
    for (int i = skip; i < state.auditLines.length; i++) state.auditLine(i),
  ];
}

Map<String, Object?> _d(Map<String, Object?> frame) =>
    frame['d']! as Map<String, Object?>;

void main() {
  late List<AdminRig> rigs;

  setUp(() {
    rigs = <AdminRig>[];
  });

  tearDown(() async {
    for (final AdminRig r in rigs.reversed) {
      await r.close();
    }
  });

  Future<AdminRig> start(
    String scenario, {
    bool admin = true,
    bool signIn = true,
    Directory? adminDir,
    String? settingsJson,
  }) async {
    final AdminRig rig = await AdminRig.start(
      scenario,
      admin: admin,
      signIn: signIn,
      adminDir: adminDir,
      settingsJson: settingsJson,
    );
    rigs.add(rig);
    return rig;
  }

  Map<String, String> findGame(String name) => <String, String>{
        'name': name,
        'install': freshTestInstall(),
      };

  // ---------------------------------------------------------------------
  // 1. /app-notice
  // ---------------------------------------------------------------------

  const String name1 = '1 app-notice: defaults, five keys, HEAD, 405, query, '
      'upgrade headers, panel off and on';
  test(name1, () async {
    final Map<String, Future<AdminRig> Function()> variants =
        <String, Future<AdminRig> Function()>{
      'panel off (no admin argument)': () => start(name1, admin: false),
      'panel off (sign-in off)': () => start(name1, signIn: false),
      'panel on, no settings file': () => start(name1),
    };
    for (final MapEntry<String, Future<AdminRig> Function()> v
        in variants.entries) {
      final AdminRig rig = await v.value();
      final String at = '[${v.key}]';

      final Res get = await rig.get('/app-notice');
      expect(
        get.status,
        200,
        reason: rig.why2('$at GET /app-notice must answer 200; got '
            '${get.shown}'),
      );
      expect(
        get.contentType.startsWith('application/json'),
        isTrue,
        reason: rig.why2('$at content-type must be application/json; got '
            '"${get.contentType}"'),
      );
      expect(
        get.header('cache-control'),
        contains('no-store'),
        reason: rig.why2('$at cache-control must be no-store; got '
            '"${get.header('cache-control')}"'),
      );
      final Object? doc = jsonDecode(get.body);
      expect(
        doc,
        noticeDefaults,
        reason: rig.why2('$at the body must equal the defaults of 48.3; got '
            '${get.body}'),
      );
      expect(
        (doc! as Map<String, Object?>).keys.toSet(),
        noticeKeys.toSet(),
        reason: rig.why2('$at exactly five keys expected; got ${get.body}'),
      );

      final Res head = await rig.request('HEAD', '/app-notice');
      expect(
        head.status,
        200,
        reason: rig.why2('$at HEAD must answer 200; got ${head.shown}'),
      );
      expect(
        head.contentType,
        get.contentType,
        reason: rig.why2('$at HEAD content-type must equal GET\'s'),
      );
      expect(
        head.header('cache-control'),
        get.header('cache-control'),
        reason: rig.why2('$at HEAD cache-control must equal GET\'s'),
      );
      expect(
        head.bodyBytes,
        isEmpty,
        reason: rig.why2('$at HEAD must carry no body; got ${head.shown}'),
      );

      for (final String method in <String>['POST', 'PUT', 'DELETE']) {
        final Res refused = await rig.request(
          method,
          '/app-notice',
          body: 'chat=off',
          headers: const <String, String>{
            'content-type': 'application/x-www-form-urlencoded',
          },
        );
        expect(
          refused.status,
          405,
          reason: rig.why2('$at $method /app-notice must answer 405; got '
              '${refused.shown}'),
        );
        expect(
          refused.header('allow'),
          'GET, HEAD',
          reason: rig.why2('$at $method /app-notice must answer allow: '
              'GET, HEAD; got "${refused.header('allow')}"'),
        );
      }

      final Res query = await rig.get('/app-notice?chat=off&x=1');
      expect(
        query.status,
        200,
        reason: rig.why2('$at a query string is ignored; got ${query.shown}'),
      );
      expect(
        jsonDecode(query.body),
        noticeDefaults,
        reason: rig.why2('$at the body with a query string must be the '
            'defaults; got ${query.body}'),
      );

      final Res slash = await rig.get('/app-notice/');
      expect(
        slash.status,
        404,
        reason: rig.why2('$at the path is exact: /app-notice/ must be 404; '
            'got ${slash.shown}'),
      );

      final Res upgrade = await rig.request(
        'GET',
        '/app-notice',
        headers: const <String, String>{
          'Connection': 'Upgrade',
          'Upgrade': 'websocket',
          'Sec-WebSocket-Version': '13',
          'Sec-WebSocket-Key': 'dGhlIHNhbXBsZSBub25jZQ==',
        },
      );
      expect(
        upgrade.status,
        200,
        reason: rig.why2('$at upgrade headers must still get the JSON '
            'answer; got ${upgrade.shown}'),
      );
      expect(
        jsonDecode(upgrade.body),
        noticeDefaults,
        reason: rig.why2('$at the upgrade-header body must be the defaults; '
            'got ${upgrade.body}'),
      );
    }
  });

  // ---------------------------------------------------------------------
  // 2. chat
  // ---------------------------------------------------------------------

  const String name2 = '2 chat off: say is CHAT_UNAVAILABLE and uncounted, '
      'emote still relayed, on again admits';
  test(name2, () async {
    final AdminRig rig = await start(name2);
    final Panel panel = await rig.openPanel();
    final SeatedRoom room = await rig.playingRoom();

    await panel.accept(<String, String>{'chat': 'off'}, 'chat off');
    final Map<String, Object?> off = await rig.notice();
    expect(
      off,
      <String, Object?>{...noticeDefaults, 'chat': false},
      reason: rig.why2('/app-notice after chat off must show chat false and '
          'the rest default; got $off'),
    );

    final Map<String, Object?> first = await rig.ask(
      room.host,
      'say',
      <String, Object?>{'text': 'hello there'},
    );
    rig.expectError(first, 'CHAT_UNAVAILABLE', 'first say with chat off');
    final Map<String, Object?> second = await rig.ask(
      room.host,
      'say',
      <String, Object?>{'text': 'hello again'},
    );
    rig.expectError(
      second,
      'CHAT_UNAVAILABLE',
      'second say at once with chat off (nothing counted, so not '
          'RATE_LIMITED)',
    );
    final Map<String, Object?> fromGuest = await rig.ask(
      room.guest!,
      'say',
      <String, Object?>{'text': 'hi from the guest'},
    );
    rig.expectError(fromGuest, 'CHAT_UNAVAILABLE', 'guest say with chat off');
    final Map<String, Object?> badPayload = await rig.ask(
      room.host,
      'say',
      <String, Object?>{'text': ''},
    );
    rig.expectError(
      badPayload,
      'BAD_FIELD',
      'an empty say with chat off (the payload step comes first)',
    );

    final Map<String, Object?> emote = await rig.ask(
      room.host,
      'emote',
      <String, Object?>{'emote': 'hi'},
    );
    expect(
      emote['t'],
      'emote',
      reason: rig.why2('emote must still be relayed with chat off; got '
          '$emote'),
    );
    final Map<String, Object?> relayed = await room.guest!.untilType('emote');
    expect(
      _d(relayed)['emote'],
      'hi',
      reason: rig.why2('the guest must receive the emote; got $relayed'),
    );
    final List<Map<String, Object?>> seen = await room.guest!.sync();
    expect(
      seen.where((Map<String, Object?> f) => f['t'] == 'say'),
      isEmpty,
      reason: rig.why2('no say may reach the guest with chat off; saw $seen'),
    );

    await panel.accept(<String, String>{'chat': 'on'}, 'chat on');
    final Map<String, Object?> on = await rig.notice();
    expect(
      on,
      noticeDefaults,
      reason: rig.why2('/app-notice after chat on must be the defaults; got '
          '$on'),
    );
    final Map<String, Object?> admitted = await rig.ask(
      room.host,
      'say',
      <String, Object?>{'text': 'hello there'},
    );
    expect(
      admitted['t'],
      'say',
      reason: rig.why2('the first say after chat on must be admitted at once '
          '(the refused ones counted nothing); got $admitted'),
    );
    expect(_d(admitted)['text'], 'hello there');
    final Map<String, Object?> pushed = await room.guest!.untilType('say');
    expect(
      _d(pushed)['text'],
      'hello there',
      reason: rig.why2('the guest must receive the say; got $pushed'),
    );
    final Map<String, Object?> tooSoon = await rig.ask(
      room.host,
      'say',
      <String, Object?>{'text': 'and another'},
    );
    rig.expectError(
      tooSoon,
      'RATE_LIMITED',
      'a second say right after an admitted one (section 42 rule 5 applies '
          'again once chat is on)',
    );
  });

  // ---------------------------------------------------------------------
  // 3. matching
  // ---------------------------------------------------------------------

  const String name3 = '3 matching off: find_game without a ticket is '
      'MATCHING_UNAVAILABLE first, queued tickets stay and are seated, on '
      'again queues';
  test(name3, () async {
    final AdminRig rig = await start(name3);
    final Panel panel = await rig.openPanel();

    final AdminWire early = await rig.openWire();
    early.send('find_game', findGame('Early'));
    final Map<String, Object?> queued = await early.untilType('queued');
    expect(_d(queued)['position'], 1, reason: rig.why2('setup: $queued'));

    await panel.accept(<String, String>{'matching': 'off'}, 'matching off');
    final Map<String, Object?> off = await rig.notice();
    expect(
      off,
      <String, Object?>{...noticeDefaults, 'matching': false},
      reason: rig.why2('/app-notice after matching off; got $off'),
    );

    final AdminWire stranger = await rig.openWire();
    for (int i = 1; i <= 22; i++) {
      final Map<String, Object?> f = await rig.ask(
        stranger,
        'find_game',
        findGame('Stranger'),
      );
      rig.expectError(
        f,
        'MATCHING_UNAVAILABLE',
        'find_game number $i from one address with matching off (22 is past '
            'the 20 per minute limit; nothing is counted)',
      );
    }

    final SeatedRoom seated = await rig.hostRoom();
    final Map<String, Object?> fromSeat = await rig.ask(
      seated.host,
      'find_game',
      findGame('Seated'),
    );
    rig.expectError(
      fromSeat,
      'MATCHING_UNAVAILABLE',
      'find_game from a seated socket (before ALREADY_SEATED)',
    );

    final Map<String, Object?> badPayload = await rig.ask(
      stranger,
      'find_game',
      <String, Object?>{'name': 'NoInstall'},
    );
    rig.expectError(
      badPayload,
      'BAD_FIELD',
      'find_game without install with matching off (payload checks first)',
    );

    final List<Map<String, Object?>> quiet = await early.sync();
    expect(
      quiet.where((Map<String, Object?> f) => f['t'] == 'error'),
      isEmpty,
      reason: rig.why2('the ticket queued before the switch must see no '
          'error; saw $quiet'),
    );

    await rig.hostRoom(open: true);
    final Map<String, Object?> seat = await early.untilType('seat_assigned');
    expect(
      seat['t'],
      'seat_assigned',
      reason: rig.why2('a ticket queued before the switch must still be '
          'seated by a later matchable room (48.1 item 2); got \$seat'),
    );

    await panel.accept(<String, String>{'matching': 'on'}, 'matching on');
    expect(
      await rig.notice(),
      noticeDefaults,
      reason: rig.why2('/app-notice after matching on'),
    );
    final Map<String, Object?> again = await rig.ask(
      stranger,
      'find_game',
      findGame('Stranger'),
    );
    expect(
      again['t'],
      'queued',
      reason: rig.why2('find_game after matching on must queue; got $again'),
    );
  });

  const String name3b = '3b matching off: a find_game carrying its ticket '
      'is not refused';
  test(name3b, () async {
    final AdminRig rig = await start(name3b);
    final Panel panel = await rig.openPanel();
    final Map<String, String> payload = findGame('Early');
    final AdminWire first = await rig.openWire();
    first.send('find_game', payload);
    final Map<String, Object?> queued = await first.untilType('queued');
    final String ticket = _d(queued)['ticket']! as String;
    await first.close();

    await panel.accept(<String, String>{'matching': 'off'}, 'matching off');
    final AdminWire back = await rig.openWire();
    final Map<String, Object?> answer = await rig.ask(
      back,
      'find_game',
      <String, Object?>{...payload, 'ticket': ticket},
    );
    expect(
      answer['t'],
      'queued',
      reason: rig.why2('a re-attach with its ticket must not be refused by '
          'the matching switch (48.1 item 2); got $answer'),
    );
    expect(
      _d(answer)['ticket'],
      ticket,
      reason: rig.why2('the re-attach must keep its ticket; got $answer'),
    );
  });

  // ---------------------------------------------------------------------
  // 4. computer
  // ---------------------------------------------------------------------

  const String name4 = '4 computer off: play_computer and fill_computer are '
      'COMPUTER_UNAVAILABLE first, on again plays';
  test(name4, () async {
    final AdminRig rig = await start(name4);
    final Panel panel = await rig.openPanel();
    final SeatedRoom lobby = await rig.fullLobby();

    await panel.accept(<String, String>{'computer': 'off'}, 'computer off');
    expect(
      await rig.notice(),
      <String, Object?>{...noticeDefaults, 'computer': false},
      reason: rig.why2('/app-notice after computer off'),
    );

    final AdminWire solo = await rig.openWire();
    for (int i = 1; i <= 3; i++) {
      final Map<String, Object?> f = await rig.ask(
        solo,
        'play_computer',
        <String, Object?>{
          'name': 'Solo',
          'players': 2,
          'install': freshTestInstall(),
        },
      );
      rig.expectError(
        f,
        'COMPUTER_UNAVAILABLE',
        'play_computer number $i with computer off',
      );
    }
    rig.expectError(
      await rig.ask(
        lobby.guest!,
        'fill_computer',
        <String, Object?>{},
      ),
      'COMPUTER_UNAVAILABLE',
      'fill_computer from a non-host in a lobby (before NOT_HOST)',
    );
    rig.expectError(
      await rig.ask(lobby.host, 'fill_computer', <String, Object?>{}),
      'COMPUTER_UNAVAILABLE',
      'fill_computer from the host of a friends-only lobby (before '
          'WRONG_PHASE)',
    );
    rig.expectError(
      await rig.ask(
        solo,
        'play_computer',
        <String, Object?>{'name': 'Solo', 'players': '2'},
      ),
      'BAD_FIELD',
      'play_computer with players as a string (payload checks first)',
    );
    rig.expectError(
      await rig.ask(
        lobby.host,
        'fill_computer',
        <String, Object?>{'extra': 1},
      ),
      'BAD_FIELD',
      'fill_computer with a key (payload checks first)',
    );

    await panel.accept(<String, String>{'computer': 'on'}, 'computer on');
    expect(
      await rig.notice(),
      noticeDefaults,
      reason: rig.why2('/app-notice after computer on'),
    );
    rig.expectError(
      await rig.ask(lobby.guest!, 'fill_computer', <String, Object?>{}),
      'NOT_HOST',
      'fill_computer from a non-host once computer is on again',
    );
    solo.send('play_computer', <String, Object?>{
      'name': 'Solo',
      'players': 2,
      'install': freshTestInstall(),
    });
    final Map<String, Object?> started = await solo.untilType('game_started');
    expect(
      started['t'],
      'game_started',
      reason: rig.why2('play_computer on the same socket after computer on '
          'must start a game'),
    );
  });

  // ---------------------------------------------------------------------
  // 5. maintenance
  // ---------------------------------------------------------------------

  const String name5 = '5 maintenance on: five starters refused, everything '
      'else as before, precedence over the other switches';
  test(name5, () async {
    final AdminRig rig = await start(name5);
    final Panel panel = await rig.openPanel();

    final SeatedRoom full = await rig.fullLobby();
    final SeatedRoom playing = await rig.playingRoom();
    final SeatedRoom finished = await rig.playingRoom();
    rig.forceFinished(finished.code);
    final SeatedRoom joinable = await rig.hostRoom();

    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    expect(
      await rig.notice(),
      <String, Object?>{...noticeDefaults, 'maintenance': true},
      reason: rig.why2('/app-notice after maintenance on'),
    );

    final AdminWire fresh = await rig.openWire();
    rig.expectError(
      await rig.ask(fresh, 'create_room', <String, Object?>{
        'name': 'Maint',
        'players': 2,
        'install': freshTestInstall(),
      }),
      'MAINTENANCE',
      'create_room',
    );
    rig.expectError(
      await rig.ask(fresh, 'play_computer', <String, Object?>{
        'name': 'Maint',
        'players': 2,
        'install': freshTestInstall(),
      }),
      'MAINTENANCE',
      'play_computer',
    );
    rig.expectError(
      await rig.ask(fresh, 'find_game', findGame('Maint')),
      'MAINTENANCE',
      'find_game without a ticket',
    );
    rig.expectError(
      await rig.ask(full.host, 'start_game', <String, Object?>{}),
      'MAINTENANCE',
      'start_game in a full lobby',
    );
    rig.expectError(
      await rig.ask(full.guest!, 'fill_computer', <String, Object?>{}),
      'MAINTENANCE',
      'fill_computer from a non-host (before NOT_HOST)',
    );
    rig.expectError(
      await rig.ask(finished.guest!, 'rematch', <String, Object?>{}),
      'MAINTENANCE',
      'rematch in a FINISHED room',
    );

    rig.expectError(
      await rig.ask(fresh, 'create_room', <String, Object?>{
        'name': 123,
        'players': 2,
      }),
      'BAD_FIELD',
      'create_room with a number for name (payload checks first)',
    );
    rig.expectError(
      await rig.ask(fresh, 'find_game', <String, Object?>{'name': 'NoInst'}),
      'BAD_FIELD',
      'find_game without install',
    );
    rig.expectError(
      await rig.ask(fresh, 'play_computer', <String, Object?>{
        'name': 'Maint',
        'players': '2',
      }),
      'BAD_FIELD',
      'play_computer with players as a string',
    );

    final AdminWire joiner = await rig.openWire();
    joiner.send('join_room', <String, Object?>{
      'code': joinable.code,
      'name': 'LateJoin',
      'install': freshTestInstall(),
    });
    final Map<String, Object?> joined = await joiner.untilType('seat_assigned');
    expect(
      joined['t'],
      'seat_assigned',
      reason: rig.why2('join_room into a lobby created before the switch '
          'must still seat'),
    );

    final AdminWire onTurn = rig.wireOfSeat(playing, playing.turnSeat!);
    final Map<String, Object?> rolled = await rig.ask(
      onTurn,
      'roll',
      <String, Object?>{},
    );
    expect(
      rolled['t'],
      'rolled',
      reason: rig.why2('a roll in a game in progress must be answered '
          '"rolled" during maintenance; got $rolled'),
    );
    final Object? legal = _d(rolled)['legal'];
    if (legal is List<Object?> && legal.isNotEmpty && legal.first is int) {
      final Map<String, Object?> moved = await rig.ask(
        onTurn,
        'move',
        <String, Object?>{'token': legal.first},
      );
      rig.expectNoError(moved, 'move in a game in progress');
    }

    final AdminWire again = await rig.openWire();
    final Map<String, Object?> resumed = await rig.ask(
      again,
      'resume',
      <String, Object?>{
        'code': playing.code,
        'seat_token': playing.guestToken,
      },
    );
    rig.expectNoError(resumed, 'resume during maintenance');

    await panel.accept(
      <String, String>{'matching': 'off', 'computer': 'off'},
      'matching and computer off under maintenance',
    );
    final AdminWire both = await rig.openWire();
    rig.expectError(
      await rig.ask(both, 'find_game', findGame('Both')),
      'MAINTENANCE',
      'find_game with matching also off (precedence)',
    );
    rig.expectError(
      await rig.ask(both, 'play_computer', <String, Object?>{
        'name': 'Both',
        'players': 2,
        'install': freshTestInstall(),
      }),
      'MAINTENANCE',
      'play_computer with computer also off (precedence)',
    );
    rig.expectError(
      await rig.ask(full.guest!, 'fill_computer', <String, Object?>{}),
      'MAINTENANCE',
      'fill_computer with computer also off (precedence)',
    );

    await panel.accept(
      <String, String>{
        'maintenance': 'off',
        'matching': 'on',
        'computer': 'on'
      },
      'maintenance off',
    );
    expect(
      await rig.notice(),
      noticeDefaults,
      reason: rig.why2('/app-notice after everything is back'),
    );
    final AdminWire last = await rig.openWire();
    last.send('create_room', <String, Object?>{
      'name': 'After',
      'players': 2,
      'install': freshTestInstall(),
    });
    final Map<String, Object?> made = await last.untilType('seat_assigned');
    expect(
      made['t'],
      'seat_assigned',
      reason: rig.why2('create_room must work again once maintenance is off'),
    );
  });

  // Section 34 item 2 lists "any other players" with the wrong shape as
  // BAD_FIELD, and 48.1 items 3 and 4 answer the switches "right after their
  // payload checks". Read strictly, players 3 is a payload check and the
  // answer is BAD_FIELD. Kept apart so the other cases do not hang on it.
  const String name4b = '4b computer off: play_computer with players 3 is '
      'BAD_FIELD (a payload check, 34 item 2)';
  test(name4b, () async {
    final AdminRig rig = await start(name4b);
    final Panel panel = await rig.openPanel();
    await panel.accept(<String, String>{'computer': 'off'}, 'computer off');
    final AdminWire solo = await rig.openWire();
    rig.expectError(
      await rig.ask(
        solo,
        'play_computer',
        <String, Object?>{'name': 'Solo', 'players': 3},
      ),
      'BAD_FIELD',
      'play_computer with 3 players and computer off',
    );
  });

  const String name5d = '5d maintenance on: play_computer with players 3 is '
      'BAD_FIELD (a payload check, 34 item 2)';
  test(name5d, () async {
    final AdminRig rig = await start(name5d);
    final Panel panel = await rig.openPanel();
    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    final AdminWire solo = await rig.openWire();
    rig.expectError(
      await rig.ask(
        solo,
        'play_computer',
        <String, Object?>{'name': 'Solo', 'players': 3},
      ),
      'BAD_FIELD',
      'play_computer with 3 players and maintenance on',
    );
  });

  // Section 48.1 item 5: a find_game naming a ticket the line does not hold is
  // a fresh find_game and meets the switches.
  const String name3c = '3c matching off: a find_game with a made-up ticket '
      'is MATCHING_UNAVAILABLE';
  test(name3c, () async {
    final AdminRig rig = await start(name3c);
    final Panel panel = await rig.openPanel();
    await panel.accept(<String, String>{'matching': 'off'}, 'matching off');
    final AdminWire stranger = await rig.openWire();
    rig.expectError(
      await rig.ask(stranger, 'find_game', <String, Object?>{
        ...findGame('Made'),
        'ticket': 'abcdefghijklmnopqrstuv',
      }),
      'MATCHING_UNAVAILABLE',
      'find_game with a made-up 22 character ticket and matching off',
    );
  });

  const String name5e = '5e maintenance on: a find_game with a made-up '
      'ticket is MAINTENANCE';
  test(name5e, () async {
    final AdminRig rig = await start(name5e);
    final Panel panel = await rig.openPanel();
    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    final AdminWire stranger = await rig.openWire();
    rig.expectError(
      await rig.ask(stranger, 'find_game', <String, Object?>{
        ...findGame('Made'),
        'ticket': 'abcdefghijklmnopqrstuv',
      }),
      'MAINTENANCE',
      'find_game with a made-up 22 character ticket and maintenance on',
    );
  });

  const String name5f = '5f maintenance on: create_room with players 5 or '
      'rules of the wrong type is BAD_FIELD';
  test(name5f, () async {
    final AdminRig rig = await start(name5f);
    final Panel panel = await rig.openPanel();
    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    final AdminWire solo = await rig.openWire();
    rig.expectError(
      await rig.ask(solo, 'create_room', <String, Object?>{
        'name': 'Five',
        'players': 5,
        'install': freshTestInstall(),
      }),
      'BAD_FIELD',
      'create_room with players 5 and maintenance on',
    );
    rig.expectError(
      await rig.ask(solo, 'create_room', <String, Object?>{
        'name': 'Rules',
        'players': 2,
        'rules': 'classic',
        'install': freshTestInstall(),
      }),
      'BAD_FIELD',
      'create_room with rules as a string and maintenance on',
    );
    rig.expectError(
      await rig.ask(solo, 'create_room', <String, Object?>{
        'name': 'Rules',
        'players': 2,
        'rules': <Object?>[1, 2],
        'install': freshTestInstall(),
      }),
      'BAD_FIELD',
      'create_room with rules as a list and maintenance on',
    );
  });

  const String name5b = '5b maintenance on: a ticket in the line is seated '
      'into a room that already exists';
  test(name5b, () async {
    final AdminRig rig = await start(name5b);
    final Panel panel = await rig.openPanel();
    final SeatedRoom open = await rig.hostRoom(open: true);
    await rig.joinGuest(open);
    final AdminWire waiting = await rig.openWire();
    waiting.send('find_game', findGame('Waiting'));
    await waiting.untilType('queued');

    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    open.guest!.send('leave_room', <String, Object?>{});
    final Map<String, Object?> seat = await waiting.untilType('seat_assigned');
    expect(
      seat['t'],
      'seat_assigned',
      reason: rig.why2('a ticket in the line must still be seated into an '
          'existing room during maintenance (48.1 item 4); got \$seat'),
    );
  });

  const String name5c = '5c maintenance on: two attached tickets do not '
      'make the two-strangers room';
  test(name5c, () async {
    final AdminRig rig = await start(name5c);
    final Panel panel = await rig.openPanel();
    final Map<String, String> payloadA = findGame('First');
    final AdminWire a = await rig.openWire();
    a.send('find_game', payloadA);
    final String ticketA = _d(await a.untilType('queued'))['ticket']! as String;

    final Res before = await rig.get('/admin', session: panel.session);
    final int sockets = rig.liveNumber(before, 'Sockets open')!;
    await a.close();
    await rig.waitUntil(
      () async {
        final Res page = await rig.get('/admin', session: panel.session);
        return rig.liveNumber(page, 'Sockets open') == sockets - 1;
      },
      'the server to notice the first socket closed (ticket detached)',
    );
    final AdminWire b = await rig.openWire();
    b.send('find_game', findGame('Second'));
    await b.untilType('queued');
    final Res mid = await rig.get('/admin', session: panel.session);
    final int roomsBefore = rig.liveNumber(mid, 'Rooms in lobby')!;
    expect(
      roomsBefore,
      0,
      reason: rig.why2('setup: one attached ticket must create no room'),
    );

    await panel.accept(<String, String>{'maintenance': 'on'}, 'maintenance on');
    final AdminWire a2 = await rig.openWire();
    final Map<String, Object?> back = await rig.ask(
      a2,
      'find_game',
      <String, Object?>{...payloadA, 'ticket': ticketA},
    );
    expect(
      back['t'],
      'queued',
      reason: rig.why2('re-attach with a ticket is not a new game; got $back'),
    );
    final List<Map<String, Object?>> seenA = await a2.sync();
    final List<Map<String, Object?>> seenB = await b.sync();
    for (final List<Map<String, Object?>> seen in <List<Map<String, Object?>>>[
      seenA,
      seenB,
    ]) {
      expect(
        seen.where((Map<String, Object?> f) => f['t'] == 'seat_assigned'),
        isEmpty,
        reason: rig.why2('no seat may be given from a room made during '
            'maintenance (48.1 item 4); saw $seen'),
      );
    }
    final Res after = await rig.get('/admin', session: panel.session);
    expect(
      rig.liveNumber(after, 'Rooms in lobby'),
      0,
      reason: rig.why2('the two-strangers room must not be created while '
          'maintenance is on; the live page shows ${after.shown}'),
    );
  });

  // ---------------------------------------------------------------------
  // 6. The announcement
  // ---------------------------------------------------------------------

  const String name6 = '6 announcement: showing with exact texts, waiting, '
      'the exact edges of showing, ended, cleared';
  test(name6, () async {
    final AdminRig rig = await start(name6);
    final Panel panel = await rig.openPanel();
    final DateTime base = wholeMinute(rig.clock.now);
    final DateTime past = base.subtract(const Duration(hours: 1));
    final DateTime future = base.add(const Duration(hours: 2));

    final Res ok = await panel.accept(
      panel.announcement(
        en: '  Server update tonight  ',
        ar: '  صيانة الليلة  ',
        from: formTime(past),
        until: formTime(future),
      ),
      'announcement, from past until future',
    );
    expect(
      ok.locationPath,
      '/admin/settings',
      reason: rig.why2('303 must point to /admin/settings; got '
          '"${ok.header('location')}"'),
    );
    final Map<String, Object?> shown = await rig.notice();
    expect(
      shown['announcement'],
      <String, Object?>{
        'en': 'Server update tonight',
        'ar': 'صيانة الليلة',
        'until': future.millisecondsSinceEpoch,
      },
      reason: rig.why2('announcement must hold exactly the trimmed texts and '
          'until in epoch ms; got $shown'),
    );
    expect(
      rig.liveText(
          await rig.get('/admin', session: panel.session), 'Announcement'),
      'showing',
      reason: rig.why2('the live page must say showing'),
    );
    final Map<String, Object?> file = _settingsDoc(rig);
    expect(file['announce_en'], 'Server update tonight');
    expect(file['announce_ar'], 'صيانة الليلة');
    expect(file['announce_from'], past.millisecondsSinceEpoch);
    expect(file['announce_until'], future.millisecondsSinceEpoch);

    final DateTime from2 = wholeMinute(rig.clock.now).add(
      const Duration(minutes: 3),
    );
    final DateTime until2 = from2.add(const Duration(minutes: 3));
    await panel.accept(
      panel.announcement(from: formTime(from2), until: formTime(until2)),
      'announcement with from in the future',
    );
    Future<void> expectState(String live, bool showing, String when) async {
      final Map<String, Object?> n = await rig.notice();
      if (showing) {
        expect(
          n['announcement'],
          <String, Object?>{
            'en': 'Planned work tonight',
            'ar': 'صيانة الليلة',
            'until': until2.millisecondsSinceEpoch,
          },
          reason: rig.why2('$when: the announcement must be showing; '
              'notice $n'),
        );
      } else {
        expect(
          n['announcement'],
          isNull,
          reason: rig.why2('$when: the announcement must be null; notice '
              '$n'),
        );
      }
      expect(
        rig.liveText(
            await rig.get('/admin', session: panel.session), 'Announcement'),
        live,
        reason: rig.why2('$when: the live page must say $live'),
      );
    }

    await expectState('waiting', false, 'before from');
    rig.clock.advance(
      from2.difference(rig.clock.now) - const Duration(milliseconds: 1),
    );
    await expectState('waiting', false, '1 ms before from');
    rig.clock.advance(const Duration(milliseconds: 1));
    await expectState('showing', true, 'exactly at from');
    rig.clock.advance(
      until2.difference(rig.clock.now) - const Duration(milliseconds: 1),
    );
    await expectState('showing', true, '1 ms before until');
    rig.clock.advance(const Duration(milliseconds: 1));
    await expectState('ended', false, 'exactly at until');
    rig.clock.advance(const Duration(hours: 1));
    await expectState('ended', false, 'an hour after until');

    final Panel again = await rig.openPanel();
    await again.accept(
      again.announcement(en: '', ar: '', from: '', until: ''),
      'clear with four empty fields',
    );
    expect(
      (await rig.notice())['announcement'],
      isNull,
      reason: rig.why2('a cleared announcement must read null'),
    );
    expect(
      rig.liveText(
          await rig.get('/admin', session: again.session), 'Announcement'),
      'none',
      reason: rig.why2('the live page must say none after a clear'),
    );
    final Map<String, Object?> cleared = _settingsDoc(rig);
    for (final String key in <String>[
      'announce_en',
      'announce_ar',
      'announce_from',
      'announce_until',
    ]) {
      expect(
        cleared.containsKey(key),
        isFalse,
        reason: rig.why2('after a clear settings.json must not hold $key; '
            'got ${rig.dirState().settingsText}'),
      );
    }
  });

  const String name6b = '6b announcement: either time may be left open';
  test(name6b, () async {
    final AdminRig rig = await start(name6b);
    final Panel panel = await rig.openPanel();
    final DateTime base = wholeMinute(rig.clock.now);
    final String past = formTime(base.subtract(const Duration(hours: 1)));
    final DateTime futureTime = base.add(const Duration(hours: 1));

    await panel.accept(panel.announcement(), 'no times at all');
    expect(
      (await rig.notice())['announcement'],
      <String, Object?>{
        'en': 'Planned work tonight',
        'ar': 'صيانة الليلة',
        'until': null,
      },
      reason: rig.why2('no times: showing, until null'),
    );
    await panel.accept(panel.announcement(from: past), 'from only, in past');
    expect(
      ((await rig.notice())['announcement']! as Map<String, Object?>)['until'],
      isNull,
      reason: rig.why2('from only: showing, until null'),
    );
    await panel.accept(
      panel.announcement(until: formTime(futureTime)),
      'until only, in the future',
    );
    expect(
      ((await rig.notice())['announcement']! as Map<String, Object?>)['until'],
      futureTime.millisecondsSinceEpoch,
      reason: rig.why2('until only: showing, until in epoch ms'),
    );
    expect(
      _settingsDoc(rig).containsKey('announce_from'),
      isFalse,
      reason: rig.why2('an empty from must leave the key out of the file'),
    );
  });

  // ---------------------------------------------------------------------
  // 7. Announcement refusals
  // ---------------------------------------------------------------------

  const String name7 = '7 announcement refusals: each is 400 and changes '
      'nothing, exactly 280 characters is accepted';
  test(name7, () async {
    final AdminRig rig = await start(name7);
    final Panel panel = await rig.openPanel();
    final DateTime base = wholeMinute(rig.clock.now);
    final String early = formTime(base.add(const Duration(hours: 1)));
    final String late = formTime(base.add(const Duration(hours: 2)));
    Map<String, String> valid({
      String? en,
      String? ar,
      String? from,
      String? until,
    }) =>
        panel.announcement(
          en: en ?? 'English words',
          ar: ar ?? 'كلمات عربية',
          from: from ?? early,
          until: until ?? late,
        );

    final Map<String, Map<String, String>> refusals =
        <String, Map<String, String>>{
      'only announce_en sent': <String, String>{'announce_en': 'English'},
      'only announce_ar sent': <String, String>{'announce_ar': 'كلمات'},
      'only the times sent': <String, String>{
        'announce_from': early,
        'announce_until': late,
      },
      'three of four fields (announce_until missing)': <String, String>{
        'announce_en': 'English',
        'announce_ar': 'كلمات',
        'announce_from': early,
      },
      'en set, ar empty': valid(ar: ''),
      'ar set, en empty': valid(en: ''),
      'en only whitespace': valid(en: '   '),
      'ar only whitespace': valid(ar: '   '),
      'texts empty but a time set': panel.announcement(
        en: '',
        ar: '',
        from: early,
        until: late,
      ),
      'en 281 characters': valid(en: 'a' * 281),
      'ar 281 characters': valid(ar: 'ب' * 281),
      'en 141 surrogate pairs (282 code units)': valid(en: astral * 141),
      'en 280 characters and one more': valid(en: '${'a' * 280}b'),
      'en with a line feed': valid(en: 'one\ntwo'),
      'en with a carriage return': valid(en: 'one\rtwo'),
      'ar with a line break': valid(ar: 'كلمة\r\nكلمة'),
      'en with a tab': valid(en: 'one\ttwo'),
      'en with NUL': valid(en: 'one${units(const <int>[0])}two'),
      'en with DEL': valid(en: 'one${units(const <int>[0x7F])}two'),
      'en with U+0085': valid(en: 'one${units(const <int>[0x85])}two'),
      'en with U+202E': valid(en: 'one${units(const <int>[0x202E])}two'),
      'ar with U+202A': valid(ar: 'كلمة${units(const <int>[0x202A])}كلمة'),
      'en with U+2066': valid(en: 'one${units(const <int>[0x2066])}two'),
      'en with U+2069': valid(en: 'one${units(const <int>[0x2069])}two'),
      'en with U+200B': valid(en: 'one${units(const <int>[0x200B])}two'),
      'ar with U+200C': valid(ar: 'كلمة${units(const <int>[0x200C])}كلمة'),
      'en with U+200D': valid(en: 'one${units(const <int>[0x200D])}two'),
      'en with U+2060': valid(en: 'one${units(const <int>[0x2060])}two'),
      'en with U+FEFF': valid(en: 'one${units(const <int>[0xFEFF])}two'),
      'from equal to until': valid(from: early, until: early),
      'from after until': valid(from: late, until: early),
    };
    for (final String bad in <String>[
      '2026-12-19 10:00',
      '2026-12-19T10:00:00',
      '2026-12-19T10:00Z',
      '2026-12-19T10:00+04:00',
      '19/12/2026 10:00',
      '2026-12-19',
      '10:00',
      'soon',
      '2026-12-19T25:00',
      '2026-13-19T10:00',
      '2026-12-19T10:60',
      '2026-12-32T10:00',
      '26-12-19T10:00',
      '1766142000000',
    ]) {
      refusals['announce_from "$bad"'] = valid(from: bad);
      refusals['announce_until "$bad"'] = valid(until: bad);
    }

    // Writes are only taken within 10 minutes of sign-in and every post moves
    // the fake clock seven seconds. One pass is about 60 posts (7 minutes), so
    // each pass and each accept below starts from a fresh sign-in.
    Panel current = panel;
    Future<void> refuseOne(Map<String, String> form, String what) =>
        current.refuse(form, what);

    Future<void> runAll(String phase) async {
      for (final MapEntry<String, Map<String, String>> r in refusals.entries) {
        await refuseOne(r.value, '$phase / ${r.key}');
      }
    }

    await runAll('no announcement set');
    expect(
      (await rig.notice())['announcement'],
      isNull,
      reason: rig.why2('refusals must leave no announcement'),
    );

    current = await rig.openPanel();
    await current.accept(valid(), 'a valid announcement');
    current = await rig.openPanel();
    final DirState set = rig.dirState();
    final Map<String, Object?> noticeSet = await rig.notice();
    await runAll('announcement already set');
    expect(
      rig.dirState(),
      set,
      reason: rig.why2('refusals must not touch an announcement that is '
          'set; was $set'),
    );
    expect(
      await rig.notice(),
      noticeSet,
      reason: rig.why2('refusals must not change /app-notice'),
    );

    current = await rig.openPanel();
    final Map<String, String> accepted = <String, String>{
      '280 ASCII characters after trimming': '  ${'a' * 280}  ',
      '140 surrogate pairs (280 code units)': astral * 140,
      '1 character': 'x',
    };
    for (final MapEntry<String, String> a in accepted.entries) {
      await current.accept(valid(en: a.value), 'en: ${a.key}');
      expect(
        _settingsDoc(rig)['announce_en'],
        a.value.trim(),
        reason: rig.why2('en: ${a.key} must be stored trimmed and whole'),
      );
      await current.accept(valid(ar: a.value), 'ar: ${a.key}');
      expect(
        _settingsDoc(rig)['announce_ar'],
        a.value.trim(),
        reason: rig.why2('ar: ${a.key} must be stored trimmed and whole'),
      );
    }
    await current.accept(valid(ar: 'ب' * 280), 'ar 280 characters');
    // The window opens an hour ahead of the fake clock; move into it.
    rig.clock.advance(const Duration(minutes: 90));
    final Map<String, Object?> n = await rig.notice();
    expect(
      (n['announcement']! as Map<String, Object?>)['ar'],
      'ب' * 280,
      reason: rig.why2('280 Arabic characters must be kept whole'),
    );
  });

  const String name7b = '7b switch values outside on and off are 400 and '
      'change nothing';
  test(name7b, () async {
    final AdminRig rig = await start(name7b);
    final Panel panel = await rig.openPanel();
    for (final String key in <String>[
      'chat',
      'matching',
      'computer',
      'maintenance',
    ]) {
      for (final String value in <String>[
        'maybe',
        'ON',
        'Off',
        '',
        'true',
        'yes',
        '1',
        'on ',
        'on,off',
      ]) {
        await panel.refuse(<String, String>{key: value}, '$key="$value"');
      }
    }
    expect(
      await rig.notice(),
      noticeDefaults,
      reason: rig.why2('refused forms must leave /app-notice at defaults'),
    );
  });

  // ---------------------------------------------------------------------
  // 8. Audit
  // ---------------------------------------------------------------------

  const String name8 = '8 audit: one line per changed key, none for a post '
      'that changes nothing';
  test(name8, () async {
    final AdminRig rig = await start(name8);
    final Panel panel = await rig.openPanel();
    final int login = rig.dirState().auditLines.length;
    expect(login, 1, reason: rig.why2('setup: the sign-in line'));

    await panel.accept(
      <String, String>{'maintenance': 'on', 'chat': 'off'},
      'maintenance and chat together',
    );
    final List<Map<String, Object?>> two = _auditAfter(rig, login);
    expect(
      two.map((Map<String, Object?> l) => l['key']).toSet(),
      <Object?>{'maintenance', 'chat'},
      reason: rig.why2('two lines for two keys expected; got $two'),
    );
    expect(
      two,
      hasLength(2),
      reason: rig.why2('exactly two lines expected; got $two'),
    );
    for (final Map<String, Object?> line in two) {
      expect(line.containsKey('before'), isTrue, reason: rig.why2('$line'));
      expect(line.containsKey('after'), isTrue, reason: rig.why2('$line'));
      expect(line['admin'], accountHashOf(adminSub).substring(0, 12));
      expect(
        (line['at'] as String?)?.endsWith('Z'),
        isTrue,
        reason: rig.why2('"at" must be ISO-8601 UTC; got $line'),
      );
    }
    final Map<String, Map<String, Object?>> byKey =
        <String, Map<String, Object?>>{
      for (final Map<String, Object?> l in two) l['key']! as String: l,
    };
    expect(byKey['maintenance']!['after'], 'on', reason: rig.why2('$two'));
    expect(byKey['chat']!['after'], 'off', reason: rig.why2('$two'));

    int count = rig.dirState().auditLines.length;
    await panel.accept(<String, String>{'chat': 'on'}, 'chat back on');
    final List<Map<String, Object?>> one = _auditAfter(rig, count);
    expect(one, hasLength(1), reason: rig.why2('one line expected; got $one'));
    expect(one.single['key'], 'chat');
    expect(one.single['before'], 'off', reason: rig.why2('$one'));
    expect(one.single['after'], 'on', reason: rig.why2('$one'));

    count = rig.dirState().auditLines.length;
    final DateTime base = wholeMinute(rig.clock.now);
    final DateTime from = base.subtract(const Duration(hours: 1));
    final DateTime until = base.add(const Duration(hours: 1));
    await panel.accept(
      panel.announcement(
        en: 'English words',
        ar: 'كلمات عربية',
        from: formTime(from),
        until: formTime(until),
      ),
      'announcement set',
    );
    final List<Map<String, Object?>> four = _auditAfter(rig, count);
    expect(four, hasLength(4), reason: rig.why2('four lines; got $four'));
    final Map<String, Map<String, Object?>> ann =
        <String, Map<String, Object?>>{
      for (final Map<String, Object?> l in four) l['key']! as String: l,
    };
    expect(
      ann.keys.toSet(),
      <String>{'announce_en', 'announce_ar', 'announce_from', 'announce_until'},
      reason: rig.why2('the four keys each on their own line; got $four'),
    );
    for (final Map<String, Object?> l in four) {
      expect(l['before'], isNull, reason: rig.why2('before was unset: $l'));
    }
    expect(ann['announce_en']!['after'], 'English words');
    expect(ann['announce_ar']!['after'], 'كلمات عربية');
    expect(ann['announce_from']!['after'], from.millisecondsSinceEpoch);
    expect(ann['announce_until']!['after'], until.millisecondsSinceEpoch);

    count = rig.dirState().auditLines.length;
    await panel.accept(
      panel.announcement(
        en: 'Other English words',
        ar: 'كلمات عربية',
        from: formTime(from),
        until: formTime(until),
      ),
      'only the English text changed',
    );
    final List<Map<String, Object?>> en = _auditAfter(rig, count);
    expect(en, hasLength(1), reason: rig.why2('one line; got $en'));
    expect(en.single['key'], 'announce_en');
    expect(en.single['before'], 'English words');
    expect(en.single['after'], 'Other English words');

    final DirState steady = rig.dirState();
    final Res same = await panel.post(<String, String>{
      'maintenance': 'on',
      'chat': 'on',
      ...panel.announcement(
        en: 'Other English words',
        ar: 'كلمات عربية',
        from: formTime(from),
        until: formTime(until),
      ),
    });
    expect(
      same.status,
      lessThan(400),
      reason: rig.why2('a valid form that changes nothing is not an error; '
          'got ${same.shown}'),
    );
    expect(
      rig.dirState(),
      steady,
      reason: rig.why2('a post that changes nothing must write no audit line '
          'and leave settings.json alone; was $steady, now '
          '${rig.dirState()}'),
    );

    count = rig.dirState().auditLines.length;
    await panel.accept(
      <String, String>{'maintenance': 'on', 'min_build': '5'},
      'one changed key among unchanged ones',
    );
    final List<Map<String, Object?>> mixed = _auditAfter(rig, count);
    expect(
      mixed.map((Map<String, Object?> l) => l['key']).toList(),
      <Object?>['min_build'],
      reason: rig.why2('only the changed key may be audited; got $mixed'),
    );
  });

  // ---------------------------------------------------------------------
  // 9. Persistence
  // ---------------------------------------------------------------------

  const String name9 = '9 persistence: all five survive a restart';
  test(name9, () async {
    final AdminRig rig = await start(name9);
    final Panel panel = await rig.openPanel();
    final DateTime base = wholeMinute(rig.clock.now);
    final DateTime until = base.add(const Duration(hours: 3));
    await panel.accept(<String, String>{
      'chat': 'off',
      'matching': 'off',
      'computer': 'off',
      'maintenance': 'on',
      ...panel.announcement(
        en: 'English words',
        ar: 'كلمات عربية',
        from: formTime(base.subtract(const Duration(hours: 1))),
        until: formTime(until),
      ),
    }, 'all five');
    final Map<String, Object?> expected = <String, Object?>{
      'maintenance': true,
      'chat': false,
      'matching': false,
      'computer': false,
      'ads': null,
      'announcement': <String, Object?>{
        'en': 'English words',
        'ar': 'كلمات عربية',
        'until': until.millisecondsSinceEpoch,
      },
    };
    expect(
      await rig.notice(),
      expected,
      reason: rig.why2('setup: /app-notice after setting all five'),
    );

    final AdminRig again = await start(name9, adminDir: rig.adminDir);
    expect(
      await again.notice(),
      expected,
      reason: again.why2('a new server on the same directory must start '
          'with all five settings'),
    );
    final AdminWire wire = await again.openWire();
    again.expectError(
      await again.ask(wire, 'find_game', findGame('Restart')),
      'MAINTENANCE',
      'the restarted server must refuse a new game',
    );
  });

  const String name9b = '9b persistence: a good file is read, a bad one is '
      'set aside and the server starts on defaults';
  test(name9b, () async {
    final DateTime base = wholeMinute(testNow);
    final int until = base.add(const Duration(hours: 2)).millisecondsSinceEpoch;
    final AdminRig good = await start(
      name9b,
      settingsJson: jsonEncode(<String, Object?>{
        'chat': 'off',
        'matching': 'off',
        'computer': 'on',
        'maintenance': 'on',
        'announce_en': 'English words',
        'announce_ar': 'كلمات عربية',
        'announce_until': until,
      }),
    );
    expect(
      await good.notice(),
      <String, Object?>{
        'maintenance': true,
        'chat': false,
        'matching': false,
        'computer': true,
        'ads': null,
        'announcement': <String, Object?>{
          'en': 'English words',
          'ar': 'كلمات عربية',
          'until': until,
        },
      },
      reason: good.why2('a good settings file must be read'),
    );
    expect(
      good.adminDir.listSync().whereType<File>().where(
          (File f) => f.uri.pathSegments.last.startsWith('settings.json.bad-')),
      isEmpty,
      reason: good.why2('a good file must not be set aside'),
    );

    final Map<String, String> bad = <String, String>{
      'maintenance "yes"': '{"maintenance":"yes"}',
      'chat a bool': '{"chat":true}',
      'matching a number': '{"matching":1}',
      'computer "ON"': '{"computer":"ON"}',
      'announce_en without announce_ar': '{"announce_en":"only english"}',
      'announce_ar without announce_en': '{"announce_ar":"only arabic"}',
      'times without texts': '{"announce_from":1000,"announce_until":2000}',
      'a time as a string':
          '{"announce_en":"a","announce_ar":"b","announce_from":"2026-01-01"}',
      'a text over 280': jsonEncode(<String, Object?>{
        'announce_en': 'a' * 281,
        'announce_ar': 'b',
      }),
    };
    for (final MapEntry<String, String> b in bad.entries) {
      final AdminRig rig = await start(
        name9b,
        settingsJson: b.value,
      );
      final List<File> aside = rig.adminDir
          .listSync()
          .whereType<File>()
          .where((File f) =>
              f.uri.pathSegments.last.startsWith('settings.json.bad-'))
          .toList();
      expect(
        aside,
        hasLength(1),
        reason: rig.why2('[${b.key}] the file must be set aside as '
            'settings.json.bad-<epoch>; directory holds '
            '${rig.adminDir.listSync()}'),
      );
      expect(
        aside.single.readAsStringSync(),
        b.value,
        reason: rig.why2('[${b.key}] the set-aside file must be the '
            'original bytes'),
      );
      expect(
        await rig.notice(),
        noticeDefaults,
        reason: rig.why2('[${b.key}] the server must start on defaults'),
      );
    }
  });

  // ---------------------------------------------------------------------
  // 10. Write guards
  // ---------------------------------------------------------------------

  const String name10 = '10 write guards: no token or a wrong one is 403, a '
      'stale session goes to sign-in, nothing changes';
  test(name10, () async {
    final AdminRig rig = await start(name10);
    final Panel panel = await rig.openPanel();
    final DateTime base = wholeMinute(rig.clock.now);
    final Map<String, Map<String, String>> forms =
        <String, Map<String, String>>{
      'chat': <String, String>{'chat': 'off'},
      'matching': <String, String>{'matching': 'off'},
      'computer': <String, String>{'computer': 'off'},
      'maintenance': <String, String>{'maintenance': 'on'},
      'announcement': panel.announcement(
        from: formTime(base.subtract(const Duration(hours: 1))),
        until: formTime(base.add(const Duration(hours: 1))),
      ),
    };
    final DirState before = rig.dirState();
    for (final MapEntry<String, Map<String, String>> f in forms.entries) {
      final Res none = await rig.post(
        '/admin/settings',
        f.value,
        session: panel.session,
      );
      expect(
        none.status,
        403,
        reason: rig.why2('[${f.key}] a write without t must be 403; got '
            '${none.shown}'),
      );
      for (final String wrong in <String>['wrong-token', '', '${panel.t}x']) {
        final Res bad = await rig.post(
          '/admin/settings',
          <String, String>{'t': wrong, ...f.value},
          session: panel.session,
        );
        expect(
          bad.status,
          403,
          reason: rig.why2('[${f.key}] a write with t="$wrong" must be 403; '
              'got ${bad.shown}'),
        );
      }
      expect(
        rig.dirState(),
        before,
        reason: rig.why2('[${f.key}] a refused write must change nothing; '
            'was $before, now ${rig.dirState()}'),
      );
    }
    expect(await rig.notice(), noticeDefaults);

    rig.clock.advance(const Duration(minutes: 11));
    for (final MapEntry<String, Map<String, String>> f in forms.entries) {
      final Res stale = await panel.post(f.value);
      expect(
        stale.status,
        303,
        reason: rig.why2('[${f.key}] a write 11 minutes after sign-in must '
            'answer 303; got ${stale.shown}'),
      );
      expect(
        stale.locationPath,
        '/admin/login',
        reason: rig.why2('[${f.key}] the stale write must go to '
            '/admin/login; got "${stale.header('location')}"'),
      );
    }
    expect(
      rig.dirState(),
      before,
      reason: rig.why2('stale writes must change nothing; was $before, now '
          '${rig.dirState()}'),
    );
    expect(
      await rig.notice(),
      noticeDefaults,
      reason: rig.why2('stale writes must not move /app-notice'),
    );
  });

  // ---------------------------------------------------------------------
  // 11. The pages
  // ---------------------------------------------------------------------

  const String name11 = '11 pages: five new live rows in order after the '
      'eleven, an input for each of the eight fields';
  test(name11, () async {
    final AdminRig rig = await start(name11);
    final Panel panel = await rig.openPanel();

    final Res defaults = await rig.get('/admin', session: panel.session);
    final List<String> labels = rig.liveLabels(defaults);
    expect(
      labels.sublist(labels.length - newLiveLabels.length),
      newLiveLabels,
      reason: rig.why2('the last five rows of the live page must be '
          '$newLiveLabels; got $labels'),
    );
    final int firstNew = labels.indexOf('Chat');
    for (final String old in _oldLiveLabels) {
      expect(
        labels.indexOf(old),
        allOf(greaterThanOrEqualTo(0), lessThan(firstNew)),
        reason: rig.why2('the existing row "$old" must stay before the new '
            'rows; labels $labels'),
      );
    }
    final Map<String, String> wanted = <String, String>{
      'Chat': 'on',
      'Matching': 'on',
      'Computer play': 'on',
      'Maintenance': 'off',
      'Ads': 'off',
      'Announcement': 'none',
    };
    wanted.forEach((String label, String value) {
      expect(
        defaults.body,
        contains('<dt>$label</dt><dd>$value</dd>'),
        reason: rig.why2('defaults: expected <dt>$label</dt><dd>$value</dd>; '
            'got ${defaults.shown}'),
      );
    });

    final DateTime base = wholeMinute(rig.clock.now);
    await panel.accept(<String, String>{
      'chat': 'off',
      'matching': 'off',
      'computer': 'on',
      'maintenance': 'on',
      ...panel.announcement(
        from: formTime(base.subtract(const Duration(hours: 1))),
        until: formTime(base.add(const Duration(hours: 1))),
      ),
    }, 'values for the live rows');
    final Res changed = await rig.get('/admin', session: panel.session);
    <String, String>{
      'Chat': 'off',
      'Matching': 'off',
      'Computer play': 'on',
      'Maintenance': 'on',
      'Announcement': 'showing',
    }.forEach((String label, String value) {
      expect(
        changed.body,
        contains('<dt>$label</dt><dd>$value</dd>'),
        reason: rig.why2('after the change: expected '
            '<dt>$label</dt><dd>$value</dd>; got ${changed.shown}'),
      );
    });

    final Res settings =
        await rig.get('/admin/settings', session: panel.session);
    expect(settings.status, 200, reason: rig.why2(settings.shown));
    for (final String field in switchFields) {
      expect(
        RegExp('name="$field"').hasMatch(settings.body),
        isTrue,
        reason: rig.why2('the settings page must carry a control named '
            '"$field"; got ${settings.shown}'),
      );
    }
    expect(
      RegExp('datetime-local').allMatches(settings.body).length,
      greaterThanOrEqualTo(2),
      reason: rig.why2('two datetime-local inputs expected'),
    );
    expect(
      settings.body,
      contains('UTC'),
      reason: rig.why2('the page must say the times are UTC'),
    );
    expect(
      settings.body.toLowerCase(),
      contains('no new game'),
      reason: rig.why2('the page must say in a line what maintenance does '
          '(no new game begins, games in progress finish)'),
    );
  });

  // ---------------------------------------------------------------------
  // 12. Fairness
  // ---------------------------------------------------------------------

  const String name12 =
      '12 fairness: adminRoutes is still exactly the 47.3 and 50.9 '
      'table';
  test(name12, () {
    expect(
      adminRoutes,
      const <(String, String)>[
        ('GET', '/admin/login'),
        ('POST', '/admin/login'),
        ('GET', '/admin'),
        ('GET', '/admin/settings'),
        ('POST', '/admin/settings'),
        ('GET', '/admin/audit'),
        ('POST', '/admin/logout'),
        ('GET', '/admin/quick'),
        ('GET', '/admin/quick/new'),
        ('POST', '/admin/quick/new'),
        ('GET', '/admin/quick/edit'),
        ('POST', '/admin/quick/edit'),
        ('POST', '/admin/quick/builtins'),
        ('GET', '/admin/groups'),
        ('POST', '/admin/groups'),
        ('GET', '/admin/suggestions'),
        ('POST', '/admin/suggestions'),
        // X308: section 51.4, photo moderation.
        ('GET', '/admin/photos'),
        ('POST', '/admin/photos'),
      ],
      reason: '[$name12] adminRoutes must stay the seven rows of 47.3 in '
          'order (48 adds no path), then the ten rows of 50.9. Reproduce: cd packages/ludo_server && '
          'flock /tmp/ludo-suite.lock dart test '
          'test/x266a2_admin_switches_test.dart -n "$name12"',
    );
  });
}
