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

  test(
      'robots.txt reserves AI use and blocks AI crawlers outside the '
      'information pages', () async {
    final HttpClientResponse response = await send('GET', '/robots.txt');
    final String text = await body(response);
    expect(response.statusCode, 200);
    expect(response.headers.contentType?.mimeType, 'text/plain');
    expect(text, robotsTxt);
    expect(
      text,
      contains('User-Agent: *\nAllow: /\nContent-Usage: train-ai=n, ai-use=n'),
    );
    final String allows =
        infoPathPatterns.map((String p) => 'Allow: $p\n').join();
    for (final String agent in aiCrawlerUserAgents) {
      expect(text, contains('User-Agent: $agent\n${allows}Disallow: /\n'));
    }
    for (final String pattern in infoPathPatterns) {
      expect(text, contains('Content-Usage: $pattern train-ai=y, ai-use=y\n'));
    }
    expect(text, contains('Sitemap: https://provefair.app/sitemap.xml'));
    expectPreferenceHeaders(response, '/robots.txt');
  });

  test('tdmrep.json reserves TDM for every path but the information pages',
      () async {
    final HttpClientResponse response =
        await send('GET', '/.well-known/tdmrep.json');
    final String text = await body(response);
    expect(response.statusCode, 200);
    expect(response.headers.contentType?.mimeType, 'application/json');
    final Object? decoded = jsonDecode(text);
    expect(decoded, <Object?>[
      <String, Object?>{'location': '/faq', 'tdm-reservation': 0},
      <String, Object?>{'location': '/privacy', 'tdm-reservation': 0},
      <String, Object?>{'location': '/llms.txt', 'tdm-reservation': 0},
      <String, Object?>{'location': '/sitemap.xml', 'tdm-reservation': 0},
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

  test('the site icon and share image are served as images', () async {
    final Map<String, (String, List<int>)> images =
        <String, (String, List<int>)>{
      '/favicon.ico': ('image/x-icon', <int>[0, 0, 1, 0]),
      '/icon-192.png': ('image/png', <int>[0x89, 0x50, 0x4E, 0x47]),
      '/share.jpg': ('image/jpeg', <int>[0xFF, 0xD8, 0xFF]),
    };
    for (final MapEntry<String, (String, List<int>)> image in images.entries) {
      final String path = image.key;
      final (String type, List<int> magic) = image.value;
      final HttpClientResponse response = await send('GET', path);
      final List<int> bytes =
          await response.expand((List<int> chunk) => chunk).toList();
      expect(response.statusCode, 200, reason: path);
      expect(response.headers.contentType?.mimeType, type, reason: path);
      expect(bytes.take(magic.length), magic, reason: path);
      expectPreferenceHeaders(response, path);

      final HttpClientResponse head = await send('HEAD', path);
      expect(await body(head), isEmpty, reason: path);
      expect(head.statusCode, 200, reason: path);
      final HttpClientResponse post = await send('POST', path);
      await body(post);
      expect(post.statusCode, 405, reason: path);
    }
  });

  test('the appagg.com ownership file is served as issued', () async {
    final HttpClientResponse response =
        await send('GET', '/appagg-pbpp941.txt');
    expect(response.statusCode, 200);
    expect(response.headers.contentType?.mimeType, 'text/plain');
    expect(await body(response), 'bbcef69de1b68f2605b40f9e');
  });

  test('every other HTTP response carries the preference headers', () async {
    for (final String path in <String>['/health', '/nope', '/v/x', '/faqs']) {
      final HttpClientResponse response = await send('GET', path);
      await body(response);
      expectPreferenceHeaders(response, path);
    }
  });

  test('the information pages are open to AI search and training', () async {
    for (final String path in <String>[
      '/',
      '/faq',
      '/faq/',
      '/privacy',
      '/sitemap.xml',
      '/llms.txt',
    ]) {
      final HttpClientResponse response = await send('GET', path);
      await body(response);
      expect(response.statusCode, 200, reason: path);
      infoPageHeaders.forEach((String name, String value) {
        expect(response.headers.value(name), value, reason: '$name on $path');
      });
    }
  });

  test('the sitemap lists every information page in both languages', () async {
    final HttpClientResponse response = await send('GET', '/sitemap.xml');
    final String text = await body(response);
    expect(response.headers.contentType?.mimeType, 'application/xml');
    expect(text, sitemapXml);
    for (final String loc in <String>[
      'https://provefair.app/',
      'https://provefair.app/?lang=ar',
      'https://provefair.app/faq',
      'https://provefair.app/faq?lang=ar',
      'https://provefair.app/privacy',
      'https://provefair.app/privacy?lang=ar',
    ]) {
      expect(text, contains('<loc>$loc</loc>'), reason: loc);
    }
    expect(text, isNot(contains('/v/')));
    expect(text, isNot(contains('/r/')));
  });

  test('llms.txt is Markdown that links the information pages', () async {
    final HttpClientResponse response = await send('GET', '/llms.txt');
    final String text = await body(response);
    expect(response.headers.contentType?.mimeType, 'text/markdown');
    expect(text, llmsTxt);
    expect(text, startsWith('# ProveFair Ludo\n'));
    expect(text, contains('(https://provefair.app/faq)'));
  });

  test('the statement parses as the IETF draft vocabulary expects', () {
    expect(contentUsageValue, 'train-ai=n, ai-use=n');
    expect(robotsTxt, contains('canary GUID'));
  });

  Future<HttpClientResponse> sendTo(String host, String pathAndQuery) async {
    final Uri uri =
        Uri.parse('http://127.0.0.1:${harness.server.port}$pathAndQuery');
    final HttpClientRequest request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.host = host;
    request.headers.port = 443;
    return request.close();
  }

  test(
      'www.provefair.app answers 301 to the bare domain, keeping the path '
      'and query', () async {
    final HttpClientResponse response =
        await sendTo('www.provefair.app', '/faq?lang=ar');
    await response.drain<void>();
    expect(response.statusCode, 301);
    expect(response.headers.value('location'),
        'https://provefair.app/faq?lang=ar');
  });

  test('ludo.provefair.app is not redirected: app links answer there',
      () async {
    final HttpClientResponse response =
        await sendTo('ludo.provefair.app', '/privacy');
    await response.drain<void>();
    expect(response.statusCode, 200);
  });

  test(
      '/privacy names its canonical and language alternates in a Link '
      'header, not in the document', () async {
    final HttpClientResponse en = await send('GET', '/privacy');
    final String enBody = await body(en);
    expect(en.headers.value('link'),
        contains('<https://provefair.app/privacy>; rel="canonical"'));
    expect(
        en.headers.value('link'),
        contains('<https://provefair.app/privacy?lang=ar>; rel="alternate"; '
            'hreflang="ar"'));
    expect(enBody, isNot(contains('<link')));

    final HttpClientResponse ar =
        await sendTo('provefair.app', '/privacy?lang=ar');
    await ar.drain<void>();
    expect(ar.headers.value('link'),
        contains('<https://provefair.app/privacy?lang=ar>; rel="canonical"'));
  });
}
