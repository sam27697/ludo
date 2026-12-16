// docs/PROTOCOL.md section 27 rule 3a: the floor file raises the update floor
// while the server runs. Covers the watcher's reading rules and that a raised
// floor reaches both `GET /app-floor` and the socket refusal without a
// restart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/floor_file.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late File file;
  late List<int> applied;
  late List<String> lines;

  FloorFileWatcher watcher({int envFloor = 0}) => FloorFileWatcher(
        file: file,
        envFloor: envFloor,
        apply: applied.add,
        log: lines.add,
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('floor_file_test');
    file = File('${dir.path}/min_client_build');
    applied = <int>[];
    lines = <String>[];
  });

  tearDown(() => dir.delete(recursive: true));

  test('a missing file gives the environment floor', () async {
    final FloorFileWatcher w = watcher(envFloor: 603);
    await w.poll();
    expect(applied, <int>[603]);
    expect(w.applied, 603);
  });

  test('the file raises the floor, with a trailing newline', () async {
    final FloorFileWatcher w = watcher(envFloor: 603);
    await file.writeAsString('662\n');
    await w.poll();
    expect(applied, <int>[662]);
    expect(lines, <String>['floor min_build=662']);
  });

  test('the file never lowers the floor below the environment', () async {
    final FloorFileWatcher w = watcher(envFloor: 662);
    await file.writeAsString('645');
    await w.poll();
    expect(applied, <int>[662]);
  });

  test('an unchanged floor is applied once', () async {
    final FloorFileWatcher w = watcher();
    await file.writeAsString('645');
    await w.poll();
    await w.poll();
    expect(applied, <int>[645]);
  });

  test('a bad file keeps the floor already applied and says so once', () async {
    final FloorFileWatcher w = watcher(envFloor: 603);
    await file.writeAsString('662');
    await w.poll();
    await file.writeAsString('not a number');
    await w.poll();
    await w.poll();
    expect(applied, <int>[662]);
    expect(lines.where((String l) => l.startsWith('floor file unusable')),
        hasLength(1));
    expect(w.applied, 662);
  });

  test('a bad file at start keeps the environment floor', () async {
    final FloorFileWatcher w = watcher(envFloor: 603);
    await file.writeAsString('-5');
    await w.poll();
    expect(applied, isEmpty);
    expect(w.applied, 603);
  });

  test('a raised floor reaches /app-floor and the socket without a restart',
      () async {
    final FakeClock clock = FakeClock(DateTime.utc(2026, 1, 1));
    final WireServer server = WireServer(
      registry: RoomRegistry(clock: clock, secure: Random.secure()),
      rateLimiter: RateLimiter(clock: clock),
      clock: clock,
      minClientBuild: 603,
    );
    await server.start(address: InternetAddress.loopbackIPv4, port: 0);
    addTearDown(server.close);
    final HttpClient client = HttpClient();
    addTearDown(() => client.close(force: true));

    Future<Object?> floor() async {
      final HttpClientRequest request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/app-floor'),
      );
      final HttpClientResponse response = await request.close();
      return (jsonDecode(await response.transform(utf8.decoder).join())
          as Map<String, Object?>)['min_build'];
    }

    expect(await floor(), 603);

    await file.writeAsString('662\n');
    final FloorFileWatcher w = FloorFileWatcher(
      file: file,
      envFloor: 603,
      apply: (int value) => server.minClientBuild = value,
      log: lines.add,
    );
    await w.poll();
    expect(await floor(), 662);

    final WebSocket socket = await WebSocket.connect(
      'ws://127.0.0.1:${server.port}/',
      headers: <String, String>{'Ludo-Client-Build': '645'},
    );
    final Object? first = await socket.first.timeout(
      const Duration(seconds: 5),
    );
    final Map<String, Object?> frame =
        jsonDecode(first! as String) as Map<String, Object?>;
    final Map<String, Object?> d = frame['d']! as Map<String, Object?>;
    expect(d['code'], 'UPDATE_REQUIRED');
    expect(d['min_build'], 662);
    await socket.close();
  });
}
