// Conformance tests for `GET /privacy`, written from work order 048's spec,
// not from any implementation. `WireServer` does not answer `/privacy` on
// this branch at all: a GET falls through to the pre-existing WebSocket
// upgrade path exactly the way any other unknown path does today. Every test
// below is therefore expected to fail, at the request, until another worker's
// branch (built from the identical spec, blind to this file) lands and the
// two are merged. That is reported in this order's write-up, not worked
// around here.
//
// The in-process cases reuse `ServerHarness` from `test/support/wire_harness
// .dart`, the same harness `health_test.dart`'s own private harness is
// modelled on. One case -- the `PRIVACY_CONTACT_EMAIL` behaviour, which is an
// environment variable read by the running server process, not a
// constructor argument any test here is allowed to invent -- starts the real
// `bin/server.dart` entry point as a subprocess with a controlled
// environment, exactly the way `PORT`, `TRUSTED_PROXIES` and `LUDO_VERSION`
// already work for that same entry point. That subprocess is killed in every
// path out of the test that starts one.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

import 'support/wire_harness.dart';

/// A base64-encoded 16 byte nonce, the shape `Sec-WebSocket-Key` requires.
/// Its value is never checked by anything below; the point of sending it is
/// only that `/privacy` must not treat it as an invitation to upgrade.
const String _websocketKey = 'dGhlIHNhbXBsZSBub25jZQ==';

const List<String> _methodsRequiringGetOrHead = <String>[
  'POST',
  'PUT',
  'DELETE',
  'PATCH',
];

/// The exact paragraph work order 216 specifies for the "Verifiable rolls."
/// section. Written here from the order's spec and never imported from
/// `privacy_page.dart`, so a test built from a paragraph the source already
/// happens to contain cannot pass by construction; a rewrite of the wrong
/// paragraph, or a paraphrase of this one, fails it.
const String _ninetyDayVerificationParagraph =
    'Every dice roll is accompanied by information that lets you check the '
    'roll was not altered after the fact. That information is about the '
    'game, not about you, and contains no personal data. When a game ends, '
    'a record of its rolls is kept on our server for 90 days at a web '
    'address given only to the players of that game, so anyone holding the '
    'link can check every roll. The record names players by seat number '
    'only, never by display name, and holds no IP address.';

/// A fragment of [_ninetyDayVerificationParagraph] distinctive enough to
/// locate the sentence's position in the raw, untouched HTML body, for the
/// "sits under the right heading" check below, which needs real tag
/// positions and so cannot run against tag-stripped text.
const String _ninetyDaySentenceFragment =
    'a record of its rolls is kept on our server for 90 days at a web '
    'address given only to the players of that game';

/// The exact "Last updated" line, at the date work order 711 sets. The
/// literal date, not `privacyLastUpdated`, so a source that forgets to bump
/// the constant is caught the same as one that bumps it to the wrong value.
const String _expectedLastUpdatedLine = 'Last updated: 2026-12-29';

/// The second "Advertising." paragraph's closing sentence (work order 711,
/// reworded for section 55 when the app gained ads).
/// Asserting they are present catches a rewrite that lands in the wrong
/// paragraph, or that clobbers them while editing nearby text. Compared
/// against the rendered text (see [_renderedText]), since the quotation
/// marks may reach the markup as `&quot;`.
const String _unchangedNoAdvertisingSentence =
    'Besides the advertising ID, the only identifier the app uses is the '
    'random install id described under "Stopping repeated unwanted joins" '
    'and "Counting games" below.';

/// The heading of the section the advertising paragraph points the reader
/// at, as it stands in `privacy_page.dart`, full stop included.
const String _installIdSectionHeading = 'Stopping repeated unwanted joins.';

Uri _httpUri(ServerHarness harness, String path) => Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: harness.server.port,
      path: path,
    );

Future<HttpClientResponse> _send(
  HttpClient client,
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const <String, String>{},
}) async {
  final HttpClientRequest request = await client.openUrl(method, uri);
  headers.forEach(request.headers.set);
  return request.close();
}

Future<String> _bodyOf(HttpClientResponse response) =>
    response.transform(utf8.decoder).join();

Future<List<int>> _bytesOf(HttpClientResponse response) =>
    response.fold<List<int>>(
      <int>[],
      (List<int> soFar, List<int> chunk) => soFar..addAll(chunk),
    );

/// Strips every HTML tag out of [html] and collapses any run of whitespace,
/// including the newlines the server's `StringBuffer.writeln` leaves
/// between elements, down to a single space, then trims the ends. The
/// result reads a paragraph as one contiguous string the way a browser's
/// rendered, tag-free text would, regardless of how the markup happens to
/// be laid out around it.
String _stripTagsAndCollapseWhitespace(String html) {
  final String withoutTags = html.replaceAll(RegExp(r'<[^>]*>'), ' ');
  return withoutTags.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// [_stripTagsAndCollapseWhitespace], then the character references a
/// browser would show as plain quotes, apostrophes, angle brackets and
/// ampersands decoded, `&amp;` last so `&amp;quot;` stays `&quot;`.
String _renderedText(String html) => _stripTagsAndCollapseWhitespace(html)
    .replaceAll('&quot;', '"')
    .replaceAll('&#34;', '"')
    .replaceAll('&#x22;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/// The absolute path to this package's own root directory (the directory
/// containing `bin/`, `lib/` and `pubspec.yaml`), resolved from the package
/// configuration rather than from the current working directory or from
/// `Platform.script` -- under `dart test` the latter resolves to a
/// precompiled kernel file in a temporary directory, not to this source
/// file, so it cannot anchor anything here. Resolving
/// `package:ludo_server/ludo_server.dart` instead gives the same absolute
/// path whether the test runner's working directory is this package
/// directory or the repository root, which is exactly the difference
/// between running `dart test` locally and running it through
/// `bin/ludo-verify.sh`. Cached after the first resolution since it cannot
/// change during a single test run.
Future<String>? _packageRootFuture;

Future<String> _packageRoot() {
  return _packageRootFuture ??= () async {
    final Uri? libUri = await Isolate.resolvePackageUri(
      Uri.parse('package:ludo_server/ludo_server.dart'),
    );
    if (libUri == null) {
      fail(
        'could not resolve package:ludo_server/ludo_server.dart to a file '
        'URI; cannot locate bin/server.dart for the subprocess tests '
        'below',
      );
    }
    // libUri points at <package root>/lib/ludo_server.dart; its
    // grandparent directory is the package root that bin/server.dart
    // hangs off of.
    final Directory packageRoot = File.fromUri(libUri).parent.parent;
    return packageRoot.path;
  }();
}

/// A running `bin/server.dart` process with a caller-controlled environment,
/// so `PRIVACY_CONTACT_EMAIL` can be asserted both set and (deliberately)
/// absent regardless of whatever happens to be in this test runner's own
/// ambient environment. Modelled on how `PORT` is already read by that same
/// entry point: `PORT=0` here so the process binds an ephemeral port and
/// prints it, the same observable interface the deploy script already
/// relies on ("ludo_server listening on port N").
class _ServerProcess {
  _ServerProcess._(this._process, this.port);

  final Process _process;
  final int port;

  static final RegExp _listeningLine = RegExp(r'listening on port (\d+)');

  static Future<_ServerProcess> start({
    required bool setContactEmail,
    String contactEmail = 'privacy@example.invalid',
  }) async {
    final Map<String, String> env = Map<String, String>.from(
      Platform.environment,
    );
    env.remove('PRIVACY_CONTACT_EMAIL');
    env['PORT'] = '0';
    if (setContactEmail) {
      env['PRIVACY_CONTACT_EMAIL'] = contactEmail;
    }

    final String packageRoot = await _packageRoot();

    final Process process = await Process.start(
      Platform.resolvedExecutable,
      <String>['run', 'bin/server.dart'],
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: packageRoot,
    );

    final Completer<int> portCompleter = Completer<int>();
    final List<String> stdoutLines = <String>[];
    final List<String> stderrLines = <String>[];
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String line) {
      stdoutLines.add(line);
      final Match? match = _listeningLine.firstMatch(line);
      if (match != null && !portCompleter.isCompleted) {
        portCompleter.complete(int.parse(match.group(1)!));
      }
    });
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(stderrLines.add);

    final int exitCodeIfEarly = -1;
    final Future<int> earlyExit = process.exitCode;

    final int port = await Future.any<int>(<Future<int>>[
      portCompleter.future,
      earlyExit.then((int code) {
        if (portCompleter.isCompleted) {
          // The port line already won the race; this branch's value is
          // discarded either way.
          return exitCodeIfEarly;
        }
        fail(
          'bin/server.dart exited with code $code before printing a '
          'listening port. stdout: ${stdoutLines.join('\n')} stderr: '
          '${stderrLines.join('\n')}',
        );
      }),
    ]).timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        fail(
          'bin/server.dart did not print "listening on port" within 15s. '
          'stdout so far: ${stdoutLines.join('\n')} stderr so far: '
          '${stderrLines.join('\n')}',
        );
      },
    );

    return _ServerProcess._(process, port);
  }

  Uri uri(String path) =>
      Uri(scheme: 'http', host: '127.0.0.1', port: port, path: path);

  Future<void> stop() async {
    process.kill(ProcessSignal.sigterm);
    await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }

  Process get process => _process;
}

void main() {
  late HttpClient client;
  ServerHarness? active;
  _ServerProcess? activeProcess;

  setUp(() {
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    if (active != null) {
      await active!.close();
      active = null;
    }
    if (activeProcess != null) {
      await activeProcess!.stop();
      activeProcess = null;
    }
  });

  test(
    'GET /privacy answers 200 with content-type text/html; charset=utf-8',
    () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      final String body = await _bodyOf(response);

      expect(
        response.statusCode,
        200,
        reason: 'GET /privacy must answer 200; got ${response.statusCode} '
            'with body "$body"',
      );
      expect(
        response.headers.value('content-type'),
        'text/html; charset=utf-8',
        reason: 'content-type on GET /privacy must be exactly '
            '"text/html; charset=utf-8", got '
            '"${response.headers.value('content-type')}"',
      );
    },
  );

  test('cache-control on /privacy is exactly public, max-age=3600', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
    );
    await _bodyOf(response);

    expect(
      response.headers.value('cache-control'),
      'public, max-age=3600',
      reason: 'cache-control on GET /privacy must be exactly '
          '"public, max-age=3600", got '
          '"${response.headers.value('cache-control')}"',
    );
  });

  test(
      'the body is one complete, self-contained HTML document with doctype, '
      'html lang=en, a ProveFair Ludo title and a body tag', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
    );
    final String body = await _bodyOf(response);
    final String lower = body.toLowerCase();

    expect(
      lower.trimLeft().startsWith('<!doctype html'),
      isTrue,
      reason: 'expected the document to begin with a doctype, got the '
          'first 80 characters: "${body.substring(0, body.length < 80 ? body.length : 80)}"',
    );
    expect(
      body.contains('<html lang="en">'),
      isTrue,
      reason: 'expected the literal tag <html lang="en"> somewhere in the '
          'document; full body: $body',
    );
    final RegExpMatch? titleMatch = RegExp(
      r'<title>(.*?)</title>',
      dotAll: true,
    ).firstMatch(body);
    expect(
      titleMatch,
      isNotNull,
      reason: 'expected a <title>...</title> element; full body: $body',
    );
    if (titleMatch != null) {
      expect(
        titleMatch.group(1),
        contains('ProveFair Ludo'),
        reason: 'expected the <title> to contain "ProveFair Ludo", got '
            '"${titleMatch.group(1)}"',
      );
    }
    expect(
      lower.contains('<body'),
      isTrue,
      reason: 'expected a <body> element; full body: $body',
    );
  });

  test('the document references no external resource at all', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
    );
    final String body = await _bodyOf(response);
    final String lower = body.toLowerCase();

    expect(
      lower.contains('<script'),
      isFalse,
      reason: 'a privacy policy claiming no third-party sharing may not '
          'load a <script>; full body: $body',
    );
    expect(
      lower.contains('<link'),
      isFalse,
      reason: 'a privacy policy claiming no third-party sharing may not '
          'reference a <link>; full body: $body',
    );
    expect(
      lower.contains('<img'),
      isFalse,
      reason: 'a privacy policy claiming no third-party sharing may not '
          'load an <img>; full body: $body',
    );

    // Section 39 item 6: the one external URL allowed is the DB-IP
    // attribution, as an <a href>, exactly once.
    const String attribution = '<a href="https://db-ip.com">';
    expect(
      attribution.allMatches(body).length,
      1,
      reason: 'section 39 item 6: exactly one <a href> to https://db-ip.com; '
          'full body: $body',
    );
    final Iterable<RegExpMatch> urlMatches =
        RegExp(r'''https?://[^\s"'<>)]+''').allMatches(
      body.replaceAll(attribution, '<a href="">'),
    );
    for (final RegExpMatch match in urlMatches) {
      final String raw = match.group(0)!;
      final Uri parsed = Uri.parse(raw);
      expect(
        parsed.host,
        'ludo.provefair.app',
        reason: 'found a URL pointing at a host other than '
            'ludo.provefair.app: "$raw"; full body: $body',
      );
    }
  });

  test(
    'HEAD /privacy answers 200 with the same headers and an empty body',
    () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse getResponse = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      await _bodyOf(getResponse);

      final HttpClientResponse headResponse = await _send(
        client,
        _httpUri(harness, '/privacy'),
        method: 'HEAD',
      );
      final String headBody = await _bodyOf(headResponse);

      expect(
        headResponse.statusCode,
        200,
        reason: 'HEAD /privacy must answer 200, got ${headResponse.statusCode}',
      );
      expect(
        headResponse.headers.value('content-type'),
        getResponse.headers.value('content-type'),
        reason: 'HEAD /privacy content-type must match GET /privacy '
            'content-type "${getResponse.headers.value('content-type')}", '
            'got "${headResponse.headers.value('content-type')}"',
      );
      expect(
        headResponse.headers.value('cache-control'),
        getResponse.headers.value('cache-control'),
        reason: 'HEAD /privacy cache-control must match GET /privacy '
            'cache-control "${getResponse.headers.value('cache-control')}", '
            'got "${headResponse.headers.value('cache-control')}"',
      );
      expect(
        headBody,
        isEmpty,
        reason: 'HEAD /privacy body must be empty, got "$headBody"',
      );
    },
  );

  for (final String method in _methodsRequiringGetOrHead) {
    test(
        '$method /privacy answers 405 with an allow header containing GET '
        'and HEAD', () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
        method: method,
      );
      await _bodyOf(response);

      expect(
        response.statusCode,
        405,
        reason: '$method /privacy must answer 405, got '
            '${response.statusCode}',
      );
      final String? allow = response.headers.value('allow');
      expect(
        allow,
        isNotNull,
        reason: '$method /privacy must set an allow header',
      );
      if (allow != null) {
        expect(
          allow,
          contains('GET'),
          reason: 'allow header on $method /privacy was "$allow", '
              'expected it to contain GET',
        );
        expect(
          allow,
          contains('HEAD'),
          reason: 'allow header on $method /privacy was "$allow", '
              'expected it to contain HEAD',
        );
      }
    });
  }

  test(
    '/privacy/ with a trailing slash answers exactly as /privacy does',
    () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse plain = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      final List<int> plainBytes = await _bytesOf(plain);

      final HttpClientResponse slashed = await _send(
        client,
        _httpUri(harness, '/privacy/'),
      );
      final List<int> slashedBytes = await _bytesOf(slashed);

      expect(
        slashed.statusCode,
        plain.statusCode,
        reason: '/privacy/ status ${slashed.statusCode} must match /privacy '
            'status ${plain.statusCode}',
      );
      expect(
        slashed.headers.value('content-type'),
        plain.headers.value('content-type'),
        reason: '/privacy/ content-type must match /privacy content-type',
      );
      expect(
        slashedBytes,
        plainBytes,
        reason: '/privacy/ body bytes (${slashedBytes.length} bytes) must be '
            'identical to /privacy body bytes (${plainBytes.length} bytes)',
      );
    },
  );

  test(
      '/Privacy and /PRIVACY are not the privacy page, matching what '
      '/Health already produces for /health', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse healthWrongCase = await _send(
      client,
      _httpUri(harness, '/Health'),
    );
    await _bodyOf(healthWrongCase);
    final int existingWrongCaseBehaviour = healthWrongCase.statusCode;

    final HttpClientResponse privacyCapital = await _send(
      client,
      _httpUri(harness, '/Privacy'),
    );
    await _bodyOf(privacyCapital);
    final HttpClientResponse privacyAllCaps = await _send(
      client,
      _httpUri(harness, '/PRIVACY'),
    );
    await _bodyOf(privacyAllCaps);

    expect(
      privacyCapital.statusCode,
      existingWrongCaseBehaviour,
      reason: '/Privacy must fall through to exactly what /Health already '
          'produces today ($existingWrongCaseBehaviour), got '
          '${privacyCapital.statusCode}',
    );
    expect(
      privacyAllCaps.statusCode,
      existingWrongCaseBehaviour,
      reason: '/PRIVACY must fall through to exactly what /Health already '
          'produces today ($existingWrongCaseBehaviour), got '
          '${privacyAllCaps.statusCode}',
    );
  });

  test(
      'GET /privacy with WebSocket upgrade headers still answers the HTML '
      'document, never upgrading', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
      headers: <String, String>{
        'connection': 'Upgrade',
        'upgrade': 'websocket',
        'sec-websocket-version': '13',
        'sec-websocket-key': _websocketKey,
      },
    );
    final String body = await _bodyOf(response);

    expect(
      response.statusCode,
      200,
      reason: '/privacy must never upgrade, even with upgrade headers set; '
          'got status ${response.statusCode} with body "$body"',
    );
    expect(
      response.headers.value('content-type'),
      'text/html; charset=utf-8',
      reason: 'content-type on the upgrade-headers request to /privacy '
          'must still be text/html; charset=utf-8, got '
          '"${response.headers.value('content-type')}"',
    );
  });

  test(
    'the document contains Last updated: followed by a YYYY-MM-DD date',
    () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      final String body = await _bodyOf(response);

      expect(
        RegExp(r'Last updated:\s*\d{4}-\d{2}-\d{2}').hasMatch(body),
        isTrue,
        reason: 'expected "Last updated:" followed by a YYYY-MM-DD date '
            'somewhere in the document; full body: $body',
      );
    },
  );

  test('the document contains no unresolved editorial placeholder', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
    );
    final String body = await _bodyOf(response);
    final String upper = body.toUpperCase();

    for (final String token in <String>[
      '[DATE',
      '[EMAIL',
      'TODO',
      'TBD',
      'FIXME',
    ]) {
      expect(
        upper.contains(token),
        isFalse,
        reason: 'found unresolved placeholder token "$token" in the '
            'document; full body: $body',
      );
    }

    final RegExpMatch? bracketed = RegExp(r'\[[^\]]+\]').firstMatch(body);
    expect(
      bracketed,
      isNull,
      reason: 'found a bracketed editorial instruction '
          '"${bracketed?.group(0)}" in the document; full body: $body',
    );
  });

  test(
      'the document contains no em-dash, no emoji, and avoids '
      '"Note that" / "This ensures"', () async {
    final ServerHarness harness = ServerHarness.build();
    active = harness;
    await harness.start();

    final HttpClientResponse response = await _send(
      client,
      _httpUri(harness, '/privacy'),
    );
    final String body = await _bodyOf(response);

    expect(
      body.contains('—'),
      isFalse,
      reason: 'found an em-dash (U+2014) in the served document; the '
          'source draft in work/ludo/PRIVACY_DRAFT.md has three, none of '
          'which may reach the served page. Full body: $body',
    );

    final RegExp emoji = RegExp(
      r'[\u{1F1E6}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]',
      unicode: true,
    );
    expect(
      emoji.hasMatch(body),
      isFalse,
      reason: 'found an emoji codepoint in the served document; full '
          'body: $body',
    );

    expect(
      body.contains('Note that'),
      isFalse,
      reason: 'found the banned phrase "Note that" in the document',
    );
    expect(
      body.contains('This ensures'),
      isFalse,
      reason: 'found the banned phrase "This ensures" in the document',
    );
  });

  test(
      'PRIVACY_CONTACT_EMAIL set to a non-empty value puts that exact '
      'address in the document', () async {
    const String email = 'privacy-test@example.invalid';
    final _ServerProcess proc = await _ServerProcess.start(
      setContactEmail: true,
      contactEmail: email,
    );
    activeProcess = proc;

    final HttpClientResponse response = await _send(
      client,
      proc.uri('/privacy'),
    );
    final String body = await _bodyOf(response);

    expect(
      response.statusCode,
      200,
      reason: 'GET /privacy with PRIVACY_CONTACT_EMAIL="$email" set must '
          'still answer 200, got ${response.statusCode} with body "$body"',
    );
    expect(
      body.contains(email),
      isTrue,
      reason: 'expected the exact configured address "$email" in the '
          'document when PRIVACY_CONTACT_EMAIL is set; full body: $body',
    );
  });

  test(
      'PRIVACY_CONTACT_EMAIL unset omits the contact paragraph and still '
      'answers 200', () async {
    final _ServerProcess proc = await _ServerProcess.start(
      setContactEmail: false,
    );
    activeProcess = proc;

    final HttpClientResponse response = await _send(
      client,
      proc.uri('/privacy'),
    );
    final String body = await _bodyOf(response);

    expect(
      response.statusCode,
      200,
      reason: 'GET /privacy with PRIVACY_CONTACT_EMAIL unset must still '
          'answer 200, got ${response.statusCode} with body "$body"',
    );
    expect(
      body.toLowerCase().contains('@'),
      isFalse,
      reason: 'expected no contact address (no "@") in the document when '
          'PRIVACY_CONTACT_EMAIL is unset or empty; full body: $body',
    );
  });

  group('the required claims, each by a distinctive phrase', () {
    late ServerHarness harness;
    late String body;

    setUp(() async {
      harness = ServerHarness.build();
      active = harness;
      await harness.start();
      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      body = await _bodyOf(response);
    });

    test('no account is needed, Google sign-in is optional, deletion linked',
        () {
      final String lower = body.toLowerCase();
      expect(
        body.contains('You do not need an account'),
        isTrue,
        reason: 'expected the phrase "You do not need an account" in the '
            'document (order X223: no account is needed to play); full '
            'body: $body',
      );
      expect(
        body.contains('Signing in with Google is optional'),
        isTrue,
        reason: 'expected "Signing in with Google is optional" in the '
            'document; full body: $body',
      );
      expect(
        lower.contains('can play every game without it'),
        isTrue,
        reason: 'expected the page to say the game is fully playable '
            'without signing in; full body: $body',
      );
      expect(
        RegExp(r'<a\s[^>]*href="/account/delete"[^>]*>').hasMatch(body),
        isTrue,
        reason: 'expected a real anchor with href exactly /account/delete; '
            'full body: $body',
      );
    });

    test(
        'advertising is disclosed (section 55): the network, what it '
        'collects, consent; no analytics and no crash reporting', () {
      final String lower = body.toLowerCase();
      for (final String phrase in <String>[
        'google admob',
        'advertising id',
        'ip address',
        'consent',
        'privacy choices',
        'never during a game',
        'no analytics library',
        'no third-party crash reporting',
      ]) {
        expect(
          lower.contains(phrase),
          isTrue,
          reason: 'expected the phrase "$phrase" in the document; full '
              'body: $body',
        );
      }
      expect(
        lower.contains('no advertising'),
        isFalse,
        reason: 'the app shows ads, so the page must not say "no '
            'advertising"; full body: $body',
      );
    });

    test('a display name entered for a seat is visible to the room', () {
      final String lower = body.toLowerCase();
      expect(
        lower.contains('display name'),
        isTrue,
        reason: 'expected the phrase "display name" in the document; full '
            'body: $body',
      );
      expect(
        lower.contains('visible to'),
        isTrue,
        reason: 'expected the phrase "visible to" in the document; full '
            'body: $body',
      );
    });

    test('rooms are temporary and are deleted when they end or expire', () {
      final String lower = body.toLowerCase();
      expect(
        lower.contains('rooms are temporary'),
        isTrue,
        reason: 'expected the phrase "rooms are temporary" in the '
            'document; full body: $body',
      );
      expect(
        lower.contains('expire'),
        isTrue,
        reason: 'expected some mention of "expire" (rooms ending or '
            'expiring) in the document; full body: $body',
      );
    });

    test(
        'the server records IP address, connection time and error '
        'information', () {
      final String lower = body.toLowerCase();
      expect(
        lower.contains('ip address'),
        isTrue,
        reason: 'expected the phrase "IP address" in the document; full '
            'body: $body',
      );
      expect(
        lower.contains('connection'),
        isTrue,
        reason: 'expected some mention of "connection" (time of the '
            'connection) in the document; full body: $body',
      );
      expect(
        lower.contains('error'),
        isTrue,
        reason: 'expected some mention of "error" (error information) in '
            'the document; full body: $body',
      );
    });

    test('the app is not directed at children under 13', () {
      final String lower = body.toLowerCase();
      expect(
        lower.contains('under 13'),
        isTrue,
        reason: 'expected the phrase "under 13" in the document; full '
            'body: $body',
      );
    });
  });

  test(
    '/health still answers exactly as it did before /privacy existed',
    () async {
      final ServerHarness harness = ServerHarness.build();
      active = harness;
      await harness.start();

      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/health'),
      );
      final String body = await _bodyOf(response);

      expect(
        response.statusCode,
        200,
        reason: 'GET /health regressed after adding /privacy: expected 200, '
            'got ${response.statusCode} with body "$body"',
      );
      expect(
        response.headers.value('content-type'),
        contains('application/json'),
        reason: 'GET /health content-type regressed after adding /privacy: '
            'got "${response.headers.value('content-type')}"',
      );
      expect(
        response.headers.value('cache-control'),
        'no-store',
        reason: 'GET /health cache-control regressed after adding /privacy: '
            'got "${response.headers.value('cache-control')}"',
      );
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map<String, Object?>) {
        fail('GET /health regressed: expected a JSON object body, got: $body');
      }
      expect(
        decoded['status'],
        'ok',
        reason: 'GET /health "status" field regressed after adding '
            '/privacy, got ${decoded['status']}',
      );
    },
  );

  // Order 048, verdict of run 17, defect 1: the contact paragraph is
  // configuration-driven (spec item 13), but the "Data you can ask about"
  // section names "the address below" regardless of whether an address is
  // configured. With PRIVACY_CONTACT_EMAIL unset there is no address and
  // nothing below to point at; that sentence, and the "Contact." section it
  // refers to, must both disappear together, not just one of them.
  //
  // The verdict also asks for a general internal-consistency assertion: that
  // every occurrence of "below", "above" or "following" in the rendered text
  // points at something that actually exists. That is not expressible here
  // without guessing. Resolving "the thing it points at" for an arbitrary
  // occurrence of one of those words is a natural-language reading task, not
  // a structural check a test can perform without first deciding, by hand,
  // what each occurrence is supposed to refer to -- which means hardcoding
  // today's draft wording into the assertion and calling it general. The one
  // occurrence of "below" this policy contains today is exactly the case the
  // verdict already names concretely, so the two cases below are asserted
  // directly instead of through an invented general mechanism.
  group(
    'PRIVACY_CONTACT_EMAIL: the "address below" cross-reference resolves '
    'in both configurations',
    () {
      test(
          'unset: no "address below" reference and no dangling '
          '"if you believe we hold something about you" sentence', () async {
        final _ServerProcess proc = await _ServerProcess.start(
          setContactEmail: false,
        );
        activeProcess = proc;

        final HttpClientResponse response = await _send(
          client,
          proc.uri('/privacy'),
        );
        final String body = await _bodyOf(response);

        expect(
          response.statusCode,
          200,
          reason: 'GET /privacy with PRIVACY_CONTACT_EMAIL unset must still '
              'answer 200, got ${response.statusCode} with body "$body"',
        );
        expect(
          body.contains('address below'),
          isFalse,
          reason: 'with PRIVACY_CONTACT_EMAIL unset there is no address and '
              'nothing below to point at, but the document still contains '
              'the phrase "address below"; full body: $body',
        );
        expect(
          body.contains(
            'If you believe we hold something about you',
          ),
          isFalse,
          reason: 'with PRIVACY_CONTACT_EMAIL unset the sentence directing '
              'the reader to write to an address that does not exist must '
              'not appear, but the document contains it; full body: $body',
        );
      });

      test(
          'unset: the Data you can ask about section is still present and '
          'still ends at "...nothing to give you a copy of or to '
          'delete."', () async {
        final _ServerProcess proc = await _ServerProcess.start(
          setContactEmail: false,
        );
        activeProcess = proc;

        final HttpClientResponse response = await _send(
          client,
          proc.uri('/privacy'),
        );
        final String body = await _bodyOf(response);

        expect(
          body.contains('Data you can ask about'),
          isTrue,
          reason: 'the "Data you can ask about" section must still be '
              'present with PRIVACY_CONTACT_EMAIL unset, just without the '
              'dangling reference to an address; full body: $body',
        );
        expect(
          body.contains(
            'nothing to give you a copy of or to delete.',
          ),
          isTrue,
          reason: 'expected the section to still end at "...nothing to '
              'give you a copy of or to delete." with PRIVACY_CONTACT_EMAIL '
              'unset; full body: $body',
        );
      });

      test(
          'set: the address-below sentence and the Contact section are '
          'both present', () async {
        const String email = 'crossref-test@example.invalid';
        final _ServerProcess proc = await _ServerProcess.start(
          setContactEmail: true,
          contactEmail: email,
        );
        activeProcess = proc;

        final HttpClientResponse response = await _send(
          client,
          proc.uri('/privacy'),
        );
        final String body = await _bodyOf(response);

        expect(
          response.statusCode,
          200,
          reason: 'GET /privacy with PRIVACY_CONTACT_EMAIL="$email" set '
              'must still answer 200, got ${response.statusCode} with body '
              '"$body"',
        );
        expect(
          body.contains(
            'write to the address below and we will act on it',
          ),
          isTrue,
          reason: 'with PRIVACY_CONTACT_EMAIL set, the sentence directing '
              'the reader to the address below must be present; full body: '
              '$body',
        );
        expect(
          body.contains('Contact'),
          isTrue,
          reason: 'with PRIVACY_CONTACT_EMAIL set, a Contact section must '
              'be present for "address below" to point at; full body: '
              '$body',
        );
      });

      test(
          'set: the configured address appears within the Contact section, '
          'after its heading', () async {
        const String email = 'crossref-test@example.invalid';
        final _ServerProcess proc = await _ServerProcess.start(
          setContactEmail: true,
          contactEmail: email,
        );
        activeProcess = proc;

        final HttpClientResponse response = await _send(
          client,
          proc.uri('/privacy'),
        );
        final String body = await _bodyOf(response);

        final int contactHeadingIndex = body.indexOf('Contact');
        expect(
          contactHeadingIndex,
          greaterThanOrEqualTo(0),
          reason: 'expected a "Contact" heading somewhere in the document '
              'with PRIVACY_CONTACT_EMAIL set; full body: $body',
        );
        final int emailIndex = body.indexOf(email);
        expect(
          emailIndex,
          greaterThanOrEqualTo(0),
          reason: 'expected the exact configured address "$email" in the '
              'document; full body: $body',
        );
        expect(
          emailIndex,
          greaterThan(contactHeadingIndex),
          reason: 'expected the configured address to appear after the '
              '"Contact" heading, inside the contact section, not before '
              'it; Contact heading at index $contactHeadingIndex, address '
              'at index $emailIndex; full body: $body',
        );
      });
    },
  );

  // Work order 216: the paragraph under "Verifiable rolls." states the
  // 90-day verification record, and the "Last updated" line moves to
  // 2026-09-30. On origin/main today, before the paired source change
  // lands, every case in this group is expected to fail.
  group('work order 216: the 90-day verification record', () {
    late ServerHarness harness;
    late String body;

    setUp(() async {
      harness = ServerHarness.build();
      active = harness;
      await harness.start();
      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      body = await _bodyOf(response);
    });

    test(
        'the exact 90-day verification record paragraph appears as one '
        'contiguous string once tags are stripped and whitespace is '
        'collapsed', () {
      final String normalized = _stripTagsAndCollapseWhitespace(body);

      expect(
        normalized.contains(_ninetyDayVerificationParagraph),
        isTrue,
        reason: 'expected the exact paragraph work order 216 specifies '
            '(reproduced literally in this test, not imported from '
            'privacy_page.dart) to appear as one contiguous string in the '
            'served document once its tags are stripped and its '
            'whitespace collapsed to single spaces. Expected paragraph: '
            '"$_ninetyDayVerificationParagraph". Normalized body was: '
            '"$normalized"',
      );
    });

    test(
        'the 90-day sentence sits under the Verifiable rolls. heading, '
        'before the next <h2>', () {
      final int headingIndex = body.indexOf('Verifiable rolls.');
      expect(
        headingIndex,
        greaterThanOrEqualTo(0),
        reason: 'expected the heading text "Verifiable rolls." somewhere '
            'in the document; full body: $body',
      );

      final int sentenceIndex = body.indexOf(_ninetyDaySentenceFragment);
      expect(
        sentenceIndex,
        greaterThanOrEqualTo(0),
        reason: 'expected to find the literal fragment '
            '"$_ninetyDaySentenceFragment" in the document body; full '
            'body: $body',
      );

      final List<RegExpMatch> headingTagsAfter = RegExp(r'<h2[^>]*>')
          .allMatches(body)
          .where((RegExpMatch match) => match.start > headingIndex)
          .toList();
      final int nextHeadingIndex =
          headingTagsAfter.isEmpty ? body.length : headingTagsAfter.first.start;

      expect(
        sentenceIndex,
        greaterThan(headingIndex),
        reason: 'expected the 90-day sentence (found at index '
            '$sentenceIndex) to come after the "Verifiable rolls." '
            'heading (found at index $headingIndex); full body: $body',
      );
      expect(
        sentenceIndex,
        lessThan(nextHeadingIndex),
        reason: 'expected the 90-day sentence (found at index '
            '$sentenceIndex) to come before the next <h2> (found at index '
            '$nextHeadingIndex), i.e. still under "Verifiable rolls." and '
            'not under whatever heading follows it; full body: $body',
      );
    });

    test('Last updated: 2026-12-29 appears exactly once', () {
      final int occurrences = RegExp(RegExp.escape(_expectedLastUpdatedLine))
          .allMatches(body)
          .length;
      expect(
        occurrences,
        1,
        reason: 'expected the literal line "$_expectedLastUpdatedLine" to '
            'appear exactly once in the document, got $occurrences '
            'occurrence(s); full body: $body',
      );
    });

    test(
        'the existing No advertising paragraph is unchanged, so a '
        'rewrite of the wrong paragraph fails', () {
      final String rendered = _renderedText(body);
      expect(
        rendered.contains(_unchangedNoAdvertisingSentence),
        isTrue,
        reason: 'expected the sentences of work order 711 '
            '"$_unchangedNoAdvertisingSentence" to be present in the '
            'rendered text; rendered text: $rendered',
      );
    });
  });

  // Work order 711: the page stops saying what v1.55.0 made untrue (no
  // device identifier, rooms of invited people only), and the advertising
  // paragraph's pointer to the install id section names a heading the page
  // really has. Expected red until the paired source change lands.
  group('work order 711: open rooms and the install id', () {
    late ServerHarness harness;
    late String body;

    setUp(() async {
      harness = ServerHarness.build();
      active = harness;
      await harness.start();
      final HttpClientResponse response = await _send(
        client,
        _httpUri(harness, '/privacy'),
      );
      expect(
        response.statusCode,
        200,
        reason: 'GET /privacy must answer 200 before its text is checked',
      );
      body = await _bodyOf(response);
    });

    test('the old "no device identifier collected" sentence is gone', () {
      final String rendered = _renderedText(body);
      expect(
        rendered.contains('no device identifier collected'),
        isFalse,
        reason: 'the app sends a random install id, so the page must not '
            'say "no device identifier collected" (work order 711, item 1); '
            'rendered text: $rendered',
      );
    });

    test('the page no longer says "people you invited"', () {
      final String rendered = _renderedText(body);
      expect(
        rendered.contains('people you invited'),
        isFalse,
        reason: 'open rooms seat players nobody invited, so "people you '
            'invited" must be gone (work order 711, item 2); rendered '
            'text: $rendered',
      );
    });

    test(
        'the advertising paragraph names the install id section by its '
        'exact heading', () {
      final String quoted = _installIdSectionHeading.substring(
        0,
        _installIdSectionHeading.length - 1,
      );
      final int headingAt = body.indexOf('<h2>$_installIdSectionHeading</h2>');
      expect(
        headingAt,
        greaterThanOrEqualTo(0),
        reason: 'expected the heading <h2>$_installIdSectionHeading</h2> in '
            'the document; full body: $body',
      );
      final int installIdAt = body.indexOf('random install id', headingAt);
      final int nextHeadingAt = body.indexOf('<h2>', headingAt + 1);
      expect(
        installIdAt >= 0 && (nextHeadingAt < 0 || installIdAt < nextHeadingAt),
        isTrue,
        reason: 'the install id paragraph must sit under '
            '"$_installIdSectionHeading" (heading at $headingAt, "random '
            'install id" after it at $installIdAt, next <h2> at '
            '$nextHeadingAt); full body: $body',
      );
      final RegExpMatch? ads = RegExp(
        r'<h2>Advertising\.</h2>\s*<p>.*?</p>\s*'
        r'<p>(.*?)</p>',
        dotAll: true,
      ).firstMatch(body);
      expect(
        ads,
        isNotNull,
        reason: 'no second paragraph under the "Advertising." heading; '
            'full body: $body',
      );
      final String paragraph = _renderedText(ads!.group(1)!);
      final List<String> named = RegExp(r'"([^"]*)"')
          .allMatches(paragraph)
          .map((RegExpMatch m) => m.group(1)!)
          .toList();
      expect(
        named,
        <String>[quoted, 'Counting games'],
        reason: 'the advertising paragraph must name the install id '
            'section exactly once, as "$quoted" (its heading without the '
            'full stop), then "Counting games"; it names $named. Paragraph: $paragraph',
      );
    });
  });
}
