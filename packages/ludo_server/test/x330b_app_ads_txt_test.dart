// Proof for docs/PROTOCOL.md section 56 (X330b): `GET /app-ads.txt` names the
// configured AdMob publisher account, and is a 404 while none is configured.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/wire_harness.dart';

const String _id = 'pub-1234567890123456';

void main() {
  late HttpClient client;
  final List<ServerHarness> harnesses = <ServerHarness>[];

  setUp(() {
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    for (final ServerHarness h in harnesses) {
      await h.close();
    }
    harnesses.clear();
  });

  Future<ServerHarness> start({String? publisherId}) async {
    final ServerHarness h = ServerHarness.build(admobPublisherId: publisherId);
    await h.start();
    harnesses.add(h);
    return h;
  }

  Future<HttpClientResponse> send(
      ServerHarness h, String method, String path) async {
    final HttpClientRequest request = await client.openUrl(
      method,
      Uri(scheme: 'http', host: '127.0.0.1', port: h.server.port, path: path),
    );
    return request.close();
  }

  test('56.1 configured: one DIRECT line for the publisher, plain text',
      () async {
    final ServerHarness h = await start(publisherId: _id);
    final HttpClientResponse res = await send(h, 'GET', '/app-ads.txt');
    final String text = await res.transform(utf8.decoder).join();
    expect(res.statusCode, 200);
    expect(res.headers.contentType?.mimeType, 'text/plain');
    expect(text, 'google.com, $_id, DIRECT, f08c47fec0942fa0\n');
    expect(buildAppAdsTxt(_id), text);
  });

  test('56.1 HEAD has no body, other methods are 405', () async {
    final ServerHarness h = await start(publisherId: _id);
    final HttpClientResponse head = await send(h, 'HEAD', '/app-ads.txt');
    expect(head.statusCode, 200);
    expect(await head.fold<int>(0, (int n, List<int> b) => n + b.length), 0);
    final HttpClientResponse post = await send(h, 'POST', '/app-ads.txt');
    await post.drain<void>();
    expect(post.statusCode, 405);
    expect(post.headers.value('allow'), 'GET, HEAD');
  });

  test('56.1 not configured: the route is a 404', () async {
    final ServerHarness h = await start();
    final HttpClientResponse res = await send(h, 'GET', '/app-ads.txt');
    await res.drain<void>();
    expect(res.statusCode, 404);
  });

  test('56.2 the variable: empty is off, a bad shape names the variable', () {
    expect(parseAdmobPublisherId(null), isNull);
    expect(parseAdmobPublisherId('  '), isNull);
    expect(parseAdmobPublisherId(' $_id '), _id);
    for (final String bad in <String>[
      'pub-123',
      'ca-app-pub-1234567890123456',
      'pub-12345678901234567',
      'pub-123456789012345x',
      'PUB-1234567890123456',
    ]) {
      expect(
        () => parseAdmobPublisherId(bad),
        throwsA(isA<FormatException>().having((FormatException e) => e.message,
            'message', contains('ADMOB_PUBLISHER_ID'))),
        reason: bad,
      );
    }
  });
}
