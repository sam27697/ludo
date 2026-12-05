// Order 750t: docs/PROTOCOL.md section 43 items 1 and 2, written from the
// section text alone.
//
//   item 1  defaultKeepaliveInterval is 20 seconds.
//   item 2  the `disconnect` and `disconnect_room_gone` log lines end with
//           ` by=<server|peer|lost> close=<code|none> age_s=<whole seconds
//           since accept>`; no text, no IP, no install, no token on the line.
//
// Real WireServer on a loopback port, real sockets, the injected FakeClock
// for the age. The only waits are bounded polls of the captured log.
//
// Readings this file pins where the section leaves a choice (AMBIGUITY, listed
// in the order's report):
//   A1  age_s is measured on the server's injected clock (the clock every
//       other timing in the rig uses), not on the wall clock.
//   A2  "whole seconds" is exact for a whole number of elapsed seconds; the
//       cases use whole numbers so floor and round agree.
//   A3  the suffix may sit anywhere after `outcome=disconnect`; the cases
//       match the three fields with a regex, in the order the section gives.

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'c750_harness.dart';

const String _file = 'test/c750_keepalive_close_log_test.dart';

void _s(String name, Future<void> Function(C750Rig r) body) =>
    c750Scenario(_file, name, body);

final RegExp _suffix =
    RegExp(r' by=(server|peer|lost) close=(\d{4}|none) age_s=(\d+)(?: |$)');

bool Function(String) _disconnectOf(String code, int seat) => (String l) =>
    l.contains('room=$code ') &&
    l.contains(' seat=$seat ') &&
    RegExp(r'outcome=disconnect( |$)').hasMatch(l);

/// A host plus one raw guest, optionally through [via].
Future<(Held, RawGuest)> _pair(C750Rig r, {Uri? via}) async {
  final Held h = await r.host(players: 2, name: 'Hosty');
  final RawGuest g = await joinRaw(r, h, r.dev('g'), via: via, name: 'Guesty');
  await h.c.sync();
  return (h, g);
}

Match _read(String line, String row) {
  final Match? m = _suffix.firstMatch(line);
  if (m == null) {
    throw TestFailure('$row: item 2: the line must carry " by=<server|peer|'
        'lost> close=<code|none> age_s=<n>"; got: $line');
  }
  return m;
}

void main() {
  group('item 1: the keepalive interval', () {
    test('defaultKeepaliveInterval is 20 seconds', () {
      expect(defaultKeepaliveInterval, const Duration(seconds: 20),
          reason: 'item 1: docs/PROTOCOL.md section 43 item 1 moves the '
              'interval from 10 s to 20 s; got $defaultKeepaliveInterval');
    });

    _s('a WireServer built without the argument reports 20 s',
        (C750Rig r) async {
      expect(r.server.keepaliveInterval, const Duration(seconds: 20),
          reason: 'item 1: a server built without keepaliveInterval uses '
              'defaultKeepaliveInterval (20 s); got '
              '${r.server.keepaliveInterval}');
    });
  });

  group('item 2: by= close= age_s= on the disconnect line', () {
    _s('B1 a client close with code 1000 reads by=peer close=1000',
        (C750Rig r) async {
      final (Held h, RawGuest g) = await _pair(r);
      await g.c.close(1000);
      final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
          what: 'disconnect of seat ${g.seat} after a 1000 close',
          roomCode: g.code);
      final Match m = _read(line, 'B1');
      expect(<String>[m[1]!, m[2]!], <String>['peer', '1000'],
          reason: 'B1: item 2: a close frame carrying 1000 is by=peer '
              'close=1000; got: $line');
      expect(h.c.closed, isFalse, reason: 'B1: the host is untouched');
    });

    _s('B2 a client close frame with no code reads by=peer close=none',
        (C750Rig r) async {
      final (_, RawGuest g) = await _pair(r);
      await g.c.close();
      final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
          what: 'disconnect after a close with no code', roomCode: g.code);
      final Match m = _read(line, 'B2');
      expect(<String>[m[1]!, m[2]!], <String>['peer', 'none'],
          reason: 'B2: item 2: a close frame without a code is by=peer '
              'close=none; got: $line');
    });

    _s('B3 a stream that ends with no close frame reads by=lost close=none',
        (C750Rig r) async {
      final CutProxy proxy = await CutProxy.start(r.server.port);
      try {
        final (_, RawGuest g) = await _pair(r, via: proxy.uri);
        proxy.cut();
        final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
            what: 'disconnect after the transport was cut', roomCode: g.code);
        final Match m = _read(line, 'B3');
        expect(<String>[m[1]!, m[2]!], <String>['lost', 'none'],
            reason: 'B3: item 2: a stream that ended with no close frame '
                '(reset, ping timeout) is by=lost close=none; got: $line');
      } finally {
        await proxy.close();
      }
    });

    _s('B4 a takeover closes the old socket with 4004: by=server close=4004',
        (C750Rig r) async {
      final (_, RawGuest g) = await _pair(r);
      final RawWs second = await RawWs.connect(r.uri, r.freshIp(), 'takeover');
      second.send(
          'resume', <String, Object?>{'code': g.code, 'seat_token': g.token});
      final Map<String, Object?> sa = await second.next();
      expect(sa['t'], 'seat_assigned',
          reason: 'B4: fixture: the second socket resumes the seat; got '
              '${fdesc(sa)}');
      await g.c.untilClosed();
      expect(g.c.closeCode, 4004,
          reason: 'B4: section 8/43: the replaced socket is closed 4004; '
              'got ${g.c.closeCode}');
      final String line = await r.lineWhere(
          (String l) =>
              l.contains('room=${g.code} ') &&
              RegExp(r'outcome=disconnect( |$)').hasMatch(l) &&
              l.contains(' by=server close=4004 '),
          what: 'a disconnect line "by=server close=4004" for the replaced '
              'socket',
          roomCode: g.code);
      _read(line, 'B4');
      await second.close(1000);
    });

    _s('B5 the age is whole seconds since the socket was accepted',
        (C750Rig r) async {
      final Held h = await r.host(players: 2, name: 'Hosty');
      r.clock.advance(const Duration(seconds: 30));
      final RawGuest g = await joinRaw(r, h, r.dev('late'));
      await h.c.sync();
      r.clock.advance(const Duration(seconds: 95));
      await g.c.close(1000);
      final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
          what: 'disconnect of the guest accepted at +30 s, closed at +125 s',
          roomCode: g.code);
      expect(_read(line, 'B5')[3], '95',
          reason: 'B5: item 2: age_s counts from the accept of THAT socket '
              '(30 s in), closed at 125 s: expected 95; got: $line');
    });

    _s('B6 a close the instant after accept reads age_s=0', (C750Rig r) async {
      final (_, RawGuest g) = await _pair(r);
      await g.c.close(1000);
      final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
          what: 'immediate disconnect', roomCode: g.code);
      expect(_read(line, 'B6')[3], '0',
          reason: 'B6: item 2: no fake-clock time passed, age_s must be 0; '
              'got: $line');
    });

    _s('B7 the line carries no text, IP, install or token', (C750Rig r) async {
      final Held h = await r.host(players: 2, name: 'Hostyname');
      final Dev d = r.dev('secretive');
      final RawGuest g = await joinRaw(r, h, d, name: 'Guestyname');
      await h.c.sync();
      await g.c.close(1000);
      final String line = await r.lineWhere(_disconnectOf(g.code, g.seat),
          what: 'disconnect line to inspect', roomCode: g.code);
      _read(line, 'B7');
      for (final (String what, String value) in <(String, String)>[
        ('the guest install', d.install),
        ('the guest seat token', g.token),
        ('the host seat token', h.token),
        ('the guest address', d.ip),
        ('the loopback address', '127.0.0.1'),
        ('the guest name', 'Guestyname'),
        ('the host name', 'Hostyname'),
        ('the keyed hash of the install', c700Hmac(d.install)),
      ]) {
        expect(line.contains(value), isFalse,
            reason: 'B7: item 2: the disconnect line must not carry $what '
                '("$value"); got: $line');
      }
    });

    _s('B8 disconnect_room_gone carries the same three fields',
        (C750Rig r) async {
      final (Held h, RawGuest g) = await _pair(r);
      await h.c.sync();
      h.c.send('start_game', <String, Object?>{});
      await h.c.untilType('game_started');
      await g.c.untilType('game_started');
      forceFinished(r, g.code);
      // A FINISHED room is reaped 10 minutes after it was first seen
      // finished; the sweep that sees it finished stamps it, a later one
      // reaps it. The sockets stay connected.
      for (int i = 0; i < 14 && r.registry.lookup(g.code) != null; i++) {
        r.tick(const Duration(minutes: 1));
      }
      expect(r.registry.lookup(g.code), isNull,
          reason: 'B8: fixture: the finished room must be reaped after 14 '
              'minutes of fake time');
      expect(g.c.isClosed, isFalse,
          reason: 'B8: fixture: the guest socket must still be open for the '
              'room_gone path (the server closed it)');
      await g.c.close(1000);
      final String line = await r.lineWhere(
          (String l) =>
              l.contains('room=${g.code} ') &&
              l.contains('outcome=disconnect_room_gone'),
          what: 'a disconnect_room_gone line for the guest',
          roomCode: g.code);
      final Match m = _read(line, 'B8');
      expect(<String>[m[1]!, m[2]!], <String>['peer', '1000'],
          reason: 'B8: item 2: disconnect_room_gone also reads by=peer '
              'close=1000 for a client close 1000; got: $line');
      expect(int.parse(m[3]!), greaterThanOrEqualTo(10 * 60),
          reason:
              'B8: item 2: the socket was accepted at least 10 minutes of fake '
              'time ago; got: $line');
    });

    _s(
        'B9 every disconnect line of a table carries the suffix, one per '
        'close', (C750Rig r) async {
      final Held h = await r.host(players: 3, name: 'Hosty');
      final RawGuest a = await joinRaw(r, h, r.dev('a'));
      final RawGuest b = await joinRaw(r, h, r.dev('b'));
      await h.c.sync();
      await a.c.close(1001);
      await b.c.close(1000);
      await r.lineWhere(_disconnectOf(a.code, a.seat),
          what: 'disconnect of a', roomCode: a.code);
      await r.lineWhere(_disconnectOf(b.code, b.seat),
          what: 'disconnect of b', roomCode: b.code);
      final List<String> lines = r.lines
          .where((String l) =>
              l.contains('room=${a.code} ') &&
              RegExp(r'outcome=disconnect( |$)').hasMatch(l))
          .toList();
      expect(lines, hasLength(2),
          reason: 'B9: expected exactly two disconnect lines for room '
              '${a.code}; got ${lines.length}: ${lines.join(' | ')}');
      for (final String l in lines) {
        _read(l, 'B9');
      }
      expect(lines.where((String l) => l.contains('close=1001')), hasLength(1),
          reason: 'B9: item 2: the code comes from the frame (1001 for a, '
              '1000 for b); got: ${lines.join(' | ')}');
    });
  });
}
