// `GET /robots.txt`, `GET /.well-known/tdmrep.json` and the usage preference
// headers every HTTP response carries (`lib/src/usage_preferences.dart`,
// `docs/OWNERSHIP.md`).

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/wire_harness.dart';

void main() {
  late ServerHarness harness;
  late HttpClient client;

  setUp(() async {
    harness = ServerHarness.build();
    await harness.start();
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await harness.close();
  });

  Future<HttpClientResponse> send(String method, String path) async {
    final Uri uri = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: harness.server.port,
      path: path,
    );
    final HttpClientRequest request = await client.openUrl(method, uri);
    return request.close();
  }

  Future<String> body(HttpClientResponse response) =>
      response.transform(utf8.decoder).join();

  void expectPreferenceHeaders(HttpClientResponse response, String path) {
    usagePreferenceHeaders.forEach((String name, String value) {
      expect(
        response.headers.value(name),
        value,
        reason: '$name on $path',
      );
    });
  }

  test('robots.txt reserves AI use for every agent and blocks AI crawlers',
      () async {
    final HttpClientResponse response = await send('GET', '/robots.txt');
    final String text = await body(response);
    expect(response.statusCode, 200);
    expect(response.headers.contentType?.mimeType, 'text/plain');
    expect(text, robotsTxt);
    expect(
      text,
      contains('User-Agent: *\nAllow: /\nContent-Usage: train-ai=n, ai-use=n'),
    );
    for (final String agent in aiCrawlerUserAgents) {
      expect(text, contains('User-Agent: $agent\nDisallow: /\n'));
    }
    expectPreferenceHeaders(response, '/robots.txt');
  });

  test('tdmrep.json reserves TDM for the whole origin', () async {
    final HttpClientResponse response =
        await send('GET', '/.well-known/tdmrep.json');
    final String text = await body(response);
    expect(response.statusCode, 200);
    expect(response.headers.contentType?.mimeType, 'application/json');
    final Object? decoded = jsonDecode(text);
    expect(decoded, <Object?>[
      <String, Object?>{'location': '/', 'tdm-reservation': 1},
    ]);
    expectPreferenceHeaders(response, '/.well-known/tdmrep.json');
  });

  test('HEAD answers like GET with no body, other methods are 405', () async {
    for (final String path in <String>[
      '/robots.txt',
      '/.well-known/tdmrep.json',
    ]) {
      final HttpClientResponse head = await send('HEAD', path);
      expect(await body(head), isEmpty, reason: path);
      expect(head.statusCode, 200, reason: path);
      final HttpClientResponse post = await send('POST', path);
      await body(post);
      expect(post.statusCode, 405, reason: path);
      expect(post.headers.value('allow'), 'GET, HEAD', reason: path);
    }
  });

  test('every other HTTP response carries the preference headers', () async {
    for (final String path in <String>['/health', '/privacy', '/', '/nope']) {
      final HttpClientResponse response = await send('GET', path);
      await body(response);
      expectPreferenceHeaders(response, path);
    }
  });

  test('the statement parses as the IETF draft vocabulary expects', () {
    expect(contentUsageValue, 'train-ai=n, ai-use=n');
    expect(robotsTxt, contains('canary GUID'));
  });
}
