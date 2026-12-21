// docs/PROTOCOL.md section 40 rules 1 and 8: `GET /app-floor` carries
// `latest_build`, the newest build live on the store, never below the floor,
// and the release lane's file raises it while the server runs.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/floor_file.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late File file;
  late List<String> lines;
  late WireServer server;
  late HttpClient client;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('latest_build_test');
    file = File('${dir.path}/latest_client_build');
    lines = <String>[];
    final FakeClock clock = FakeClock(DateTime.utc(2026, 1, 1));
    server = WireServer(
      registry: RoomRegistry(clock: clock, secure: Random.secure()),
      rateLimiter: RateLimiter(clock: clock),
      clock: clock,
      minClientBuild: 668,
    );
    await server.start(address: InternetAddress.loopbackIPv4, port: 0);
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.close();
    await dir.delete(recursive: true);
  });

  Future<Map<String, Object?>> appFloor() async {
    final HttpClientRequest request = await client.getUrl(
      Uri.parse('http://127.0.0.1:${server.port}/app-floor'),
    );
    final HttpClientResponse response = await request.close();
    return jsonDecode(await response.transform(utf8.decoder).join())
        as Map<String, Object?>;
  }

  FloorFileWatcher watcher() => FloorFileWatcher(
        file: file,
        envFloor: 0,
        label: null,
        key: 'latest_build',
        apply: (int value) => server.latestClientBuild = value,
        log: lines.add,
      );

  test('with nothing announced, latest_build is the floor', () async {
    expect(await appFloor(),
        <String, Object?>{'min_build': 668, 'latest_build': 668});
  });

  test('the file raises latest_build without a restart, floor unchanged',
      () async {
    final FloorFileWatcher w = watcher();
    await w.poll();
    expect((await appFloor())['latest_build'], 668);

    await file.writeAsString('671\n');
    await w.poll();
    expect(await appFloor(),
        <String, Object?>{'min_build': 668, 'latest_build': 671});
    expect(lines, <String>['latest_build=0', 'latest_build=671']);
  });

  test('a latest below the floor is reported as the floor', () async {
    await file.writeAsString('645');
    await watcher().poll();
    expect((await appFloor())['latest_build'], 668);
  });

  test('a bad file keeps the latest already applied and says so once',
      () async {
    final FloorFileWatcher w = watcher();
    await file.writeAsString('671');
    await w.poll();
    await file.writeAsString('soon');
    await w.poll();
    await w.poll();
    expect((await appFloor())['latest_build'], 671);
    expect(
        lines.where(
            (String l) => l.startsWith('latest_build file unusable, keeping ')),
        hasLength(1));
  });

  test('a raised latest refuses no socket', () async {
    server.latestClientBuild = 700;
    final WebSocket socket = await WebSocket.connect(
      'ws://127.0.0.1:${server.port}/',
      headers: <String, String>{'Ludo-Client-Build': '668'},
    );
    final Object? first = await socket.first
        .timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (first is String) {
      final Map<String, Object?> frame =
          jsonDecode(first) as Map<String, Object?>;
      final Object? d = frame['d'];
      expect(d is Map<String, Object?> ? d['code'] : null,
          isNot('UPDATE_REQUIRED'));
    }
    await socket.close();
  });
}
