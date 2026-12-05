// Order 750t: docs/PROTOCOL.md section 43 items 3 and 4, written from the
// section text alone: one live seat per install.
//
//   While an install holds a seat in a room that is LOBBY or PLAYING, any of
//   create_room, join_room (by code or by link), find_game and play_computer
//   that carries that same install is refused with ALREADY_IN_ROOM
//   { "room": "<CODE>" }. A FINISHED room, a retired seat (left, kicked) and
//   a reaped room do not count. A join to the room it is already in is
//   refused the same way. resume is never refused. The check runs after the
//   per-IP rate limit and before the payload checks, so a refused request
//   creates nothing, counts no typed-code attempt and no strike. A request
//   with no install is not checked. The connection stays open and the live
//   socket of the held seat is never touched.
//
// Real WireServer, real sockets, FakeClock. Every scenario names its row,
// its request kind and its state, and the reproduce line of the harness
// carries the exact `dart test -n` to re-run it.
//
// AMBIGUITY (listed in the order's report):
//   A1  "admitted" is read as: the first frame back is not an error. For
//       find_game that is `queued` or `seat_assigned` (the section does not
//       say which, it depends on the open rooms).
//   A2  a request with no install: create_room, a link join and play_computer
//       are admitted (their install is optional); a code join with no install
//       is BAD_FIELD (section 32 item 14), and find_game with no install is
//       only required not to be ALREADY_IN_ROOM.
//   A3  "admitted after a kick" is read for a seat kicked in LOBBY and, under
//       ruleset 2026-11, in PLAYING.

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'c750_harness.dart';

const String _file = 'test/c750_one_room_per_install_test.dart';

void _s(String name, Future<void> Function(C750Rig r) body,
        {String ruleset = '2026-10'}) =>
    c750Scenario(_file, name, body, ruleset: ruleset, useStore: true);

enum Kind { create, joinCode, joinLink, find, computer }

String _wireType(Kind k) => switch (k) {
      Kind.create => 'create_room',
      Kind.joinCode || Kind.joinLink => 'join_room',
      Kind.find => 'find_game',
      Kind.computer => 'play_computer',
    };

String _label(Kind k) => switch (k) {
      Kind.create => 'create_room',
      Kind.joinCode => 'join_room(code)',
      Kind.joinLink => 'join_room(link)',
      Kind.find => 'find_game',
      Kind.computer => 'play_computer',
    };

/// A held seat of [holderDev] in room [roomA], plus the host of that room.
class World {
  World(this.r, this.state, this.roomA, this.hostA, this.holder, this.dev);

  final C750Rig r;
  final String state;
  final String roomA;
  final Held hostA;
  final Held holder;
  final Dev dev;

  String get repro => '$state seat of install ${dev.install} in room $roomA';
}

/// Room A with a host and a guest holder; PLAYING when [playing].
Future<World> world(C750Rig r, {required bool playing}) async {
  final Held hostA = await r.host(players: 2, name: 'HostA');
  final Dev dev = r.dev('holder');
  final Held holder = await r
      .join(<String, Object?>{'link': hostA.linkId}, dev, name: 'Holder');
  await hostA.c.sync();
  await holder.c.sync();
  if (playing) {
    await r.start(hostA, <C700Client>[hostA.c, holder.c]);
  }
  return World(
      r, playing ? 'PLAYING' : 'LOBBY', hostA.code, hostA, holder, dev);
}

/// The data of [k] for [install] (null leaves the key out), aimed at [target]
/// for the two join kinds.
Map<String, Object?> payload(Kind k,
    {String? install, Held? target, String name = 'Asker'}) {
  return <String, Object?>{
    'name': name,
    if (k == Kind.create || k == Kind.computer) 'players': 2,
    if (k == Kind.joinCode) 'code': target!.code,
    if (k == Kind.joinLink) 'link': target!.linkId,
    if (install != null) 'install': install,
  };
}

int _tickets(C750Rig r) =>
    ((r.registry as dynamic).line.tickets as Iterable<dynamic>).length;

/// Fires [k] on a new socket from [ip]; returns the socket, the id and the
/// first frame.
Future<(C700Client, String, Map<String, Object?>)> fire(
    C750Rig r, Kind k, String ip,
    {String? install, Held? target}) async {
  final C700Client c = await r.open(ip, 'ask-${_label(k)}');
  final String id =
      c.send(_wireType(k), payload(k, install: install, target: target));
  return (c, id, await c.next());
}

/// A room to aim the join kinds at, hosted by someone else.
Future<Held> target(C750Rig r) => r.host(players: 4, name: 'TargetHost');

String _strikeFile(C750Rig r) =>
    r.storeFile.existsSync() ? r.storeFile.readAsStringSync() : '';

void _expectRefused(
    Map<String, Object?> f, String id, String roomA, String row) {
  expectError(f, 'ALREADY_IN_ROOM', '$row: item 3');
  expect(fd(f)['room'], roomA,
      reason: '$row: item 3: ALREADY_IN_ROOM carries the code of the room '
          'the install is still in ($roomA); got ${fdesc(f)}');
  expect(f['re'], id,
      reason: '$row: the refusal answers the request (re=$id); got '
          '${fdesc(f)}');
}

void _expectAdmitted(Map<String, Object?> f, Kind k, String row) {
  expect(f['t'], isNot('error'),
      reason: '$row: item 3: ${_label(k)} must be admitted; got ${fdesc(f)}');
  if (k == Kind.create ||
      k == Kind.joinCode ||
      k == Kind.joinLink ||
      k == Kind.computer) {
    expect(f['t'], 'seat_assigned',
        reason: '$row: ${_label(k)} seats at once; got ${fdesc(f)}');
  } else {
    expect(<String>['queued', 'seat_assigned'], contains(f['t']),
        reason: '$row: find_game answers queued or seats; got ${fdesc(f)}');
  }
}

/// The checks that go with every refusal: nothing created, nothing queued,
/// nothing struck, the held socket untouched, the asking socket still open.
class Baseline {
  Baseline(this.rooms, this.tickets, this.strikes);

  final int rooms;
  final int tickets;
  final String strikes;

  static Baseline of(C750Rig r) =>
      Baseline(r.registry.roomCount, _tickets(r), _strikeFile(r));
}

Future<void> _expectNothingElse(
    C750Rig r, World w, Baseline b, C700Client asker, String row) async {
  expect(r.registry.roomCount, b.rooms,
      reason: '$row: item 3: a refused request creates no room; rooms were '
          '${b.rooms}, now ${r.registry.roomCount} (${w.repro})');
  expect(_tickets(r), b.tickets,
      reason: '$row: item 3: a refused request creates no ticket; tickets '
          'were ${b.tickets}, now ${_tickets(r)} (${w.repro})');
  expect(_strikeFile(r), b.strikes,
      reason: '$row: item 3: a refused request counts no strike; the strike '
          'store changed (${w.repro})');
  expect(await asker.sync(), isEmpty,
      reason: '$row: the refused connection stays open and gets nothing '
          'more (${w.repro})');
  final List<Map<String, Object?>> held = await w.holder.c.sync();
  expect(held, isEmpty,
      reason: '$row: item 3: the live socket of the held seat is never '
          'touched; it received ${fdescAll(held)} (${w.repro})');
  expect(w.holder.c.closed, isFalse,
      reason: '$row: the held socket must stay up (${w.repro})');
  final Room? room = r.registry.lookup(w.roomA);
  expect(room, isNotNull, reason: '$row: room ${w.roomA} must still exist');
  expect(room!.seats.any((Seat s) => s.seat == w.holder.seat && s.connected),
      isTrue,
      reason: '$row: the held seat must still be connected (${w.repro})');
}

void main() {
  // -------------------------------------------------------------------
  // Refusals: every kind, both states
  // -------------------------------------------------------------------
  for (final bool playing in <bool>[false, true]) {
    for (final Kind k in Kind.values) {
      final String st = playing ? 'PLAYING' : 'LOBBY';
      _s('R-${_label(k)} refused while the install holds a $st seat',
          (C750Rig r) async {
        final World w = await world(r, playing: playing);
        final Held t = await target(r);
        final Baseline b = Baseline.of(r);
        final (C700Client c, String id, Map<String, Object?> f) =
            await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
        _expectRefused(f, id, w.roomA, 'R-${_label(k)}-$st');
        await _expectNothingElse(r, w, b, c, 'R-${_label(k)}-$st');
        // Replayed: the same request again is refused the same way.
        final String id2 =
            c.send(_wireType(k), payload(k, install: w.dev.install, target: t));
        _expectRefused(
            await c.next(), id2, w.roomA, 'R-${_label(k)}-$st replay');
        await _expectNothingElse(r, w, b, c, 'R-${_label(k)}-$st replay');
      });
    }
  }

  for (final bool playing in <bool>[false, true]) {
    final String st = playing ? 'PLAYING' : 'LOBBY';
    for (final Kind k in <Kind>[Kind.joinCode, Kind.joinLink]) {
      _s('S-${_label(k)} to the room it is already in is refused ($st)',
          (C750Rig r) async {
        final World w = await world(r, playing: playing);
        final Baseline b = Baseline.of(r);
        final (C700Client c, String id, Map<String, Object?> f) =
            await fire(r, k, w.dev.ip, install: w.dev.install, target: w.hostA);
        _expectRefused(f, id, w.roomA, 'S-${_label(k)}-$st');
        await _expectNothingElse(r, w, b, c, 'S-${_label(k)}-$st');
      });
    }
  }

  for (final Kind k in Kind.values) {
    _s('H-${_label(k)} the host of a room holds the install too',
        (C750Rig r) async {
      final String install = r.freshInstall('hostinst');
      final Held h = await r.host(install: install, players: 2);
      final Held t = await target(r);
      final int rooms = r.registry.roomCount;
      final (C700Client c, String id, Map<String, Object?> f) =
          await fire(r, k, r.freshIp(), install: install, target: t);
      _expectRefused(f, id, h.code, 'H-${_label(k)}');
      expect(r.registry.roomCount, rooms,
          reason: 'H-${_label(k)}: no room created by a refused request');
      expect(await c.sync(), isEmpty, reason: 'H: asker stays quiet');
    });
  }

  _s('D a PLAYING seat whose socket dropped still holds the install',
      (C750Rig r) async {
    final World w = await world(r, playing: true);
    await w.holder.c.close();
    await r.untilDown(w.roomA, w.holder.seat);
    for (final Kind k in Kind.values) {
      final Held t = await target(r);
      final (C700Client c, String id, Map<String, Object?> f) =
          await fire(r, k, r.freshIp(), install: w.dev.install, target: t);
      _expectRefused(f, id, w.roomA, 'D-${_label(k)}');
      expect(await c.sync(), isEmpty, reason: 'D: asker stays quiet');
    }
  });

  // -------------------------------------------------------------------
  // The order of the checks
  // -------------------------------------------------------------------
  _s(
      'O1 the check runs before the payload checks: create_room with a bad '
      'player count', (C750Rig r) async {
    final World w = await world(r, playing: false);
    final C700Client c = await r.open(w.dev.ip, 'bad-create');
    final String id = c.send('create_room', <String, Object?>{
      'name': 'Asker',
      'players': 9,
      'install': w.dev.install,
    });
    _expectRefused(await c.next(), id, w.roomA, 'O1');
  });

  _s('O2 the check runs before the payload checks: a malformed code',
      (C750Rig r) async {
    final World w = await world(r, playing: false);
    final int before = r.registry.roomCount;
    final C700Client c = await r.open(w.dev.ip, 'bad-code');
    final String id = c.send('join_room', <String, Object?>{
      'code': '!!bad code!!',
      'name': 'Asker',
      'install': w.dev.install,
    });
    _expectRefused(await c.next(), id, w.roomA, 'O2');
    expect(r.registry.roomCount, before, reason: 'O2: nothing created');
  });

  _s(
      'O3 the check runs after the per-IP rate limit: the 21st join from one '
      'IP is RATE_LIMITED, not ALREADY_IN_ROOM', (C750Rig r) async {
    final World w = await world(r, playing: false);
    final Held t = await target(r);
    // The seating of the holder was itself a join_room from this IP.
    r.clock.advance(const Duration(seconds: 61));
    final C700Client c = await r.open(w.dev.ip, 'flood');
    for (int i = 1; i <= 20; i++) {
      final String id = c.send('join_room',
          payload(Kind.joinCode, install: w.dev.install, target: t));
      _expectRefused(await c.next(), id, w.roomA, 'O3 request $i of 20');
    }
    c.send(
        'join_room', payload(Kind.joinCode, install: w.dev.install, target: t));
    expectError(
        await c.next(),
        'RATE_LIMITED',
        'O3: item 3: the 21st join_room in a minute from one IP, refused '
            'requests included in the count');
  });

  _s('O4 a refused typed-code join does not advance the typed-code counter',
      (C750Rig r) async {
    final World w = await world(r, playing: false);
    final Held t = await target(r);
    final C700Client c = await r.open(w.dev.ip, 'refused-typed');
    for (int i = 1; i <= 5; i++) {
      final String id = c.send('join_room',
          payload(Kind.joinCode, install: w.dev.install, target: t));
      _expectRefused(await c.next(), id, w.roomA, 'O4 refused $i of 5');
    }
    // The per-minute limit window passes; the 10 minute typed-code window
    // (section 32 item 6) is still open.
    r.clock.advance(const Duration(seconds: 61));
    final C700Client probe = await r.open(w.dev.ip, 'probe');
    final String other = r.freshInstall('probe');
    for (int i = 1; i <= 20; i++) {
      final String id = probe.send('join_room', <String, Object?>{
        'code': 'ZZ',
        'name': 'Probe',
        'install': other,
      });
      final Map<String, Object?> f = await probe.next();
      expectError(
          f,
          'NO_SUCH_ROOM',
          'O4: typed attempt $i of 20 from the IP after 5 refused ones: the '
              'refused requests must not have counted (re=$id)');
    }
    probe.send('join_room', <String, Object?>{
      'code': 'ZZ',
      'name': 'Probe',
      'install': other,
    });
    expectError(
        await probe.next(),
        'RATE_LIMITED',
        'O4: the 21st typed code in the window is RATE_LIMITED (section 32 '
            'item 6), so exactly 20 attempts were counted');
  });

  _s(
      'O5 two simultaneous create_room with one install: one seat, one '
      'ALREADY_IN_ROOM', (C750Rig r) async {
    final String install = r.freshInstall('twin');
    final C700Client a = await r.open(r.freshIp(), 'twin-a');
    final C700Client b = await r.open(r.freshIp(), 'twin-b');
    final String ia = a.send('create_room',
        <String, Object?>{'name': 'A', 'players': 2, 'install': install});
    final String ib = b.send('create_room',
        <String, Object?>{'name': 'B', 'players': 2, 'install': install});
    final Map<String, Object?> fa = await a.next();
    final Map<String, Object?> fb = await b.next();
    final List<Map<String, Object?>> seated = <Map<String, Object?>>[
      if (fa['t'] == 'seat_assigned') fa,
      if (fb['t'] == 'seat_assigned') fb,
    ];
    expect(seated, hasLength(1),
        reason: 'O5: item 3: exactly one of two simultaneous creates is '
            'seated; got a=${fdesc(fa)} b=${fdesc(fb)}');
    final Map<String, Object?> loser = fa['t'] == 'error' ? fa : fb;
    final String loserId = fa['t'] == 'error' ? ia : ib;
    final C700Client winner = fa['t'] == 'seat_assigned' ? a : b;
    final Map<String, Object?> room = await winner.untilType('room');
    _expectRefused(loser, loserId, fd(room)['code']! as String, 'O5');
    expect(r.registry.roomCount, 1, reason: 'O5: exactly one room exists');
  });

  _s('O6 create_room racing play_computer with one install: one admitted',
      (C750Rig r) async {
    final String install = r.freshInstall('twin');
    final C700Client a = await r.open(r.freshIp(), 'race-a');
    final C700Client b = await r.open(r.freshIp(), 'race-b');
    a.send('create_room',
        <String, Object?>{'name': 'A', 'players': 2, 'install': install});
    b.send('play_computer',
        <String, Object?>{'name': 'B', 'players': 2, 'install': install});
    final Map<String, Object?> fa = await a.next();
    final Map<String, Object?> fb = await b.next();
    expect(
        <Object?>[fa['t'], fb['t']]
          ..sort((Object? x, Object? y) => '$x'.compareTo('$y')),
        <Object?>['error', 'seat_assigned'],
        reason: 'O6: item 3: one admitted, one refused; got a=${fdesc(fa)} '
            'b=${fdesc(fb)}');
    expect(r.registry.roomCount, 1, reason: 'O6: exactly one room exists');
  });

  // -------------------------------------------------------------------
  // Admission: the seat is released, or the request is not the holder's
  // -------------------------------------------------------------------
  for (final Kind k in Kind.values) {
    final String l = _label(k);

    _s('A-$l admitted after leave_room (LOBBY)', (C750Rig r) async {
      final World w = await world(r, playing: false);
      w.holder.c.send('leave_room', <String, Object?>{});
      await w.holder.c.sync();
      await w.hostA.c.sync();
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) =
          await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
      _expectAdmitted(f, k, 'A-$l after leave (${w.repro})');
    });

    _s('A-$l admitted after the host kicks the seat (LOBBY)',
        (C750Rig r) async {
      final World w = await world(r, playing: false);
      w.hostA.c.send('kick', <String, Object?>{'seat': w.holder.seat});
      await w.hostA.c.sync();
      await w.holder.c.sync();
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) =
          await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
      _expectAdmitted(f, k, 'A-$l after kick in LOBBY (${w.repro})');
    });

    _s('A-$l admitted after the host kicks the seat (PLAYING, 2026-11)',
        (C750Rig r) async {
      final World w = await world(r, playing: true);
      forceTurn(r, w.roomA, seat: w.hostA.seat);
      w.hostA.c.send('kick', <String, Object?>{'seat': w.holder.seat});
      await w.hostA.c.sync();
      await w.holder.c.sync();
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) =
          await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
      _expectAdmitted(f, k, 'A-$l after kick in PLAYING (${w.repro})');
    }, ruleset: '2026-11');

    _s('A-$l admitted after the room finished', (C750Rig r) async {
      final World w = await world(r, playing: true);
      forceFinished(r, w.roomA);
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) =
          await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
      _expectAdmitted(f, k, 'A-$l after finish (${w.repro})');
    });

    for (final bool playing in <bool>[false, true]) {
      final String st = playing ? 'PLAYING' : 'LOBBY';
      _s('A-$l admitted after the $st room was reaped', (C750Rig r) async {
        final World w = await world(r, playing: playing);
        await w.holder.c.close();
        await w.hostA.c.close();
        await r.untilDown(w.roomA, w.holder.seat);
        await r.untilDown(w.roomA, w.hostA.seat);
        for (int i = 0; i < 14 && r.registry.lookup(w.roomA) != null; i++) {
          r.tick(const Duration(minutes: 5));
        }
        expect(r.registry.lookup(w.roomA), isNull,
            reason: 'A-$l: fixture: the abandoned $st room must be reaped '
                'after 70 minutes of fake time (${w.repro})');
        final Held t = await target(r);
        final (_, _, Map<String, Object?> f) =
            await fire(r, k, w.dev.ip, install: w.dev.install, target: t);
        _expectAdmitted(f, k, 'A-$l after reap of a $st room (${w.repro})');
      });
    }

    _s('A-$l admitted with a different install', (C750Rig r) async {
      final World w = await world(r, playing: true);
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) = await fire(r, k, w.dev.ip,
          install: r.freshInstall('other'), target: t);
      _expectAdmitted(f, k, 'A-$l other install (${w.repro})');
    });

    _s('A-$l with no install is not checked', (C750Rig r) async {
      final World w = await world(r, playing: true);
      final Held t = await target(r);
      final (_, _, Map<String, Object?> f) =
          await fire(r, k, w.dev.ip, install: null, target: t);
      if (f['t'] == 'error') {
        expect(fd(f)['code'], isNot('ALREADY_IN_ROOM'),
            reason: 'A-$l: item 3: a request with no install is not '
                'checked; got ${fdesc(f)}');
      }
      if (k == Kind.joinCode) {
        expectError(f, 'BAD_FIELD',
            'A-$l: a code join without install is BAD_FIELD (section 32)');
      } else if (k != Kind.find) {
        _expectAdmitted(f, k, 'A-$l no install (${w.repro})');
      }
    });
  }

  // -------------------------------------------------------------------
  // resume
  // -------------------------------------------------------------------
  for (final bool playing in <bool>[false, true]) {
    final String st = playing ? 'PLAYING' : 'LOBBY';
    _s(
        'U1 resume of the held seat still works ($st), before and after a '
        'refusal', (C750Rig r) async {
      final World w = await world(r, playing: playing);
      final Held t = await target(r);
      final (C700Client c, String id, Map<String, Object?> f) = await fire(
          r, Kind.joinCode, w.dev.ip,
          install: w.dev.install, target: t);
      _expectRefused(f, id, w.roomA, 'U1 refusal');
      final C700Client rc = await r.open(w.dev.ip, 'resume');
      rc.send('resume',
          <String, Object?>{'code': w.roomA, 'seat_token': w.holder.token});
      final Map<String, Object?> sa = await rc.next();
      expect(sa['t'], 'seat_assigned',
          reason: 'U1: item 3: resume is never refused by this rule; got '
              '${fdesc(sa)} (${w.repro})');
      expect(fd(sa)['seat'], w.holder.seat,
          reason: 'U1: the same seat comes back; got ${fdesc(sa)}');
      // The install still holds the seat after a resume.
      final (_, String id2, Map<String, Object?> f2) =
          await fire(r, Kind.create, w.dev.ip, install: w.dev.install);
      _expectRefused(f2, id2, w.roomA, 'U1 after resume');
      expect(await c.sync(), isEmpty, reason: 'U1: asker stays quiet');
    });
  }

  _s(
      'U2 resume is not counted against the install: a seat resumed many '
      'times is still one seat', (C750Rig r) async {
    final World w = await world(r, playing: true);
    for (int i = 0; i < 3; i++) {
      final C700Client rc = await r.open(w.dev.ip, 'resume-$i');
      rc.send('resume',
          <String, Object?>{'code': w.roomA, 'seat_token': w.holder.token});
      final Map<String, Object?> sa = await rc.next();
      expect(sa['t'], 'seat_assigned',
          reason: 'U2: resume $i of 3 must be seated; got ${fdesc(sa)}');
    }
    final (_, String id, Map<String, Object?> f) =
        await fire(r, Kind.computer, w.dev.ip, install: w.dev.install);
    _expectRefused(f, id, w.roomA, 'U2');
  });

  // -------------------------------------------------------------------
  // Error shape (item 4)
  // -------------------------------------------------------------------
  _s('E1 the refusal is an ordinary error frame: code, message, room only',
      (C750Rig r) async {
    final World w = await world(r, playing: false);
    final (_, String id, Map<String, Object?> f) =
        await fire(r, Kind.create, w.dev.ip, install: w.dev.install);
    _expectRefused(f, id, w.roomA, 'E1');
    expect(fd(f)['message'], isA<String>(),
        reason: 'E1: item 4: an error carries a message; got ${fdesc(f)}');
    expect(fd(f).keys.toSet(), <String>{'code', 'message', 'room'},
        reason: 'E1: item 4: the data is code, message and room; got '
            '${fdesc(f)}');
  });
}
