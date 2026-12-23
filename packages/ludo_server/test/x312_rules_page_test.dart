// Order 793 (X312): `GET /rules`, the player rules page, and the links
// between it and `/privacy`. Everything goes over HTTP to a real server; the
// contact address cases start `bin/server.dart` with a controlled
// environment.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/wire_harness.dart';

const List<String> _sections = <String>[
  'names',
  'chat',
  'voice',
  'photos',
  'report',
  'action',
];

const Map<String, String> _heading = <String, String>{
  'en': 'Player rules',
  'ar': 'قواعد اللاعبين',
};

/// Query, `Accept-Language`, and the language the page must come in. The
/// choice is the one `/privacy` makes; each case is checked against both.
const List<(String, String?, String)> _languageCases =
    <(String, String?, String)>[
  ('', null, 'en'),
  ('?lang=en', null, 'en'),
  ('?lang=ar', null, 'ar'),
  ('?lang=ar', 'en', 'ar'),
  ('?lang=en', 'ar', 'en'),
  ('?lang=AR', null, 'en'),
  ('?lang=fr', 'ar', 'ar'),
  ('?lang=', 'ar', 'ar'),
  ('', 'ar', 'ar'),
  ('', 'ar-SY,ar;q=0.9,en;q=0.5', 'ar'),
  ('', 'en-GB,en;q=0.9,ar;q=0.1', 'en'),
  ('', 'fr-FR', 'en'),
  ('', ';;;q=,', 'en'),
];

class _Answer {
  _Answer(this.request, this.status, this.headers, this.body);

  final String request;
  final int status;
  final Map<String, String> headers;
  final String body;

  String get repro => 'Request: $request. Status $status. Reproduce: dart test '
      'test/x312_rules_page_test.dart';
}

Future<_Answer> _ask(
  int port,
  String pathAndQuery, {
  String method = 'GET',
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$pathAndQuery'),
    );
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final HttpClientResponse response =
        await request.close().timeout(const Duration(seconds: 10));
    final Map<String, String> seen = <String, String>{};
    response.headers.forEach((String name, List<String> values) {
      seen[name.toLowerCase()] = values.join(', ');
    });
    final String body = await response.transform(utf8.decoder).join();
    return _Answer(
      '$method $pathAndQuery $headers',
      response.statusCode,
      seen,
      body,
    );
  } finally {
    client.close(force: true);
  }
}

/// The headers that must match between the two pages. The date and the body
/// length differ by nature.
Map<String, String> _comparable(_Answer a) => Map<String, String>.of(a.headers)
  ..remove('date')
  ..remove('content-length');

String _htmlTag(String language) =>
    language == 'ar' ? '<html lang="ar" dir="rtl">' : '<html lang="en">';

/// An anchor to [path], relative or on the site, keeping Arabic or not.
RegExp _linkTo(String path, String language) => RegExp(
      '<a [^>]*href="(https://ludo\\.provefair\\.app)?$path'
      '${language == 'ar' ? r'(\?lang=ar)?' : ''}"',
    );

int _count(String body, String needle) => needle.allMatches(body).length;

/// `bin/server.dart` in its own process, so the contact address comes from
/// the environment the way it does in production.
Future<(Process, int)> _startProcess(String? contactEmail) async {
  final Uri lib = (await Isolate.resolvePackageUri(
    Uri.parse('package:ludo_server/ludo_server.dart'),
  ))!;
  final Map<String, String> env = Map<String, String>.of(Platform.environment)
    ..remove('PRIVACY_CONTACT_EMAIL')
    ..['PORT'] = '0';
  if (contactEmail != null) {
    env['PRIVACY_CONTACT_EMAIL'] = contactEmail;
  }
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>['run', 'bin/server.dart'],
    environment: env,
    includeParentEnvironment: false,
    workingDirectory: File.fromUri(lib).parent.parent.path,
  );
  addTearDown(() async {
    process.kill(ProcessSignal.sigkill);
    await process.exitCode;
  });
  final Completer<int> port = Completer<int>();
  final StringBuffer output = StringBuffer();
  void take(String line) {
    output.writeln(line);
    final Match? m = RegExp(r'listening on port (\d+)').firstMatch(line);
    if (m != null && !port.isCompleted) {
      port.complete(int.parse(m.group(1)!));
    }
  }

  process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(take);
  process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(take);
  unawaited(
    process.exitCode.then((int code) {
      if (!port.isCompleted) {
        port.completeError(
          StateError('bin/server.dart exited $code: $output'),
        );
      }
    }),
  );
  return (process, await port.future.timeout(const Duration(seconds: 90)));
}

void main() {
  late ServerHarness harness;

  setUp(() async {
    harness = ServerHarness.build();
    await harness.start();
  });

  tearDown(() async {
    await harness.close();
  });

  Future<_Answer> ask(
    String pathAndQuery, {
    String method = 'GET',
    Map<String, String> headers = const <String, String>{},
  }) =>
      _ask(
        harness.server.port,
        pathAndQuery,
        method: method,
        headers: headers,
      );

  for (final String path in <String>['/rules', '/rules/']) {
    for (final String language in <String>['en', 'ar']) {
      test('GET and HEAD $path, $language: the headers of /privacy', () async {
        final String query = '?lang=$language';
        for (final String method in <String>['GET', 'HEAD']) {
          final _Answer rules = await ask('$path$query', method: method);
          final _Answer privacy = await ask('/privacy$query', method: method);
          expect(rules.status, 200, reason: '200 wanted. ${rules.repro}');
          final Map<String, String> wanted = _comparable(privacy);
          wanted['link'] = wanted['link']!.replaceAll('/privacy', '/rules');
          expect(
            _comparable(rules),
            wanted,
            reason: 'headers of /privacy, Link pointing at /rules. '
                '${rules.repro}',
          );
          if (method == 'HEAD') {
            expect(rules.body, isEmpty, reason: 'empty body. ${rules.repro}');
          } else {
            expect(
              rules.body,
              contains(_htmlTag(language)),
              reason: 'the $language document. ${rules.repro}',
            );
          }
        }
      });
    }

    for (final String method in <String>['POST', 'PUT', 'DELETE', 'PATCH']) {
      test('$method $path: 405 as on /privacy', () async {
        final _Answer rules = await ask(path, method: method);
        final _Answer privacy = await ask('/privacy', method: method);
        expect(rules.status, 405, reason: '405 wanted. ${rules.repro}');
        expect(
          rules.headers['allow'],
          'GET, HEAD',
          reason: 'allow header. ${rules.repro}',
        );
        expect(
          _comparable(rules),
          _comparable(privacy),
          reason: 'headers of the 405 on /privacy. ${rules.repro}',
        );
      });
    }

    test('an upgrade request on $path gets the page, not a socket', () async {
      final _Answer a = await ask(
        path,
        headers: <String, String>{
          'connection': 'Upgrade',
          'upgrade': 'websocket',
          'sec-websocket-version': '13',
          'sec-websocket-key': 'dGhlIHNhbXBsZSBub25jZQ==',
        },
      );
      expect(a.status, 200, reason: '200, never 101. ${a.repro}');
    });
  }

  test('paths near /rules do not serve the page', () async {
    for (final String path in <String>['/rulesx', '/rules/x', '/rule']) {
      final _Answer a = await ask(path);
      expect(
        a.body,
        isNot(contains(_heading['en']!)),
        reason: 'no rules page at $path. ${a.repro}',
      );
      expect(a.status, isNot(200), reason: 'not 200. ${a.repro}');
    }
  });

  test('query and Accept-Language choose as on /privacy', () async {
    for (final (String query, String? accept, String language)
        in _languageCases) {
      final Map<String, String> headers = <String, String>{
        if (accept != null) 'accept-language': accept,
      };
      final _Answer rules = await ask('/rules$query', headers: headers);
      final _Answer privacy = await ask('/privacy$query', headers: headers);
      expect(
        privacy.body,
        contains(_htmlTag(language)),
        reason: 'the case itself, against /privacy. ${privacy.repro}',
      );
      expect(
        rules.body,
        contains(_htmlTag(language)),
        reason: '$language wanted. ${rules.repro}',
      );
      expect(
        rules.headers['link'],
        privacy.headers['link']?.replaceAll('/privacy', '/rules'),
        reason: 'Link for $language. ${rules.repro}',
      );
    }
  });

  for (final String language in <String>['en', 'ar']) {
    test('the $language page: heading, sections, switch and links', () async {
      final _Answer a = await ask('/rules?lang=$language');
      expect(a.status, 200, reason: a.repro);
      expect(
        RegExp(r'<h1[^>]*>([^<]*)</h1>')
            .allMatches(a.body)
            .map((RegExpMatch m) => m.group(1)!.trim()),
        <String>[_heading[language]!],
        reason: 'one h1 with the order\'s words. ${a.repro}',
      );
      for (final String id in _sections) {
        expect(
          _count(a.body, 'id="$id"'),
          1,
          reason: 'one section with id="$id". ${a.repro}\n${a.body}',
        );
      }
      final String other = language == 'ar' ? 'en' : 'ar';
      expect(
        a.body,
        contains(
          '<a id="lang-switch" class="switch" href="?lang=$other" '
          'hreflang="$other" lang="$other">',
        ),
        reason: 'the language switch of /privacy. ${a.repro}',
      );
      expect(
        a.body,
        matches(_linkTo('/privacy', language)),
        reason: 'a link to /privacy. ${a.repro}\n${a.body}',
      );
    });

    test('the $language page: no script and no banned words', () async {
      final _Answer a = await ask('/rules?lang=$language');
      expect(a.status, 200, reason: a.repro);
      expect(
        a.body.toLowerCase(),
        isNot(contains('<script')),
        reason: 'no script. ${a.repro}',
      );
      for (final String word in <String>['provably', 'casino', 'bet', 'ban']) {
        expect(
          RegExp('\\b$word\\b', caseSensitive: false).allMatches(a.body).length,
          0,
          reason: 'the word "$word" must not appear. ${a.repro}\n${a.body}',
        );
      }
    });

    test('/privacy in $language links to /rules and is dated today', () async {
      final _Answer a = await ask('/privacy?lang=$language');
      expect(a.status, 200, reason: a.repro);
      expect(
        a.body,
        matches(_linkTo('/rules', language)),
        reason: 'a link from /privacy to /rules. ${a.repro}',
      );
      expect(privacyLastUpdated, '2026-12-23', reason: 'privacy date');
      expect(
        a.body,
        contains('2026-12-23'),
        reason: 'the page shows 2026-12-23. ${a.repro}',
      );
    });
  }

  test('/rules is not in the sitemap or the info page list', () async {
    expect(
      infoPagePaths,
      isNot(contains('/rules')),
      reason: 'infoPagePaths is $infoPagePaths',
    );
    final _Answer map = await ask('/sitemap.xml');
    expect(
      map.body,
      isNot(contains('/rules')),
      reason: 'sitemap. ${map.repro}\n${map.body}',
    );
  });

  group('the builder', () {
    test('the date and the default language', () {
      expect(rulesLastUpdated, '2026-12-23', reason: 'rulesLastUpdated');
      expect(
        buildRulesPageHtml(),
        contains(_htmlTag('en')),
        reason: 'no language argument means English',
      );
      expect(
        buildRulesPageHtml(language: 'xx'),
        buildRulesPageHtml(),
        reason: 'an unknown language renders English',
      );
    });

    for (final String language in <String>['en', 'ar']) {
      test('$language: no address, no contact section', () {
        for (final String? email in <String?>[null, '', '   ']) {
          final String html =
              buildRulesPageHtml(contactEmail: email, language: language);
          expect(
            html,
            isNot(contains('id="contact"')),
            reason: 'contactEmail "$email", $language: no section\n$html',
          );
          expect(
            html,
            isNot(contains('@example')),
            reason: 'contactEmail "$email": no invented address',
          );
        }
      });

      test('$language: the address is escaped', () {
        const String email = 'a"<script>x</script>&\'@example.invalid';
        final String html =
            buildRulesPageHtml(contactEmail: email, language: language);
        expect(
          html,
          contains('id="contact"'),
          reason: 'contact section for "$email", $language',
        );
        expect(
          html,
          isNot(contains('<script')),
          reason: 'address "$email" reached the page raw, $language\n$html',
        );
        expect(
          html,
          contains('&lt;script&gt;x&lt;'),
          reason: 'address "$email" escaped, $language\n$html',
        );
        expect(
          html,
          contains('&amp;'),
          reason: 'the ampersand of "$email" escaped, $language',
        );
      });
    }
  });

  group('a real server process', () {
    for (final String? email in <String?>[null, 'rules-test@example.invalid']) {
      test(
        'PRIVACY_CONTACT_EMAIL ${email == null ? 'unset' : 'set'}',
        () async {
          final (Process _, int port) = await _startProcess(email);
          for (final String language in <String>['en', 'ar']) {
            final _Answer a = await _ask(port, '/rules?lang=$language');
            final String scenario =
                'PRIVACY_CONTACT_EMAIL=$email, $language. ${a.repro}';
            expect(a.status, 200, reason: scenario);
            if (email == null) {
              expect(
                a.body,
                isNot(contains('id="contact"')),
                reason: 'no contact section. $scenario\n${a.body}',
              );
            } else {
              final int at = a.body.indexOf('id="contact"');
              expect(
                at,
                greaterThanOrEqualTo(0),
                reason: 'contact section. $scenario\n${a.body}',
              );
              expect(
                a.body.indexOf(email, at),
                greaterThan(at),
                reason: 'the address inside it. $scenario\n${a.body}',
              );
            }
          }
        },
        timeout: const Timeout(Duration(minutes: 3)),
      );
    }
  });
}
