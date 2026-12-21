// Proof of docs/PROTOCOL.md section 40 rule 1, `GET|HEAD /app-floor`, written
// from the section and order 744's pinned interface, not from any
// implementation: the route does not exist on this branch, so every case that
// expects a 200 fails here until order 744s is merged. That is expected.
//
// Each case starts a real WireServer on an ephemeral loopback port and talks
// to it with dart:io's HttpClient, the way test/health_test.dart does. A
// failure names the scenario (the minimum, the method, the path) so it can be
// rerun by hand with curl against a server built with that minimum.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

/// Shape of a well-formed `Sec-WebSocket-Key`; the route must answer before
/// the handshake is ever attempted, so its value is never checked.
const String _websocketKey = 'dGhlIHNhbXBsZSBub25jZQ==';

class _Harness {
  _Harness._(this.server);

  final WireServer server;

  static _Harness build({required int minClientBuild}) {
    final FakeClock clock = FakeClock(DateTime.utc(2026, 1, 1));
    final RoomRegistry registry = RoomRegistry(
      clock: clock,
      secure: Random.secure(),
    );
    final RateLimiter rateLimiter = RateLimiter(clock: clock);
    return _Harness._(
      WireServer(
        registry: registry,
        rateLimiter: rateLimiter,
        clock: clock,
        minClientBuild: minClientBuild,
      ),
    );
  }

  Future<void> start() =>
      server.start(address: InternetAddress.loopbackIPv4, port: 0);

  Uri uri(String pathAndQuery) =>
      Uri.parse('http://127.0.0.1:${server.port}$pathAndQuery');
}

class _Answer {
  _Answer(this.status, this.headers, this.body);

  final int status;
  final HttpHeaders headers;
  final String body;
}

Future<_Answer> _request(
  HttpClient client,
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClientRequest request = await client.openUrl(method, uri);
  headers.forEach(request.headers.set);
  final HttpClientResponse response = await request.close();
  final String body = await response.transform(utf8.decoder).join();
  return _Answer(response.statusCode, response.headers, body);
}

/// True when [answer] is a 200 whose body is a JSON object with `min_build`.
bool _looksLikeFloorAnswer(_Answer answer) {
  if (answer.status != 200) {
    return false;
  }
  try {
    final Object? decoded = jsonDecode(answer.body);
    return decoded is Map<String, Object?> && decoded.containsKey('min_build');
  } on FormatException {
    return false;
  }
}

void main() {
  late HttpClient client;
  _Harness? active;

  setUp(() {
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    final _Harness? running = active;
    if (running != null) {
      await running.server.close();
      active = null;
    }
  });

  Future<_Harness> startWith(int minClientBuild) async {
    final _Harness harness = _Harness.build(minClientBuild: minClientBuild);
    active = harness;
    await harness.start();
    return harness;
  }

  for (final int minimum in <int>[0, 603]) {
    group('minClientBuild $minimum', () {
      test(
          'GET /app-floor answers 200 application/json no-store with '
          'exactly {"min_build":$minimum}', () async {
        final _Harness harness = await startWith(minimum);
        final String scenario =
            'GET /app-floor, WireServer(minClientBuild: $minimum)';
        final _Answer answer = await _request(
          client,
          harness.uri('/app-floor'),
        );

        expect(
          answer.status,
          200,
          reason: '$scenario: expected status 200, got ${answer.status}',
        );
        expect(
          answer.headers.contentType?.mimeType,
          'application/json',
          reason: '$scenario: expected content-type application/json, got '
              '${answer.headers.contentType}',
        );
        expect(
          answer.headers.value('cache-control'),
          'no-store',
          reason: '$scenario: expected cache-control: no-store, got '
              '${answer.headers.value('cache-control')}',
        );
        expect(
          jsonDecode(answer.body),
          <String, Object?>{'min_build': minimum, 'latest_build': minimum},
          reason: '$scenario: expected the body to decode to min_build and '
              'latest_build (rule 8: never below the floor), both $minimum, '
              'body was "${answer.body}"',
        );
      });

      test(
          'HEAD /app-floor answers 200 with the same headers and an empty '
          'body', () async {
        final _Harness harness = await startWith(minimum);
        final String scenario =
            'HEAD /app-floor, WireServer(minClientBuild: $minimum)';
        final _Answer answer = await _request(
          client,
          harness.uri('/app-floor'),
          method: 'HEAD',
        );

        expect(
          answer.status,
          200,
          reason: '$scenario: expected status 200, got ${answer.status}',
        );
        expect(
          answer.headers.contentType?.mimeType,
          'application/json',
          reason: '$scenario: expected content-type application/json, got '
              '${answer.headers.contentType}',
        );
        expect(
          answer.headers.value('cache-control'),
          'no-store',
          reason: '$scenario: expected cache-control: no-store, got '
              '${answer.headers.value('cache-control')}',
        );
        expect(
          answer.body,
          isEmpty,
          reason: '$scenario: expected an empty body, got "${answer.body}"',
        );
      });
    });
  }

  for (final String method in <String>['POST', 'PUT', 'DELETE', 'PATCH']) {
    test('$method /app-floor is 405 with allow: GET, HEAD', () async {
      final _Harness harness = await startWith(603);
      final String scenario =
          '$method /app-floor, WireServer(minClientBuild: 603)';
      final _Answer answer = await _request(
        client,
        harness.uri('/app-floor'),
        method: method,
      );

      expect(
        answer.status,
        405,
        reason: '$scenario: expected status 405, got ${answer.status}',
      );
      expect(
        answer.headers.value('allow'),
        'GET, HEAD',
        reason: '$scenario: expected allow: GET, HEAD, got '
            '${answer.headers.value('allow')}',
      );
      expect(
        answer.body.contains('min_build'),
        isFalse,
        reason: '$scenario: a refused method must not leak the floor, body was '
            '"${answer.body}"',
      );
    });
  }

  test(
      'a GET carrying WebSocket upgrade headers still gets the 200 JSON '
      'answer, not a handshake', () async {
    final _Harness harness = await startWith(603);
    const String scenario =
        'GET /app-floor with Upgrade: websocket, WireServer(minClientBuild: 603)';
    final _Answer answer = await _request(
      client,
      harness.uri('/app-floor'),
      headers: const <String, String>{
        'Connection': 'Upgrade',
        'Upgrade': 'websocket',
        'Sec-WebSocket-Version': '13',
        'Sec-WebSocket-Key': _websocketKey,
      },
    );

    expect(
      answer.status,
      200,
      reason: '$scenario: expected status 200 (matched before the upgrade, '
          'section 40 rule 1), got ${answer.status}',
    );
    expect(
        jsonDecode(answer.body),
        <String, Object?>{
          'min_build': 603,
          'latest_build': 603,
        },
        reason: '$scenario: body was "${answer.body}"');
  });

  test('a query string is ignored: /app-floor?x=1 answers as /app-floor',
      () async {
    final _Harness harness = await startWith(603);
    const String scenario =
        'GET /app-floor?x=1, WireServer(minClientBuild: 603)';
    final _Answer plain = await _request(client, harness.uri('/app-floor'));
    final _Answer withQuery = await _request(
      client,
      harness.uri('/app-floor?x=1'),
    );

    expect(
      withQuery.status,
      200,
      reason: '$scenario: expected status 200, got ${withQuery.status}',
    );
    expect(
      withQuery.body,
      plain.body,
      reason:
          '$scenario: expected the same body as /app-floor ("${plain.body}"), '
          'got "${withQuery.body}"',
    );
    expect(
        jsonDecode(withQuery.body),
        <String, Object?>{
          'min_build': 603,
          'latest_build': 603,
        },
        reason: '$scenario: body was "${withQuery.body}"');
  });

  test('the path is exact: /app-floor/ is not the route', () async {
    final _Harness harness = await startWith(603);
    const String scenario = 'GET /app-floor/, WireServer(minClientBuild: 603)';
    final _Answer answer = await _request(client, harness.uri('/app-floor/'));

    expect(
      _looksLikeFloorAnswer(answer),
      isFalse,
      reason: '$scenario: expected whatever an unknown path answers, not the '
          'floor; got ${answer.status} "${answer.body}"',
    );
  });

  test(
      'other near paths are not the route: /app-floor.json, /App-Floor and '
      '/app-floors', () async {
    final _Harness harness = await startWith(603);
    for (final String path in <String>[
      '/app-floor.json',
      '/App-Floor',
      '/app-floors',
      '/x/app-floor',
    ]) {
      final _Answer answer = await _request(client, harness.uri(path));
      expect(
        _looksLikeFloorAnswer(answer),
        isFalse,
        reason:
            'GET $path, WireServer(minClientBuild: 603): expected an unknown '
            'path, not the floor; got ${answer.status} "${answer.body}"',
      );
    }
  });

  test('/health does not report the minimum (section 27 rule 8 still holds)',
      () async {
    final _Harness harness = await startWith(603);
    final _Answer answer = await _request(client, harness.uri('/health'));

    expect(
      answer.status,
      200,
      reason: 'GET /health, WireServer(minClientBuild: 603): expected 200, got '
          '${answer.status}',
    );
    final Object? decoded = jsonDecode(answer.body);
    expect(decoded, isA<Map<String, Object?>>());
    final List<String> minimumKeys = (decoded! as Map<String, Object?>)
        .keys
        .where((String key) => key.contains('min'))
        .toList();
    expect(
      minimumKeys,
      isEmpty,
      reason: 'GET /health, WireServer(minClientBuild: 603): the body must not '
          'carry the minimum, keys named $minimumKeys, body was "${answer.body}"',
    );
  });
}
