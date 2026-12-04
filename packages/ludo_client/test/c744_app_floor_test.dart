// Proof of docs/PROTOCOL.md section 40 rules 3 and 4 at the unit level, from
// the section and order 744's pinned interface in
// lib/src/app_floor.dart: `parseAppFloorBody`, `isBelowAppFloor` and
// `fetchAppFloor`. app_floor.dart does not exist on this branch, so this file
// does not compile here until order 744c is merged. That is expected.
//
// `fetchAppFloor` is driven against a real `HttpServer` on 127.0.0.1 inside a
// plain `test()`: a real socket needs real time, which testWidgets' fake
// async zone would never give it. Waiting is on the request arriving or the
// future completing, never on a fixed sleep.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/app_floor.dart';

/// One local server that answers every request with [handler], remembering
/// the paths and methods it saw.
class _LocalServer {
  _LocalServer._(this.server);

  final HttpServer server;
  final List<String> paths = <String>[];
  final List<String> methods = <String>[];
  final List<HttpResponse> held = <HttpResponse>[];

  static Future<_LocalServer> start(
    FutureOr<void> Function(HttpRequest request, _LocalServer self) handler,
  ) async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final _LocalServer local = _LocalServer._(server);
    server.listen((HttpRequest request) {
      local.paths.add(request.uri.path);
      local.methods.add(request.method);
      handler(request, local);
    });
    return local;
  }

  Uri get origin => Uri.parse('http://127.0.0.1:${server.port}');

  Future<void> close() async {
    for (final HttpResponse response in held) {
      try {
        await response.close();
      } on Object {
        // The client already hung up; nothing to finish.
      }
    }
    await server.close(force: true);
  }
}

Future<void> _answer(HttpRequest request, int status, String body) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType.json;
  request.response.write(body);
  await request.response.close();
}

/// The closed-port origin: bind, remember the port, close, so nothing listens.
Future<Uri> _closedPortOrigin() async {
  final HttpServer probe = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = probe.port;
  await probe.close(force: true);
  return Uri.parse('http://127.0.0.1:$port');
}

void main() {
  group('parseAppFloorBody (section 40 rule 3)', () {
    final Map<String, int?> table = <String, int?>{
      '{"min_build":0}': 0,
      '{"min_build":603}': 603,
      '{"min_build":999999999}': 999999999,
      '{"min_build":-1}': null,
      '{"min_build":"603"}': null,
      '{"min_build":6.5}': null,
      '{"min_build":null}': null,
      '{"min_build":true}': null,
      '{"min_build":[603]}': null,
      '{"other":603}': null,
      '{}': null,
      '[]': null,
      '[{"min_build":603}]': null,
      'null': null,
      '603': null,
      '"603"': null,
      '': null,
      '   ': null,
      'not json': null,
      '{"min_build":603': null,
      '{"min_build":603}}': null,
      // Extra keys beside a valid min_build do not spoil it.
      '{"min_build":603,"x":1}': 603,
      '{"x":"y","min_build":12,"z":[1,2]}': 12,
    };
    table.forEach((String body, int? expected) {
      test('${jsonEncode(body)} -> $expected', () {
        int? got;
        Object? thrown;
        try {
          got = parseAppFloorBody(body);
        } on Object catch (error) {
          thrown = error;
        }
        expect(
          thrown,
          isNull,
          reason:
              'parseAppFloorBody(${jsonEncode(body)}) must never throw '
              '(section 40 rule 3: anything else gives no floor), threw '
              '$thrown',
        );
        expect(
          got,
          expected,
          reason:
              'parseAppFloorBody(${jsonEncode(body)}): expected $expected, '
              'got $got',
        );
      });
    });

    test('a float written with a zero fraction is not an integer floor', () {
      // 603.0 decodes to a double in Dart; the spec says integer.
      final int? got = parseAppFloorBody('{"min_build":603.0}');
      expect(
        got,
        isNull,
        reason:
            'parseAppFloorBody({"min_build":603.0}): section 40 rule 3 asks '
            'for an integer; expected null, got $got',
      );
    });

    test('an enormous integer does not throw', () {
      Object? thrown;
      try {
        parseAppFloorBody('{"min_build":123456789012345678901234567890}');
      } on Object catch (error) {
        thrown = error;
      }
      expect(
        thrown,
        isNull,
        reason: 'a 30 digit min_build must give a value or null, threw $thrown',
      );
    });
  });

  group('isBelowAppFloor (section 40 rule 4)', () {
    for (final int? build in <int?>[null, 0, 1, 602, 603, 99999]) {
      test('floor null is never below (build $build)', () {
        expect(
          isBelowAppFloor(build: build, floor: null),
          isFalse,
          reason: 'floor null, build $build: an unlearned floor blocks nothing',
        );
      });
      test('floor 0 is never below (build $build)', () {
        expect(
          isBelowAppFloor(build: build, floor: 0),
          isFalse,
          reason: 'floor 0, build $build: 0 turns the check off',
        );
      });
    }

    final List<(int?, bool)> floor603 = <(int?, bool)>[
      (null, true),
      (1, true),
      (602, true),
      (603, false),
      (604, false),
      (100000, false),
    ];
    for (final (int? build, bool below) in floor603) {
      test('floor 603, build $build -> ${below ? 'below' : 'not below'}', () {
        expect(
          isBelowAppFloor(build: build, floor: 603),
          below,
          reason:
              'floor 603, build $build: expected below=$below, the same test '
              'the server applies at the socket (section 27 rule 4)',
        );
      });
    }

    test('floor 1: an unknown build is below, build 1 is not', () {
      expect(isBelowAppFloor(build: null, floor: 1), isTrue);
      expect(isBelowAppFloor(build: 1, floor: 1), isFalse);
    });
  });

  group('fetchAppFloor (section 40 rules 2 and 3)', () {
    test(
      '200 with a good body gives the value, and asks for /app-floor',
      () async {
        final _LocalServer local = await _LocalServer.start(
          (HttpRequest request, _LocalServer self) =>
              _answer(request, 200, '{"min_build":603}'),
        );
        addTearDown(local.close);

        final int? got = await fetchAppFloor(origin: local.origin);

        expect(
          got,
          603,
          reason:
              'server answered 200 {"min_build":603}: expected 603, got $got',
        );
        expect(
          local.paths,
          <String>['/app-floor'],
          reason:
              'expected exactly one request for /app-floor, saw ${local.paths}',
        );
        expect(local.methods, <String>[
          'GET',
        ], reason: 'expected a GET, saw ${local.methods}');
      },
    );

    test('200 with {"min_build":0} gives 0, not null', () async {
      final _LocalServer local = await _LocalServer.start(
        (HttpRequest request, _LocalServer self) =>
            _answer(request, 200, '{"min_build":0}'),
      );
      addTearDown(local.close);

      final int? got = await fetchAppFloor(origin: local.origin);

      expect(got, 0, reason: 'answered {"min_build":0}: expected 0, got $got');
    });

    test('the path replaces whatever path the origin carried', () async {
      final _LocalServer local = await _LocalServer.start(
        (HttpRequest request, _LocalServer self) =>
            _answer(request, 200, '{"min_build":7}'),
      );
      addTearDown(local.close);

      final int? got = await fetchAppFloor(
        origin: local.origin.replace(path: '/ws'),
      );

      expect(got, 7, reason: 'expected 7, got $got');
      expect(
        local.paths,
        <String>['/app-floor'],
        reason:
            'origin.resolve("/app-floor") is absolute: expected /app-floor, '
            'saw ${local.paths}',
      );
    });

    for (final int status in <int>[500, 404, 503, 301, 204]) {
      test('status $status with a good body gives null', () async {
        final _LocalServer local = await _LocalServer.start(
          (HttpRequest request, _LocalServer self) =>
              _answer(request, status, '{"min_build":603}'),
        );
        addTearDown(local.close);

        final int? got = await fetchAppFloor(origin: local.origin);

        expect(
          got,
          isNull,
          reason:
              'status $status is not 200: expected null (no floor), got $got',
        );
      });
    }

    for (final String body in <String>[
      'not json',
      '{}',
      '[]',
      '{"min_build":-4}',
      '{"min_build":"603"}',
      '',
    ]) {
      test('200 with the bad body ${jsonEncode(body)} gives null', () async {
        final _LocalServer local = await _LocalServer.start(
          (HttpRequest request, _LocalServer self) =>
              _answer(request, 200, body),
        );
        addTearDown(local.close);

        final int? got = await fetchAppFloor(origin: local.origin);

        expect(
          got,
          isNull,
          reason: '200 with body ${jsonEncode(body)}: expected null, got $got',
        );
      });
    }

    test('a server that never answers: null within 2 s of a 300 ms timeout', () async {
      final _LocalServer local = await _LocalServer.start((
        HttpRequest request,
        _LocalServer self,
      ) {
        // Hold the response open and say nothing at all.
        self.held.add(request.response);
      });
      addTearDown(local.close);

      final Stopwatch clock = Stopwatch()..start();
      final int? got =
          await fetchAppFloor(
            origin: local.origin,
            timeout: const Duration(milliseconds: 300),
          ).timeout(
            const Duration(seconds: 2),
            onTimeout: () => fail(
              'fetchAppFloor(timeout: 300 ms) against a silent server had not '
              'completed after 2 s: it ignores its timeout',
            ),
          );
      clock.stop();

      expect(
        got,
        isNull,
        reason: 'silent server: expected null after the timeout, got $got',
      );
      expect(
        clock.elapsedMilliseconds,
        lessThan(2000),
        reason:
            'silent server, timeout 300 ms: took ${clock.elapsedMilliseconds}'
            ' ms, expected under 2000',
      );
    });

    test('a server that sends headers then stalls the body: null within the '
        'timeout', () async {
      final _LocalServer local = await _LocalServer.start((
        HttpRequest request,
        _LocalServer self,
      ) async {
        request.response.statusCode = 200;
        request.response.headers.contentType = ContentType.json;
        request.response.headers.contentLength = 100;
        request.response.write('{"min_build"');
        await request.response.flush();
        self.held.add(request.response);
      });
      addTearDown(local.close);

      final int? got =
          await fetchAppFloor(
            origin: local.origin,
            timeout: const Duration(milliseconds: 300),
          ).timeout(
            const Duration(seconds: 2),
            onTimeout: () => fail(
              'fetchAppFloor(timeout: 300 ms) against a stalled body had not '
              'completed after 2 s: the timeout covers only the headers',
            ),
          );

      expect(got, isNull, reason: 'stalled body: expected null, got $got');
    });

    test('a closed port gives null and does not throw', () async {
      final Uri origin = await _closedPortOrigin();

      Object? thrown;
      int? got;
      try {
        got = await fetchAppFloor(origin: origin);
      } on Object catch (error) {
        thrown = error;
      }

      expect(
        thrown,
        isNull,
        reason:
            'closed port $origin: fetchAppFloor must never throw, threw '
            '$thrown',
      );
      expect(
        got,
        isNull,
        reason: 'closed port $origin: expected null, got $got',
      );
    });

    test('a server that closes the socket mid-answer gives null', () async {
      final _LocalServer local = await _LocalServer.start((
        HttpRequest request,
        _LocalServer self,
      ) async {
        final Socket socket = await request.response.detachSocket(
          writeHeaders: false,
        );
        socket.destroy();
      });
      addTearDown(local.close);

      Object? thrown;
      int? got;
      try {
        got = await fetchAppFloor(origin: local.origin);
      } on Object catch (error) {
        thrown = error;
      }

      expect(thrown, isNull, reason: 'dropped socket: threw $thrown');
      expect(got, isNull, reason: 'dropped socket: expected null, got $got');
    });
  });

  group('defaults', () {
    test('kAppFloorTimeout is 5 seconds (section 40 rule 2)', () {
      expect(
        kAppFloorTimeout,
        const Duration(seconds: 5),
        reason: 'expected 5 s, got $kAppFloorTimeout',
      );
    });
  });
}
