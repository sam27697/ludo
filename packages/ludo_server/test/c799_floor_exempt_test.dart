// Proof of docs/PROTOCOL.md section 57 rules 1 to 6 (no forced update where
// the store does not reach), written from the section and the frozen
// interfaces of order 799, not from any implementation.
//
// Every wire case runs a real WireServer on a loopback port, trusts 127.0.0.1
// as the proxy, and names the client's address in X-Forwarded-For (section 7:
// the leftmost entry is the client). The country table is the CSV below, built
// from documentation address ranges. The last group runs bin/server.dart as a
// child process.
//
// Nothing here is random. Every failure names the scenario (countries listed,
// floors, address, build). Re-run one case from packages/ludo_server with
// `dart test test/c799_floor_exempt_test.dart -n '<test name>'`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/admin.dart';
import 'package:ludo_server/src/client_build.dart';
import 'package:ludo_server/src/geo_country.dart';
import 'package:test/test.dart';

const String _csv = '''
192.0.2.0,192.0.2.255,SY
198.51.100.0,198.51.100.255,CU
203.0.113.0,203.0.113.255,DE
2001:db8::,2001:db8::ffff,SY
''';

const String _sy = '192.0.2.7';
const String _sy6 = '2001:db8::7';
const String _cu = '198.51.100.7';
const String _de = '203.0.113.7';
const String _nowhere = '10.9.8.7';

const Duration _bound = Duration(seconds: 10);

const String _exemptPrefix = 'room=- type=- id=- seat=- outcome=floor_exempt ';
const String _refusedPrefix =
    'room=- type=- id=- seat=- outcome=UPDATE_REQUIRED ';

String _refusedLine(int build, String country) =>
    '${_refusedPrefix}build=$build country=$country';

String _exemptLine(int build, String country) =>
    '${_exemptPrefix}build=$build country=$country';

/// What one socket got: either refused (with the floor it was told) or
/// admitted (it created a room).
class _Verdict {
  _Verdict(this.minBuild, this.closeCode, this.frames);

  /// Null when admitted.
  final Object? minBuild;
  final int? closeCode;
  final List<Map<String, Object?>> frames;

  bool get admitted => frames.any((Map<String, Object?> f) => f['t'] == 'room');

  @override
  String toString() => 'admitted=$admitted min_build=$minBuild '
      'close=$closeCode frames=$frames';
}

/// Dials, sends a `create_room` at once (a refused socket must ignore it) and
/// reads until the server has answered it or closed.
Future<_Verdict> _dial(
  int port, {
  String? ip,
  int? build,
}) async {
  final WebSocket socket = await WebSocket.connect(
    'ws://127.0.0.1:$port/',
    headers: <String, String>{
      if (ip != null) 'x-forwarded-for': ip,
      if (build != null) 'Ludo-Client-Build': '$build',
    },
  ).timeout(_bound);
  final List<Map<String, Object?>> frames = <Map<String, Object?>>[];
  final Completer<void> answered = Completer<void>();
  socket.listen(
    (Object? raw) {
      final Map<String, Object?> frame =
          jsonDecode(raw! as String) as Map<String, Object?>;
      frames.add(frame);
      if (frame['t'] == 'room' && !answered.isCompleted) {
        answered.complete();
      }
    },
    onError: (Object _) {},
    onDone: () {
      if (!answered.isCompleted) {
        answered.complete();
      }
    },
  );
  socket.add(jsonEncode(<String, Object?>{
    'v': 1,
    't': 'create_room',
    'id': 'c799-create-1',
    'd': <String, Object?>{'name': 'Host', 'players': 2},
  }));
  await answered.future.timeout(
    _bound,
    onTimeout: () => fail(
      'ip=$ip build=$build: expected a room or a close within $_bound, got '
      'neither; frames: $frames',
    ),
  );
  Object? minBuild;
  for (final Map<String, Object?> frame in frames) {
    final Map<String, Object?> d = frame['d']! as Map<String, Object?>;
    if (d['code'] == 'UPDATE_REQUIRED') {
      minBuild = d['min_build'];
    }
  }
  final int? closeCode = socket.closeCode;
  await socket.close();
  return _Verdict(minBuild, closeCode, frames);
}

/// `GET /app-floor` (or HEAD) as seen from [ip].
Future<(int, String)> _appFloor(int port,
    {String? ip, String method = 'GET'}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port/app-floor'),
    );
    if (ip != null) {
      request.headers.set('x-forwarded-for', ip);
    }
    final HttpClientResponse response = await request.close().timeout(_bound);
    final String body = await response.transform(utf8.decoder).join();
    return (response.statusCode, body);
  } finally {
    client.close(force: true);
  }
}

/// A running server with everything it printed.
class _Rig {
  _Rig._(this.scenario);

  final String scenario;
  final List<String> lines = <String>[];
  late final WireServer server;
  late final RoomRegistry registry;

  static Future<_Rig> start({
    Set<String> exempt = const <String>{'SY'},
    int env = 100,
    int? file,
    int? latest,
    int? admin,
    bool trusted = true,
  }) async {
    final _Rig rig = _Rig._(
      'exempt=$exempt env=$env file=$file admin=$admin latest=$latest '
      'trustedProxy=$trusted',
    );
    final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 29));
    Directory? dir;
    if (admin != null) {
      dir = await Directory.systemTemp.createTemp('c799_admin');
      addTearDown(() => dir!.delete(recursive: true));
      File('${dir.path}/settings.json')
          .writeAsStringSync(jsonEncode(<String, Object?>{'min_build': admin}));
    }
    await runZoned(
      () async {
        rig.registry = RoomRegistry(clock: clock, secure: Random.secure());
        rig.server = WireServer(
          registry: rig.registry,
          rateLimiter: RateLimiter(clock: clock),
          clock: clock,
          automaticTurnExpiry: false,
          trustedProxies:
              trusted ? const <String>{'127.0.0.1'} : const <String>{},
          minClientBuild: env,
          geo: GeoCountryTable.parse(_csv),
          floorExemptCountries: exempt,
          // The admin floor exists only with sign-in on. No token is ever
          // verified here, so the key fetch is never called.
          googleVerifier: dir == null
              ? null
              : GoogleTokenVerifier(
                  clientId: 'c799-client',
                  fetch: () async => throw StateError('no keys in this test'),
                  clock: clock,
                ),
          accountStore: dir == null
              ? null
              : AccountStore(
                  dir: Directory('${dir.path}/accounts'),
                  salt: 'c799-salt-c799-salt-c799-salt-c799',
                  clock: clock,
                ),
          googleClientId: dir == null ? null : 'c799-client',
          admin: dir == null
              ? null
              : AdminConfig(subHashes: <String>{'0' * 64}, dir: dir),
        );
        if (file != null) {
          // What the floor file watcher does with the number it reads.
          rig.server.minClientBuild = file;
        }
        if (latest != null) {
          rig.server.latestClientBuild = latest;
        }
        await rig.server.start(address: InternetAddress.loopbackIPv4, port: 0);
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          rig.lines.add(line);
        },
      ),
    );
    addTearDown(rig.server.close);
    return rig;
  }

  String why(String ip, Object? build) =>
      'scenario: $scenario ip=$ip build=$build; server printed: $lines';

  List<String> get section55Lines => lines
      .where((String l) =>
          l.startsWith(_exemptPrefix) || l.startsWith(_refusedPrefix))
      .toList();

  Future<void> expectFloor(String? ip, int min, int latest) async {
    final (int status, String body) = await _appFloor(server.port, ip: ip);
    expect(status, 200, reason: why('$ip', null));
    expect(
      jsonDecode(body),
      <String, Object?>{'min_build': min, 'latest_build': latest},
      reason: 'GET /app-floor expected min_build=$min latest_build=$latest, '
          'got $body. ${why('$ip', null)}',
    );
  }

  Future<void> expectAdmitted(String? ip, int? build) async {
    final _Verdict v = await _dial(server.port, ip: ip, build: build);
    expect(
      v.admitted,
      isTrue,
      reason: 'expected the socket to be admitted and create a room, got $v. '
          '${why('$ip', build)}',
    );
  }

  Future<void> expectRefused(String? ip, int? build, int min) async {
    final int rooms = registry.roomCount;
    final _Verdict v = await _dial(server.port, ip: ip, build: build);
    final String reason = 'expected one UPDATE_REQUIRED with min_build=$min '
        'then close 4005, got $v. ${why('$ip', build)}';
    expect(v.frames, hasLength(1), reason: reason);
    expect(v.minBuild, min, reason: reason);
    expect(v.closeCode, 4005, reason: reason);
    expect(registry.roomCount, rooms,
        reason: 'a refused socket must create no room. ${why('$ip', build)}');
  }
}

void main() {
  group('rule 1: parseFloorExemptCountries', () {
    final Map<String?, Set<String>> good = <String?, Set<String>>{
      null: <String>{},
      '': <String>{},
      '   ': <String>{},
      ',': <String>{},
      ',,,': <String>{},
      'SY': <String>{'SY'},
      'sy': <String>{'SY'},
      'sY': <String>{'SY'},
      '  SY  ': <String>{'SY'},
      'SY,CU': <String>{'SY', 'CU'},
      ' sy , Cu ': <String>{'SY', 'CU'},
      'SY,,CU': <String>{'SY', 'CU'},
      'SY, ,CU': <String>{'SY', 'CU'},
      ',SY,': <String>{'SY'},
      'SY,sy,SY': <String>{'SY'},
    };
    good.forEach((String? raw, Set<String> codes) {
      test('accepts ${jsonEncode(raw)}', () {
        expect(
          parseFloorExemptCountries(raw),
          codes,
          reason: 'LUDO_FLOOR_EXEMPT_COUNTRIES=${jsonEncode(raw)} must parse '
              'to $codes',
        );
      });
    });

    const List<String> bad = <String>[
      'S',
      'SYR',
      'S1',
      '12',
      '**',
      'S Y',
      'SY CU',
      'SY;CU',
      'SY.CU',
      '"SY"',
      'SY,X',
      'SY,CUB',
      'X,SY',
      'SY,-',
      // Not ASCII. The long s and the dotless i upper-case to S and I.
      '\u017FY',
      '\u0131R',
      '\u0405Y',
      '\uFF33\uFF39',
      '\u00DF',
      'S\u0000',
    ];
    for (final String raw in bad) {
      test('refuses ${jsonEncode(raw)} naming the variable', () {
        expect(
          () => parseFloorExemptCountries(raw),
          throwsA(isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('LUDO_FLOOR_EXEMPT_COUNTRIES'),
          )),
          reason: 'LUDO_FLOOR_EXEMPT_COUNTRIES=${jsonEncode(raw)} holds an '
              'item that is not two ASCII letters and must throw a '
              'FormatException naming the variable',
        );
      });
    }
  });

  group('rules 2 and 5: GET /app-floor', () {
    test(
        'a listed country gets the environment floor for both numbers, over '
        'a higher file floor and a higher latest build', () async {
      final _Rig rig = await _Rig.start(file: 900, latest: 1000);
      await rig.expectFloor(_sy, 100, 100);
      await rig.expectFloor(_sy6, 100, 100);
      await rig.expectFloor('::ffff:$_sy', 100, 100);
      await rig.expectFloor(_de, 900, 1000);
      await rig.expectFloor(_cu, 900, 1000);
      await rig.expectFloor(_nowhere, 900, 1000);
      await rig.expectFloor('garbage', 900, 1000);
      await rig.expectFloor(null, 900, 1000);
    });

    test('the admin floor does not apply to a listed country', () async {
      final _Rig rig = await _Rig.start(admin: 900);
      await rig.expectFloor(_de, 900, 900);
      await rig.expectFloor(_sy, 100, 100);
    });

    test('a floor raised while running moves others, not the listed country',
        () async {
      final _Rig rig = await _Rig.start();
      await rig.expectFloor(_de, 100, 100);
      rig.server.minClientBuild = 900;
      await rig.expectFloor(_de, 900, 900);
      await rig.expectFloor(_sy, 100, 100);
    });

    test('environment floor 0 gives a listed country 0 and 0', () async {
      final _Rig rig = await _Rig.start(env: 0, file: 900, latest: 950);
      await rig.expectFloor(_sy, 0, 0);
      await rig.expectFloor(_de, 900, 950);
    });

    test('every listed country is exempt', () async {
      final _Rig rig = await _Rig.start(
        exempt: const <String>{'SY', 'CU'},
        file: 900,
      );
      await rig.expectFloor(_sy, 100, 100);
      await rig.expectFloor(_cu, 100, 100);
      await rig.expectFloor(_de, 900, 900);
    });

    test('the leftmost forwarded address decides, not a later one', () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectFloor('$_sy, $_de', 100, 100);
      await rig.expectFloor('$_de, $_sy', 900, 900);
    });

    test('a forwarded header from an untrusted peer buys no exemption',
        () async {
      final _Rig rig = await _Rig.start(file: 900, trusted: false);
      await rig.expectFloor(_sy, 900, 900);
      await rig.expectRefused(_sy, 500, 900);
    });

    test('HEAD for a listed country is 200 with no body', () async {
      final _Rig rig = await _Rig.start(file: 900);
      final (int status, String body) =
          await _appFloor(rig.server.port, ip: _sy, method: 'HEAD');
      expect((status, body), (200, ''), reason: rig.why(_sy, null));
    });
  });

  group('rules 2, 3 and 4: sockets', () {
    test(
        'a listed country is admitted below the file floor, at and above the '
        'environment floor', () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectAdmitted(_sy, 100);
      await rig.expectAdmitted(_sy, 899);
      await rig.expectAdmitted(_sy6, 500);
    });

    test('everyone else is refused below the file floor and told that floor',
        () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectRefused(_de, 899, 900);
      await rig.expectRefused(_nowhere, 500, 900);
      await rig.expectRefused(null, 500, 900);
      await rig.expectRefused('garbage', null, 900);
      await rig.expectAdmitted(_de, 900);
    });

    test('the environment floor still binds a listed country', () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectRefused(_sy, 99, 100);
      await rig.expectRefused(_sy, 1, 100);
      await rig.expectRefused(_sy, null, 100);
    });

    test('the environment floor binds when nothing raises it', () async {
      final _Rig rig = await _Rig.start();
      await rig.expectRefused(_sy, 99, 100);
      await rig.expectRefused(_de, 99, 100);
    });

    test('the admin floor refuses others and not a listed country', () async {
      final _Rig rig = await _Rig.start(admin: 900);
      await rig.expectRefused(_de, 500, 900);
      await rig.expectAdmitted(_sy, 500);
      await rig.expectRefused(_sy, 99, 100);
    });

    test('environment floor 0 admits a listed country with no build header',
        () async {
      final _Rig rig = await _Rig.start(env: 0, file: 900);
      await rig.expectAdmitted(_sy, null);
      await rig.expectRefused(_de, null, 900);
    });

    test('sockets from both sides at once each get their own floor', () async {
      final _Rig rig = await _Rig.start(file: 900);
      final List<String> ips = <String>[_sy, _de, _sy6, _nowhere, _sy, _de];
      final List<_Verdict> verdicts = await Future.wait(<Future<_Verdict>>[
        for (final String ip in ips) _dial(rig.server.port, ip: ip, build: 500),
      ]);
      for (int i = 0; i < ips.length; i++) {
        final bool listed = ips[i] == _sy || ips[i] == _sy6;
        expect(
          verdicts[i].admitted,
          listed,
          reason: 'socket $i of $ips dialled at once: expected '
              'admitted=$listed, got ${verdicts[i]}. ${rig.why(ips[i], 500)}',
        );
      }
    });
  });

  group('empty list: as before this section', () {
    test('a listed-nowhere server holds every country to the raised floor',
        () async {
      final _Rig rig = await _Rig.start(
        exempt: const <String>{},
        file: 900,
        latest: 1000,
      );
      for (final String ip in <String>[_sy, _de, _nowhere]) {
        await rig.expectFloor(ip, 900, 1000);
        await rig.expectRefused(ip, 500, 900);
        await rig.expectAdmitted(ip, 900);
      }
      expect(
        rig.lines.where((String l) => l.startsWith(_exemptPrefix)),
        isEmpty,
        reason: 'no floor_exempt line with an empty list. ${rig.why('-', '-')}',
      );
    });
  });

  group('rule 6: log lines', () {
    final Map<String, String> countries = <String, String>{
      _de: 'DE',
      _cu: 'CU',
      _nowhere: '-',
      'garbage': '-',
    };
    countries.forEach((String ip, String country) {
      test('refusal of $ip logs country=$country, exactly once', () async {
        final _Rig rig = await _Rig.start(file: 900);
        await rig.expectRefused(ip, 500, 900);
        expect(
          rig.section55Lines,
          <String>[_refusedLine(500, country)],
          reason: rig.why(ip, 500),
        );
        expect(
          rig.lines.where((String l) => l.contains(ip)),
          isEmpty,
          reason: 'no line may carry the address. ${rig.why(ip, 500)}',
        );
      });
    });

    test('refusal in a listed country logs its country and the socket build',
        () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectRefused(_sy, 99, 100);
      await rig.expectRefused(_sy, null, 100);
      expect(
        rig.section55Lines,
        <String>[_refusedLine(99, 'SY'), _refusedLine(0, 'SY')],
        reason: rig.why(_sy, '99 then none'),
      );
    });

    test('the refusal line carries the country with an empty list too',
        () async {
      final _Rig rig = await _Rig.start(exempt: const <String>{});
      await rig.expectRefused(_sy, 50, 100);
      expect(rig.section55Lines, <String>[_refusedLine(50, 'SY')],
          reason: rig.why(_sy, 50));
    });

    for (final (String ip, int? build) in <(String, int?)>[
      (_sy, 100),
      (_sy, 899),
      (_sy6, 500),
    ]) {
      test(
          'admission of $ip build $build only by the list logs floor_exempt '
          'once', () async {
        final _Rig rig = await _Rig.start(file: 900);
        await rig.expectAdmitted(ip, build);
        expect(
          rig.section55Lines,
          <String>[_exemptLine(build!, 'SY')],
          reason: rig.why(ip, build),
        );
        expect(
          rig.lines.where((String l) => l.contains(ip)),
          isEmpty,
          reason: 'no line may carry the address. ${rig.why(ip, build)}',
        );
      });
    }

    test('admission with no build header logs build=0', () async {
      final _Rig rig = await _Rig.start(env: 0, file: 900);
      await rig.expectAdmitted(_sy, null);
      expect(rig.section55Lines, <String>[_exemptLine(0, 'SY')],
          reason: rig.why(_sy, null));
    });

    test('the admin floor alone also makes an admission floor_exempt',
        () async {
      final _Rig rig = await _Rig.start(admin: 900);
      await rig.expectAdmitted(_sy, 500);
      expect(rig.section55Lines, <String>[_exemptLine(500, 'SY')],
          reason: rig.why(_sy, 500));
    });

    test('no floor_exempt line when the build passes the floor everyone gets',
        () async {
      final _Rig rig = await _Rig.start(file: 900);
      await rig.expectAdmitted(_sy, 900);
      await rig.expectAdmitted(_sy, 901);
      await rig.expectAdmitted(_de, 900);
      expect(rig.section55Lines, isEmpty, reason: rig.why('-', '900, 901'));
    });

    test('no floor_exempt line when nothing raises the floor', () async {
      final _Rig rig = await _Rig.start();
      await rig.expectAdmitted(_sy, 100);
      expect(rig.section55Lines, isEmpty, reason: rig.why(_sy, 100));
    });
  });

  group('bin/server.dart as a real process', () {
    for (final String bad in <String>['SYR', 'SY,1', 'SY;CU']) {
      test(
        'LUDO_FLOOR_EXEMPT_COUNTRIES=$bad stops the start before the port '
        'opens',
        () async {
          final _Child child = await _Child.spawn(<String, String>{
            'LUDO_FLOOR_EXEMPT_COUNTRIES': bad,
          });
          final int code = await child.process.exitCode.timeout(
            const Duration(seconds: 90),
            onTimeout: () => fail(
              'LUDO_FLOOR_EXEMPT_COUNTRIES=$bad PORT=${child.port}: expected '
              'the server to exit, it was still running after 90 s. ${child.log}',
            ),
          );
          await child.drained;
          final String why = 'LUDO_FLOOR_EXEMPT_COUNTRIES=$bad '
              'PORT=${child.port} exit=$code. ${child.log}';
          expect(code, isNot(0), reason: why);
          expect('${child.err}', contains('LUDO_FLOOR_EXEMPT_COUNTRIES'),
              reason: 'stderr must name the variable. $why');
          expect('${child.out}', isNot(contains('listening')), reason: why);
          expect(await _isListening(child.port), isFalse, reason: why);
        },
        timeout: const Timeout(Duration(seconds: 150)),
      );
    }

    test(
      'the environment variable reaches sockets and /app-floor',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp('c799_run');
        addTearDown(() => dir.delete(recursive: true));
        File('${dir.path}/geo.csv').writeAsStringSync(_csv);
        File('${dir.path}/floor').writeAsStringSync('900\n');
        final Map<String, String> env = <String, String>{
          'LUDO_FLOOR_EXEMPT_COUNTRIES': ' sy ,',
          'MIN_CLIENT_BUILD': '100',
          'MIN_CLIENT_BUILD_FILE': '${dir.path}/floor',
          'GEO_DB_PATH': '${dir.path}/geo.csv',
          'TRUSTED_PROXIES': '127.0.0.1',
        };
        final _Child child = await _Child.spawn(env);
        final String why = 'env=$env PORT=${child.port}';
        bool exited = false;
        unawaited(child.process.exitCode.then((int _) => exited = true));
        // Wait for the port, then for the floor file to have been read.
        final DateTime deadline = DateTime.now().add(
          const Duration(seconds: 90),
        );
        while (!await _isListening(child.port) ||
            !(await _appFloor(child.port, ip: _de)).$2.contains('900')) {
          if (exited || DateTime.now().isAfter(deadline)) {
            fail('$why: the server never served floor 900. ${child.log}');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(
          jsonDecode((await _appFloor(child.port, ip: _sy)).$2),
          <String, Object?>{'min_build': 100, 'latest_build': 100},
          reason: '$why ip=$_sy. ${child.log}',
        );
        final _Verdict listed = await _dial(child.port, ip: _sy, build: 500);
        expect(listed.admitted, isTrue,
            reason: '$why ip=$_sy build=500: $listed. ${child.log}');
        final _Verdict other = await _dial(child.port, ip: _de, build: 500);
        expect((other.minBuild, other.closeCode), (900, 4005),
            reason: '$why ip=$_de build=500: $other. ${child.log}');
        child.process.kill();
        await child.process.exitCode.timeout(_bound);
        await child.drained;
        final List<String> printed =
            const LineSplitter().convert('${child.out}');
        expect(
          printed,
          containsAllInOrder(<String>[
            _exemptLine(500, 'SY'),
            _refusedLine(500, 'DE'),
          ]),
          reason: '$why: stdout must hold both lines exactly. ${child.log}',
        );
      },
      timeout: const Timeout(Duration(seconds: 150)),
    );
  });
}

class _Child {
  _Child._(this.process, this.port) {
    drained = Future.wait(<Future<void>>[
      process.stdout.transform(utf8.decoder).forEach(out.write),
      process.stderr.transform(utf8.decoder).forEach(err.write),
    ]);
  }

  final Process process;
  final int port;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  late final Future<void> drained;

  String get log => 'stdout: $out stderr: $err';

  /// Runs `bin/server.dart` with [env] and only what `dart` itself needs from
  /// this machine's environment.
  static Future<_Child> spawn(Map<String, String> env) async {
    final Uri lib = (await Isolate.resolvePackageUri(
      Uri.parse('package:ludo_server/ludo_server.dart'),
    ))!;
    final ServerSocket probe =
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final int port = probe.port;
    await probe.close();
    final Process process = await Process.start(
      Platform.resolvedExecutable,
      <String>['run', 'bin/server.dart'],
      workingDirectory: File.fromUri(lib).parent.parent.path,
      environment: <String, String>{
        for (final String key in <String>[
          'PATH',
          'HOME',
          'PUB_CACHE',
          'TMPDIR',
          'XDG_CONFIG_HOME',
          'XDG_CACHE_HOME',
        ])
          if (Platform.environment[key] != null)
            key: Platform.environment[key]!,
        ...env,
        'PORT': '$port',
      },
      includeParentEnvironment: false,
    );
    addTearDown(() => process.kill(ProcessSignal.sigkill));
    return _Child._(process, port);
  }
}

Future<bool> _isListening(int port) async {
  try {
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      port,
    ).timeout(const Duration(seconds: 1));
    socket.destroy();
    return true;
  } on Object {
    return false;
  }
}
