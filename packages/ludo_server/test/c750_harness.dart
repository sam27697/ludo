// Shared rig for the order 750 server suites (docs/PROTOCOL.md section 43:
// the logged close, one live seat per install). Used by
// c750_keepalive_close_log_test.dart and c750_one_room_per_install_test.dart.
//
// Built on the order 700 rig (test/support/c700_harness.dart): a real
// WireServer on a loopback port, a FakeClock injected into the registry, the
// rate limiter and the server, the automatic sweep off, every socket
// presenting its own address through a trusted X-Forwarded-For.
//
// Added here:
//   - the server's stdout lines are captured (the rig is booted inside a
//     zone that records print), so a `disconnect` line can be read;
//   - a raw socket whose close code can be chosen and whose received close
//     code can be read (C700Client always closes with no code);
//   - a TCP proxy that can be cut, which ends the server's stream with no
//     close frame (the `lost` case) without waiting for a ping timeout;
//   - nothing sleeps for a fixed time: every wait is a bounded poll of a
//     condition.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/c700_harness.dart';

export 'support/c700_harness.dart';

/// A C700 rig that also keeps what the server printed.
class C750Rig extends C700Rig {
  C750Rig(super.name, {super.ruleset, super.useStore});

  final List<String> lines = <String>[];

  /// The first captured line satisfying [test], polled (bounded) until it
  /// shows up; a failure lists every line captured for [roomCode].
  Future<String> lineWhere(
    bool Function(String line) test, {
    required String what,
    String? roomCode,
  }) async {
    for (int i = 0; i < 500; i++) {
      for (final String l in lines) {
        if (test(l)) {
          return l;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final Iterable<String> seen = roomCode == null
        ? lines
        : lines.where((String l) => l.contains('room=$roomCode '));
    throw TestFailure('expected a server log line: $what. none arrived within '
        '5 s. lines${roomCode == null ? '' : ' for room $roomCode'}:\n'
        '${seen.isEmpty ? '(none)' : seen.join('\n')}');
  }
}

/// A scenario like [c700Scenario] on a [C750Rig] whose log is captured.
void c750Scenario(
  String file,
  String name,
  Future<void> Function(C750Rig r) body, {
  String ruleset = '2026-10',
  bool useStore = false,
  Timeout? timeout,
}) {
  test(name, () async {
    final C750Rig r = C750Rig(name, ruleset: ruleset, useStore: useStore);
    final String repro = 'scenario: "$name" (RULESET=$ruleset in process). '
        'Deterministic: fake clock, fresh IPs and installs, no seed. '
        'Reproduce with: cd packages/ludo_server && dart test $file -n '
        '"$name"';
    final Completer<void> done = Completer<void>();
    runZoned(
      () async {
        try {
          await r.boot();
          await body(r);
          done.complete();
        } on TestFailure catch (e) {
          done.completeError(TestFailure('${e.message}\n$repro'));
        } on Object catch (e, s) {
          done.completeError(TestFailure(
              'scenario died with ${e.runtimeType}: $e\n$s\n$repro'));
        } finally {
          await r.dispose();
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          r.lines.add(line);
        },
      ),
    );
    await done.future;
  }, timeout: timeout);
}

/// A websocket the test closes with a chosen code, and whose received close
/// code it can read. Frames are JSON in the section 1 envelope.
class RawWs {
  RawWs._(this.ws, this.label) {
    ws.listen(
      (Object? raw) {
        final Map<String, Object?> f =
            jsonDecode(raw! as String) as Map<String, Object?>;
        if (_waiters.isNotEmpty) {
          _waiters.removeAt(0).complete(f);
        } else {
          _buf.add(f);
        }
      },
      onDone: () {
        closedAt = DateTime.now();
        if (!_closed.isCompleted) {
          _closed.complete();
        }
        for (final Completer<Map<String, Object?>> w in _waiters) {
          w.completeError(StateError('socket $label closed'));
        }
        _waiters.clear();
      },
      onError: (Object e) {},
    );
  }

  final WebSocket ws;
  final String label;
  final List<Map<String, Object?>> _buf = <Map<String, Object?>>[];
  final List<Completer<Map<String, Object?>>> _waiters =
      <Completer<Map<String, Object?>>>[];
  final Completer<void> _closed = Completer<void>();
  DateTime? closedAt;
  int _n = 0;

  static Future<RawWs> connect(Uri uri, String ip, String label) async {
    final WebSocket ws = await WebSocket.connect(uri.toString(),
        headers: <String, String>{'X-Forwarded-For': ip});
    return RawWs._(ws, label);
  }

  bool get isClosed => _closed.isCompleted;

  /// The close code the server sent, once the socket is closed.
  int? get closeCode => ws.closeCode;

  Future<void> untilClosed() => _closed.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => throw TestFailure(
            'expected the server to close the socket of $label within 5 s'),
      );

  String send(String type, Map<String, Object?> data) {
    final String id =
        'c750-${++_n}-$label'.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    ws.add(
        jsonEncode(<String, Object?>{'v': 1, 't': type, 'id': id, 'd': data}));
    return id;
  }

  Future<Map<String, Object?>> next() {
    if (_buf.isNotEmpty) {
      return Future<Map<String, Object?>>.value(_buf.removeAt(0));
    }
    final Completer<Map<String, Object?>> c = Completer<Map<String, Object?>>();
    _waiters.add(c);
    return c.future.timeout(const Duration(seconds: 4), onTimeout: () {
      _waiters.remove(c);
      throw TestFailure('expected a frame on the socket of $label within 4 s '
          'and none arrived');
    });
  }

  Future<Map<String, Object?>> untilType(String type) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < 40; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == type) {
        return f;
      }
      seen.add(fdesc(f));
    }
    throw TestFailure('expected "$type" on $label; saw ${seen.join(' | ')}');
  }

  Future<void> close([int? code]) => ws.close(code);
}

/// A guest seated by link through [uri] (the server, or a proxy to it).
class RawGuest {
  RawGuest(this.c, this.seat, this.token, this.code, this.dev);

  final RawWs c;
  final int seat;
  final String token;
  final String code;
  final Dev dev;
}

Future<RawGuest> joinRaw(C750Rig r, Held host, Dev d,
    {Uri? via, String name = 'Guesty'}) async {
  final RawWs c = await RawWs.connect(via ?? r.uri, d.ip, '${d.tag}-raw');
  c.send('join_room', <String, Object?>{
    'link': host.linkId,
    'name': name,
    'install': d.install,
  });
  final Map<String, Object?> sa = await c.next();
  if (sa['t'] != 'seat_assigned') {
    throw TestFailure('fixture: join by link of ${d.tag} should seat; got '
        '${fdesc(sa)}');
  }
  final Map<String, Object?> room = await c.untilType('room');
  return RawGuest(c, fd(sa)['seat']! as int, fd(sa)['seat_token']! as String,
      fd(room)['code']! as String, d);
}

/// Forwards TCP both ways until [cut], which destroys every socket at once
/// (no websocket close frame is ever written by the cut side).
class CutProxy {
  CutProxy._(this._server, this._target) {
    _server.listen(_onAccept);
  }

  final ServerSocket _server;
  final int _target;
  final List<Socket> _sockets = <Socket>[];

  static Future<CutProxy> start(int targetPort) async => CutProxy._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), targetPort);

  Uri get uri =>
      Uri(scheme: 'ws', host: '127.0.0.1', port: _server.port, path: '/');

  Future<void> _onAccept(Socket client) async {
    _sockets.add(client);
    final Socket up;
    try {
      up = await Socket.connect(InternetAddress.loopbackIPv4, _target);
    } on SocketException {
      client.destroy();
      return;
    }
    _sockets.add(up);
    client.setOption(SocketOption.tcpNoDelay, true);
    up.setOption(SocketOption.tcpNoDelay, true);
    client.listen(up.add, onError: (Object _) {}, cancelOnError: true);
    up.listen(client.add, onError: (Object _) {}, cancelOnError: true);
  }

  /// Destroys the upstream side the server sees, so the server's stream ends
  /// with no close frame, and the client side too.
  void cut() {
    for (final Socket s in _sockets) {
      s.destroy();
    }
  }

  Future<void> close() async {
    cut();
    await _server.close();
  }
}

/// Moves [code]'s room to FINISHED the way c725_lobby_close_test.dart does.
void forceFinished(C700Rig r, String code, {int winner = 0}) {
  final Room? room = r.registry.lookup(code);
  if (room == null) {
    throw TestFailure('fixture: room $code must exist to be forced FINISHED');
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
