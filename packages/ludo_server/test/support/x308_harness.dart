// Test support for order X308, docs/PROTOCOL.md section 51: profile photos and
// the weekly league. A real WireServer on a loopback port, a FakeClock moved
// by hand, a real account directory and (when asked) a real photo directory.
// Accounts are made straight through the store the server shares, so no case
// needs a Google token; the routes still read the bearer key exactly as a
// client sends it. WebP samples are built here as bytes.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ludo_server/ludo_server.dart';

import 'c720_jwt.dart';

const String x308Salt = 'x308-salt-0123456789-abcdefghijklmnop';

/// The command that reruns one case of [file].
String x308Repro(String file, String name) =>
    'Reproduce: cd packages/ludo_server && dart test test/$file -n "$name"';

class X308Res {
  X308Res(this.status, this.headers, this.bytes)
      : body = utf8.decode(bytes, allowMalformed: true);

  final int status;
  final HttpHeaders headers;
  final List<int> bytes;
  final String body;

  Map<String, Object?> get map => jsonDecode(body) as Map<String, Object?>;

  String? header(String name) => headers.value(name);

  String get shown =>
      'status $status, body "${body.length > 300 ? '${body.substring(0, 300)}...' : body}"';
}

class X308Acct {
  X308Acct(this.sub, this.name, this.key, this.hash);

  final String sub;
  final String name;
  final String key;
  final String hash;

  Map<String, String> get auth => <String, String>{
        'authorization': 'Bearer $key',
      };
}

class X308Rig {
  X308Rig._(this.clock, this.server, this.store, this.root, this.printed);

  final FakeClock clock;
  final WireServer server;
  final AccountStore? store;
  final Directory root;
  final List<String> printed;
  final HttpClient client = HttpClient();
  int _ip = 0;

  Directory get accountDir => Directory('${root.path}/accounts');
  Directory get photoDir => Directory('${root.path}/photos');

  static Future<X308Rig> start({
    bool signIn = true,
    bool photos = true,
    DateTime? now,
  }) async {
    final FakeClock clock = FakeClock(now ?? testNow);
    final Directory root = Directory.systemTemp.createTempSync('x308-');
    final Directory accounts = Directory('${root.path}/accounts')..createSync();
    final AccountStore? store = signIn
        ? AccountStore(
            dir: accounts,
            salt: x308Salt,
            clock: clock,
            photoDir: photos ? Directory('${root.path}/photos') : null,
          )
        : null;
    final FakeJwks jwks = FakeJwks(jwkSetJson(<TestKey>[keyA]));
    final GoogleTokenVerifier? verifier = signIn
        ? GoogleTokenVerifier(
            clientId: testClientId,
            fetch: jwks.fetch,
            clock: clock,
          )
        : null;
    final List<String> printed = <String>[];
    late WireServer server;
    await runZoned(
      () async {
        server = WireServer(
          registry: RoomRegistry(clock: clock, secure: Random.secure()),
          rateLimiter: RateLimiter(clock: clock),
          clock: clock,
          trustedProxies: const <String>{'127.0.0.1'},
          automaticTurnExpiry: false,
          googleVerifier: verifier,
          accountStore: store,
          googleClientId: signIn ? testClientId : null,
        );
        await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          printed.add(line);
        },
      ),
    );
    return X308Rig._(clock, server, store, root, printed);
  }

  Future<void> close() async {
    client.close(force: true);
    await server.close();
    await Process.run('chmod', <String>['-R', 'u+rwx', root.path]);
    root.deleteSync(recursive: true);
  }

  /// A signed-in account, made through the store the server reads.
  X308Acct account(String sub, {String? name}) {
    final String shown = name ?? 'Player $sub';
    store!.upsert(sub, shown);
    final String key = store!.issueKey(sub);
    return X308Acct(sub, shown, key, store!.hashOf(sub));
  }

  /// Plain HTTP. Every request comes from a fresh forwarded address, so the
  /// per-address window of 36.4 never trips by accident.
  Future<X308Res> request(
    String method,
    String path, {
    List<int>? body,
    Map<String, String> headers = const <String, String>{},
    bool rawPath = false,
  }) async {
    final HttpClientRequest req = rawPath
        ? await client.open(method, '127.0.0.1', server.port, path)
        : await client.openUrl(
            method, Uri.parse('http://127.0.0.1:${server.port}$path'));
    req.followRedirects = false;
    req.headers.set(
        'x-forwarded-for',
        '10.8.${(++_ip ~/ 250) % 250}.'
            '${_ip % 250 + 1}');
    headers.forEach(req.headers.set);
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = await res.fold<List<int>>(
      <int>[],
      (List<int> all, List<int> chunk) => all..addAll(chunk),
    );
    return X308Res(res.statusCode, res.headers, bytes);
  }

  Future<X308Res> get(String path, {X308Acct? as}) =>
      request('GET', path, headers: as?.auth ?? const <String, String>{});

  Future<X308Res> putPhoto(
    X308Acct? as,
    List<int> bytes, {
    String type = 'image/webp',
  }) =>
      request(
        'PUT',
        '/account/photo',
        body: bytes,
        headers: <String, String>{
          ...?as?.auth,
          'content-type': type,
        },
      );

  Future<X308Res> deletePhoto(X308Acct? as) => request(
        'DELETE',
        '/account/photo',
        headers: as?.auth ?? const <String, String>{},
      );

  /// The account file of [hash] as stored.
  Map<String, Object?> file(String hash) =>
      jsonDecode(File('${accountDir.path}/$hash').readAsStringSync())
          as Map<String, Object?>;

  /// Names of the files in the photo directory, temporaries included.
  List<String> photoFiles() => photoDir.existsSync()
      ? (photoDir
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .where((String n) => !n.startsWith('.probe'))
          .toList()
        ..sort())
      : <String>[];
}

// --- WebP samples, built as bytes -------------------------------------------

List<int> le32(int v) =>
    <int>[v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];

List<int> le24(int v) => <int>[v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff];

/// One RIFF chunk, padded to an even length.
List<int> chunk(String tag, List<int> data) => <int>[
      ...ascii.encode(tag),
      ...le32(data.length),
      ...data,
      if (data.length.isOdd) 0,
    ];

/// The RIFF container around [chunks]. [sizeDelta] corrupts the size field.
Uint8List riff(List<List<int>> chunks, {int sizeDelta = 0}) {
  final List<int> body = <int>[for (final List<int> c in chunks) ...c];
  return Uint8List.fromList(<int>[
    ...ascii.encode('RIFF'),
    ...le32(4 + body.length + sizeDelta),
    ...ascii.encode('WEBP'),
    ...body,
  ]);
}

/// A VP8 key frame header for [w] x [h] and [filler] bytes of partition.
List<int> vp8Data(int w, int h, {int filler = 40, bool keyFrame = true}) {
  final int tag = (keyFrame ? 0 : 1) | (1 << 4) | (filler << 5);
  return <int>[
    tag & 0xff,
    (tag >> 8) & 0xff,
    (tag >> 16) & 0xff,
    0x9d,
    0x01,
    0x2a,
    w & 0xff,
    (w >> 8) & 0x3f,
    h & 0xff,
    (h >> 8) & 0x3f,
    for (int i = 0; i < filler; i++) (i * 7) & 0xff,
  ];
}

/// A VP8L header for [w] x [h].
List<int> vp8lData(int w, int h,
    {int signature = 0x2f, int version = 0, int filler = 40}) {
  final int bits = (w - 1) | ((h - 1) << 14) | (version << 29);
  return <int>[
    signature,
    ...le32(bits),
    for (int i = 0; i < filler; i++) (i * 5) & 0xff,
  ];
}

/// A VP8X header with [flags] and a [w] x [h] canvas.
List<int> vp8xData(int w, int h, {int flags = 0}) =>
    <int>[flags, 0, 0, 0, ...le24(w - 1), ...le24(h - 1)];

Uint8List lossy(int w, int h) =>
    riff(<List<int>>[chunk('VP8 ', vp8Data(w, h))]);

Uint8List lossless(int w, int h) =>
    riff(<List<int>>[chunk('VP8L', vp8lData(w, h))]);

Uint8List extended(int w, int h) => riff(<List<int>>[
      chunk('VP8X', vp8xData(w, h)),
      chunk('VP8 ', vp8Data(w, h)),
    ]);

Uint8List extendedAlpha(int w, int h) => riff(<List<int>>[
      chunk('VP8X', vp8xData(w, h, flags: 0x10)),
      chunk('ALPH', <int>[0, 1, 2, 3, 4]),
      chunk('VP8 ', vp8Data(w, h)),
    ]);
