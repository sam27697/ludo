// Proof for docs/PROTOCOL.md section 47 (order 778t, X266 phase A): the admin
// panel's sign-in, live page, voice and floor settings, audit and the rule
// that a request without a session learns nothing.
//
// Written from section 47 and the interface frozen in order 778 (`AdminConfig`,
// `parseAdminSubs`, `adminRoutes` and the `admin:` argument of `WireServer`),
// never from the implementation. Every case runs a real WireServer on a real
// HttpServer on an ephemeral loopback port and speaks plain HTTP (redirects
// off) or the real game socket to it, against a real temporary admin
// directory. Time is a FakeClock moved by hand; nothing sleeps. The server's
// `Random` is seeded with 266. A failure message names the scenario, the seed
// and the command that reruns the one case.
//
// Readings the spec leaves open, taken conservatively and listed once:
// - `settings.json` is read as a JSON object with the key `min_build` holding
//   an integer. The voice value's encoding in the file is not asserted.
// - In an audit line, `after` of a min_build change is read as the integer
//   900, not the string "900". `before` is only required to be present.
// - A cleared cookie is read as a `ludo_admin` Set-Cookie with `Max-Age=0`
//   or an empty value.
// - Logout is asserted inside the 10 minute window only; whether a stale
//   session may log out is not asserted.
// - Each of the other `admin_login` result words (47.4 item 4) is asserted
//   only for the failure it plainly names: `form_refused` for a cookie and
//   field mismatch, `bad_token` for a token that does not verify.
// - Writes during one case are spaced seven fake seconds apart, so the
//   per-minute POST limit is never what a case measures.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/src/admin.dart';
import 'package:test/test.dart';

import 'support/c720_jwt.dart';
import 'support/x266a_harness.dart';

const List<String> _liveLabels = <String>[
  'Rooms in lobby',
  'Rooms playing',
  'Rooms finished',
  'Sockets open',
  'Computer seats',
  'Voice rooms',
  'Matching line',
  'Floor applied',
  'Floor env',
  'Floor file',
  'Floor admin',
];

/// The server's answer for a path nothing serves, the yardstick of 47.3.
Future<Res> _unknown(AdminRig rig) => rig.get('/no-such-page');

/// Fails unless [res] is byte for byte the 404 page of [rig].
Future<void> _expectUnknownPage(AdminRig rig, Res res, String what) async {
  final Res unknown = await _unknown(rig);
  expect(
    unknown.status,
    404,
    reason: rig.why('GET /no-such-page itself must be 404; got '
        '${unknown.shown}'),
  );
  expect(
    res.status,
    unknown.status,
    reason: rig.why('$what must answer the status of an unknown path '
        '(${unknown.status}); got ${res.shown}'),
  );
  expect(
    res.contentType,
    unknown.contentType,
    reason: rig.why('$what must answer the content type of an unknown path '
        '("${unknown.contentType}"); got "${res.contentType}"'),
  );
  expect(
    res.bodyBytes,
    unknown.bodyBytes,
    reason: rig.why('$what must answer the very bytes of an unknown path '
        '("${unknown.body}"); got "${res.body}"'),
  );
}

void _expectNothingLogged(AdminRig rig, Map<String, String> secrets) {
  secrets.forEach((String label, String secret) {
    for (final String line in rig.printed) {
      expect(
        line.contains(secret),
        isFalse,
        reason: rig.why('no log line may carry the $label (47.4 item 4); '
            'found it in "$line"'),
      );
    }
  });
}

bool _printed(AdminRig rig, String text) =>
    rig.printed.any((String l) => l.contains(text));

String _hash12(String sub) => accountHashOf(sub).substring(0, 12);

void main() {
  late List<AdminRig> rigs;

  setUp(() {
    rigs = <AdminRig>[];
  });

  tearDown(() async {
    for (final AdminRig r in rigs.reversed) {
      await r.close();
    }
  });

  Future<AdminRig> start(
    String scenario, {
    bool admin = true,
    bool signIn = true,
    int minClientBuild = 0,
    bool voiceEnabled = false,
    String? turnSecret,
    Directory? adminDir,
    String? settingsJson,
  }) async {
    final AdminRig rig = await AdminRig.start(
      scenario,
      admin: admin,
      signIn: signIn,
      minClientBuild: minClientBuild,
      voiceEnabled: voiceEnabled,
      turnSecret: turnSecret,
      adminDir: adminDir,
      settingsJson: settingsJson,
    );
    rigs.add(rig);
    return rig;
  }

  // ---------------------------------------------------------------------
  // 1. The panel off
  // ---------------------------------------------------------------------

  const String name1 = '1 panel off: /admin paths answer exactly what an '
      'unknown path answers';
  test(name1, () async {
    final Map<String, Future<AdminRig> Function()> variants =
        <String, Future<AdminRig> Function()>{
      'no admin argument': () => start(name1, admin: false),
      'admin argument with sign-in off': () => start(name1, signIn: false),
    };
    for (final MapEntry<String, Future<AdminRig> Function()> v
        in variants.entries) {
      final AdminRig rig = await v.value();
      final Res login = await rig.get('/admin/login');
      await _expectUnknownPage(rig, login, '[${v.key}] GET /admin/login');
      final Res live = await rig.get('/admin');
      await _expectUnknownPage(rig, live, '[${v.key}] GET /admin');
      final Res write = await rig.post(
        '/admin/settings',
        <String, String>{'t': 'x', 'min_build': '900'},
      );
      await _expectUnknownPage(rig, write, '[${v.key}] POST /admin/settings');
      final Res loginPost = await rig.loginPost(rig.tokenFor(adminSub));
      await _expectUnknownPage(rig, loginPost, '[${v.key}] POST /admin/login');
      final Res deeper = await rig.get('/admin/audit');
      await _expectUnknownPage(rig, deeper, '[${v.key}] GET /admin/audit');
      expect(
        rig.dirState().settingsText,
        isNull,
        reason: rig.why('[${v.key}] a panel that is off must not write '
            'settings.json'),
      );
    }
  });

  // ---------------------------------------------------------------------
  // 2. The panel on, no session
  // ---------------------------------------------------------------------

  const String name2 = '2 panel on, no session: every session path is the '
      '404 page, the sign-in page is 200';
  test(name2, () async {
    final AdminRig rig = await start(name2);
    for (final (String method, String path) in adminRoutes) {
      if (path == '/admin/login') {
        continue;
      }
      final Res res = method == 'POST'
          ? await rig.post(path, <String, String>{'t': 'x', 'min_build': '1'})
          : await rig.get(path);
      await _expectUnknownPage(rig, res, '$method $path without a session');
    }
    final Res other = await rig.get('/admin/anything');
    await _expectUnknownPage(rig, other, 'GET /admin/anything');
    final Res otherPost = await rig.post(
      '/admin/anything',
      <String, String>{'t': 'x'},
    );
    await _expectUnknownPage(rig, otherPost, 'POST /admin/anything');
    final Res wrongCookie = await rig.get(
      '/admin',
      rawCookie: 'ludo_admin=${'A' * 43}',
    );
    await _expectUnknownPage(rig, wrongCookie, 'GET /admin with a made-up id');

    final Res login = await rig.get('/admin/login');
    expect(
      login.status,
      200,
      reason: rig.why('GET /admin/login must be 200; got ${login.shown}'),
    );
    expect(
      login.body,
      contains('accounts.google.com/gsi/client'),
      reason: rig.why('the sign-in page must load Google\'s script; got '
          '${login.shown}'),
    );
    expect(
      RegExp(r'data-login_uri="[^"]*/admin/login"').hasMatch(login.body),
      isTrue,
      reason: rig.why('the sign-in page must carry data-login_uri ending '
          '/admin/login; got ${login.shown}'),
    );
    expect(
      rig.dirState().auditText,
      isEmpty,
      reason: rig.why('requests without a session must not write the audit'),
    );
  });

  // ---------------------------------------------------------------------
  // 3. POST /admin/login
  // ---------------------------------------------------------------------

  const String name3 = '3 sign-in POST: mismatch, bad token and a stranger '
      'get the 404 page, the listed admin gets a hardened cookie';
  test(name3, () async {
    final AdminRig rig = await start(name3);
    final Map<String, String> secrets = <String, String>{
      'admin sub': adminSub,
      'stranger sub': strangerSub,
    };

    final String mismatchToken = rig.tokenFor(adminSub);
    secrets['token (mismatch case)'] = mismatchToken;
    final Res mismatch = await rig.loginPost(
      mismatchToken,
      fieldCsrf: 'field-value',
      cookieCsrf: 'cookie-value',
    );
    await _expectUnknownPage(rig, mismatch, 'cookie and field mismatch');
    final Res noCookie = await rig.loginPost(
      mismatchToken,
      cookieCsrf: null,
    );
    await _expectUnknownPage(rig, noCookie, 'field without a cookie');

    final String tampered = withFlippedSignatureByte(rig.tokenFor(adminSub));
    secrets['token (tampered case)'] = tampered;
    final Res bad = await rig.loginPost(tampered);
    await _expectUnknownPage(rig, bad, 'a token with a flipped signature bit');
    final Res junk = await rig.loginPost('not-a-token-at-all');
    await _expectUnknownPage(rig, junk, 'a string that is no token');

    final String strangerToken = rig.tokenFor(strangerSub);
    secrets['token (stranger case)'] = strangerToken;
    final Res stranger = await rig.loginPost(strangerToken);
    await _expectUnknownPage(rig, stranger, 'a valid token off the list');
    expect(
      stranger.adminCookies,
      isEmpty,
      reason: rig.why('a refused sign-in must set no ludo_admin cookie; got '
          '${stranger.setCookies}'),
    );

    final String goodToken = rig.tokenFor(adminSub);
    secrets['token (good case)'] = goodToken;
    final Res ok = await rig.loginPost(goodToken);
    expect(
      ok.status,
      200,
      reason: rig.why('the listed admin must get 200; got ${ok.shown}'),
    );
    final List<String> cookies = ok.adminCookies;
    expect(
      cookies,
      hasLength(1),
      reason: rig.why('exactly one ludo_admin Set-Cookie expected; got '
          '${ok.setCookies}'),
    );
    final String cookie = cookies.single;
    for (final String attribute in <String>[
      'HttpOnly',
      'Secure',
      'SameSite=Strict',
      'Path=/admin',
      'Max-Age=43200',
    ]) {
      expect(
        cookie,
        contains(attribute),
        reason: rig.why('the session cookie must carry "$attribute"; got '
            '"$cookie"'),
      );
    }
    final String? id = rig.sessionIdOf(ok);
    expect(
      id,
      isNotNull,
      reason: rig.why('cookie must be ludo_admin=<id>; got "$cookie"'),
    );
    expect(
      RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(id!),
      isTrue,
      reason: rig.why('a session id is 32 random bytes in base64url without '
          'padding (43 characters); got "$id"'),
    );
    expect(
      ok.body,
      contains('<meta http-equiv="refresh" content="0;url=/admin">'),
      reason: rig.why('the sign-in answer must move on with a meta refresh '
          'to /admin; got ${ok.shown}'),
    );
    secrets['session id'] = id;

    expect(
      _printed(rig, 'admin_login result=ok'),
      isTrue,
      reason: rig.why('expected a line "admin_login result=ok"; printed: '
          '${rig.printed}'),
    );
    expect(
      _printed(rig, 'admin_login result=refused hash=${_hash12(strangerSub)}'),
      isTrue,
      reason: rig.why('expected "admin_login result=refused hash='
          '${_hash12(strangerSub)}" for the off-list token; printed: '
          '${rig.printed}'),
    );
    expect(
      _printed(rig, 'admin_login result=bad_token'),
      isTrue,
      reason: rig.why('expected "admin_login result=bad_token" for the '
          'tampered token; printed: ${rig.printed}'),
    );
    expect(
      _printed(rig, 'admin_login result=form_refused'),
      isTrue,
      reason: rig.why('expected "admin_login result=form_refused" for the '
          'cookie and field mismatch; printed: ${rig.printed}'),
    );
    _expectNothingLogged(rig, secrets);
  });

  // ---------------------------------------------------------------------
  // 4. The live page
  // ---------------------------------------------------------------------

  const String name4 = '4 live page: eleven labels with numbers, a created '
      'room raises Rooms in lobby by one';
  test(name4, () async {
    final AdminRig rig = await start(name4);
    final AdminSession session = await rig.login();
    final Res before = await rig.get('/admin', session: session);
    expect(
      before.status,
      200,
      reason: rig.why('GET /admin with a session must be 200; got '
          '${before.shown}'),
    );
    for (final String label in _liveLabels) {
      rig.liveNumber(before, label);
    }
    expect(
      before.body,
      matches(RegExp(r'name="t" value="[A-Za-z0-9_-]+"')),
      reason: rig.why('the live page must carry the write token as a hidden '
          'input; got ${before.shown}'),
    );
    final int? lobbyBefore = rig.liveNumber(before, 'Rooms in lobby');
    final int? socketsBefore = rig.liveNumber(before, 'Sockets open');
    expect(
      lobbyBefore,
      isNotNull,
      reason: rig.why('Rooms in lobby must be a number, not "-"'),
    );
    expect(
      rig.liveNumber(before, 'Floor file'),
      isNull,
      reason: rig.why('Floor file shows "-" when there is no file'),
    );

    await rig.lobbyRoom();
    final Res after = await rig.get('/admin', session: session);
    expect(
      rig.liveNumber(after, 'Rooms in lobby'),
      lobbyBefore! + 1,
      reason: rig.why('one create_room over the wire must raise Rooms in '
          'lobby from $lobbyBefore to ${lobbyBefore + 1}'),
    );
    expect(
      rig.liveNumber(after, 'Sockets open'),
      greaterThan(socketsBefore!),
      reason: rig.why('an open game socket must raise Sockets open above '
          '$socketsBefore'),
    );
    expect(
      rig.liveNumber(after, 'Rooms playing'),
      rig.liveNumber(before, 'Rooms playing'),
      reason: rig.why('a lobby room must not change Rooms playing'),
    );
  });

  // ---------------------------------------------------------------------
  // 5. Headers and robots
  // ---------------------------------------------------------------------

  const String name5 = '5 every admin answer with a session carries the '
      'no-index headers, robots.txt disallows /admin';
  test(name5, () async {
    final AdminRig rig = await start(name5);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final Map<String, Res> answers = <String, Res>{
      'GET /admin': await rig.get('/admin', session: session),
      'GET /admin/settings': await rig.get('/admin/settings', session: session),
      'GET /admin/audit': await rig.get('/admin/audit', session: session),
      'POST /admin/settings (303)': await rig.post(
        '/admin/settings',
        <String, String>{'t': t, 'min_build': '5'},
        session: session,
      ),
      'POST /admin/settings (403)': await rig.post(
        '/admin/settings',
        <String, String>{'t': 'wrong', 'min_build': '5'},
        session: session,
      ),
      'POST /admin (405)': await rig.post(
        '/admin',
        <String, String>{'t': t},
        session: session,
      ),
    };
    answers.forEach((String label, Res res) {
      expect(
        res.header('x-robots-tag'),
        'noindex, nofollow',
        reason: rig.why('$label must carry X-Robots-Tag: noindex, nofollow; '
            'got ${res.shown} headers ${res.headers}'),
      );
      expect(
        res.header('cache-control'),
        'no-store',
        reason: rig.why('$label must carry Cache-Control: no-store; got '
            '"${res.header('cache-control')}"'),
      );
      expect(
        res.header('referrer-policy'),
        'no-referrer',
        reason: rig.why('$label must carry Referrer-Policy: no-referrer; got '
            '"${res.header('referrer-policy')}"'),
      );
    });

    final Res robots = await rig.get('/robots.txt');
    expect(
      robots.body,
      contains('Disallow: /admin'),
      reason: rig.why('robots.txt must contain "Disallow: /admin"; got '
          '${robots.shown}'),
    );
    final List<String> groups = robots.body.split(RegExp(r'\n\s*\n'));
    final Iterable<String> star = groups.where(
      (String g) => RegExp(r'^user-agent:\s*\*\s*$',
              multiLine: true, caseSensitive: false)
          .hasMatch(g),
    );
    expect(
      star.any((String g) => g.contains('Disallow: /admin')),
      isTrue,
      reason: rig.why('"Disallow: /admin" must sit in the "User-Agent: *" '
          'group; groups: $groups'),
    );
  });

  // ---------------------------------------------------------------------
  // 6. Writes
  // ---------------------------------------------------------------------

  const String name6 = '6 writes: no token 403, bad token 403, unknown key '
      '400, a valid floor is applied, audited, persisted and survives a '
      'restart';
  test(name6, () async {
    final AdminRig rig = await start(name6);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final DirState before = rig.dirState();
    expect(
      before.auditLines,
      hasLength(1),
      reason: rig.why('after one sign-in the audit holds one login line; got '
          '$before'),
    );

    Future<void> refused(
      String label,
      Map<String, String> fields,
      int status,
    ) async {
      final Res res = await rig.post(
        '/admin/settings',
        fields,
        session: session,
      );
      expect(
        res.status,
        status,
        reason: rig.why('$label must answer $status; got ${res.shown}'),
      );
      expect(
        rig.dirState(),
        before,
        reason: rig.why('$label must change nothing on disk; was $before, '
            'now ${rig.dirState()}'),
      );
      expect(
        await rig.appFloor(),
        0,
        reason: rig.why('$label must not move the floor'),
      );
    }

    await refused(
        'a write without t', <String, String>{'min_build': '900'}, 403);
    await refused(
      'a write with a wrong t',
      <String, String>{'t': 'A' * 22, 'min_build': '900'},
      403,
    );
    await refused('seed=1', <String, String>{'t': t, 'seed': '1'}, 400);
    await refused('dice=6', <String, String>{'t': t, 'dice': '6'}, 400);
    await refused('winner=0', <String, String>{'t': t, 'winner': '0'}, 400);
    await refused(
      'a good key beside an unknown one',
      <String, String>{'t': t, 'min_build': '900', 'seed': '1'},
      400,
    );

    final Res ok = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '900'},
      session: session,
    );
    expect(
      ok.status,
      303,
      reason: rig.why('a valid min_build=900 must answer 303; got ${ok.shown}'),
    );
    expect(
      ok.locationPath,
      '/admin/settings',
      reason: rig.why('the 303 must point to /admin/settings; got '
          '"${ok.header('location')}"'),
    );
    expect(
      await rig.appFloor(),
      900,
      reason: rig.why('GET /app-floor must report 900 after the change'),
    );

    final DirState after = rig.dirState();
    expect(
      after.auditLines,
      hasLength(2),
      reason: rig.why('one login line and one change line expected; got '
          '$after'),
    );
    final Map<String, Object?> line = after.auditLine(1);
    expect(line['key'], 'min_build', reason: rig.why('audit line: $line'));
    expect(
      line.containsKey('before'),
      isTrue,
      reason: rig.why('audit line must carry "before"; got $line'),
    );
    expect(line['after'], 900, reason: rig.why('audit line: $line'));
    expect(
      line['admin'],
      _hash12(adminSub),
      reason: rig.why('audit "admin" must be the first 12 hex of the '
          'admin hash; got $line'),
    );
    expect(
      RegExp(r'^[0-9a-f]{12}$').hasMatch(line['admin']! as String),
      isTrue,
      reason: rig.why('audit "admin" must be 12 lowercase hex; got $line'),
    );
    final Object? at = line['at'];
    expect(
      at is String && at.endsWith('Z') && DateTime.tryParse(at) != null,
      isTrue,
      reason: rig.why('audit "at" must be an ISO-8601 UTC time; got $line'),
    );
    final String? settings = after.settingsText;
    expect(
      settings,
      isNotNull,
      reason: rig.why('settings.json must exist after a change'),
    );
    expect(
      (jsonDecode(settings!) as Map<String, Object?>)['min_build'],
      900,
      reason: rig.why('settings.json must hold min_build 900; got $settings'),
    );
    expect(
      Directory(rig.adminDir.path)
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .where((String n) => n.contains('.tmp') || n.endsWith('.new')),
      isEmpty,
      reason: rig.why('the temporary file must be renamed away'),
    );

    final AdminRig again = await start(
      '$name6 (restart on the same directory)',
      adminDir: rig.adminDir,
    );
    expect(
      await again.appFloor(),
      900,
      reason: again.why('a new server on the same directory must start with '
          'floor 900'),
    );
  });

  // ---------------------------------------------------------------------
  // 7. The floor is the largest of the three
  // ---------------------------------------------------------------------

  const String name7 = '7 floor: the largest of the environment and the '
      'admin value is applied';
  test(name7, () async {
    final AdminRig rig = await start(name7, minClientBuild: 950);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final Res low = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '900'},
      session: session,
    );
    expect(
      low.status,
      303,
      reason: rig.why('min_build=900 under an env floor of 950 is accepted '
          '(303); got ${low.shown}'),
    );
    expect(
      await rig.appFloor(),
      950,
      reason: rig.why('env 950 and admin 900 must apply 950'),
    );
    final Res page = await rig.get('/admin', session: session);
    expect(
      rig.liveNumber(page, 'Floor env'),
      950,
      reason: rig.why('Floor env must show 950'),
    );
    expect(
      rig.liveNumber(page, 'Floor admin'),
      900,
      reason: rig.why('Floor admin must show 900'),
    );
    expect(
      rig.liveNumber(page, 'Floor applied'),
      950,
      reason: rig.why('Floor applied must show 950'),
    );
    final Res high = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '1000'},
      session: session,
    );
    expect(high.status, 303, reason: rig.why('min_build=1000: ${high.shown}'));
    expect(
      await rig.appFloor(),
      1000,
      reason: rig.why('env 950 and admin 1000 must apply 1000'),
    );
    final Res lowerAgain = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '0'},
      session: session,
    );
    expect(
      lowerAgain.status,
      303,
      reason: rig.why('min_build=0 is accepted: ${lowerAgain.shown}'),
    );
    expect(
      await rig.appFloor(),
      950,
      reason: rig.why('admin 0 must fall back to the env floor 950'),
    );
  });

  // ---------------------------------------------------------------------
  // 8. Fresh window and session life
  // ---------------------------------------------------------------------

  const String name8 = '8 stale session: a write after 11 minutes goes to '
      'sign-in and changes nothing, reading lasts 12 hours';
  test(name8, () async {
    final AdminRig rig = await start(name8);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final DirState before = rig.dirState();

    rig.clock.advance(const Duration(minutes: 11));
    final Res stale = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '900'},
      session: session,
    );
    expect(
      stale.status,
      303,
      reason: rig.why('a write 11 minutes after sign-in must answer 303; got '
          '${stale.shown}'),
    );
    expect(
      stale.locationPath,
      '/admin/login',
      reason: rig.why('the stale write must go to /admin/login; got '
          '"${stale.header('location')}"'),
    );
    expect(
      rig.dirState(),
      before,
      reason: rig.why('a stale write must change nothing; was $before, now '
          '${rig.dirState()}'),
    );
    expect(await rig.appFloor(), 0, reason: rig.why('the floor must not move'));
    final Res read = await rig.get('/admin', session: session);
    expect(
      read.status,
      200,
      reason: rig.why('reading stays allowed for 12 hours; got ${read.shown}'),
    );

    final Duration nearEnd = const Duration(hours: 12, seconds: -1) -
        rig.clock.now.difference(session.signedInAt);
    rig.clock.advance(nearEnd);
    final Res last = await rig.get('/admin', session: session);
    expect(
      last.status,
      200,
      reason: rig.why('at exactly 12 hours less one second after sign-in the '
          'session still reads; got ${last.shown}'),
    );
    rig.clock.advance(const Duration(seconds: 2));
    final Res gone = await rig.get('/admin', session: session);
    await _expectUnknownPage(rig, gone, 'GET /admin 12 h + 1 s after sign-in');
  });

  // ---------------------------------------------------------------------
  // 9. Voice
  // ---------------------------------------------------------------------

  const String name9 = '9 voice: off through the panel refuses voice_* on '
      'the wire, on accepts again, on without a TURN secret is 400';
  test(name9, () async {
    final AdminRig rig = await start(
      name9,
      voiceEnabled: true,
      turnSecret: 'x266a-turn-secret-0123456789-abcdefghij',
    );
    final AdminRoom room = await rig.twoSeatRoom();
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);

    final Res off = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'voice': 'off'},
      session: session,
    );
    expect(
      off.status,
      303,
      reason: rig.why('voice=off must answer 303; got ${off.shown}'),
    );
    expect(
      rig.dirState().auditLines.last,
      contains('"voice"'),
      reason: rig.why('the voice change must be audited'),
    );
    final List<(String, Map<String, Object?>)> requests =
        <(String, Map<String, Object?>)>[
      ('voice_talk', <String, Object?>{}),
      ('voice_answer', <String, Object?>{'from': 1, 'accept': true}),
      ('voice_mute', <String, Object?>{'seat': 1, 'on': true}),
      ('voice_mic', <String, Object?>{'on': true}),
      (
        'voice_sig',
        <String, Object?>{'to': 1, 'kind': 'offer', 'payload': 'v=0'},
      ),
    ];
    for (final (String type, Map<String, Object?> data) in requests) {
      final String id = room.host.send(type, data);
      final Map<String, Object?> reply = await room.host.answerTo(id);
      expect(
        reply['t'] == 'error' &&
            (reply['d']! as Map<String, Object?>)['code'] ==
                'VOICE_UNAVAILABLE',
        isTrue,
        reason: rig.why('with voice off through the panel, $type must be '
            'refused VOICE_UNAVAILABLE (46.1); got $reply'),
      );
    }

    final Res on = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'voice': 'on'},
      session: session,
    );
    expect(
      on.status,
      303,
      reason: rig.why('voice=on with the TURN secret configured must answer '
          '303; got ${on.shown}'),
    );
    final String talk = room.host.send('voice_talk', <String, Object?>{});
    final Map<String, Object?> accepted = await room.host.answerTo(talk);
    expect(
      accepted['t'],
      'voice_state',
      reason: rig.why('with voice on again, voice_talk must be accepted '
          '(voice_state); got $accepted'),
    );

    final AdminRig bare = await start(
      '$name9 (no TURN secret)',
      voiceEnabled: false,
    );
    final AdminSession s2 = await bare.login();
    final String t2 = await bare.writeToken(s2);
    final DirState before = bare.dirState();
    final Res refused = await bare.post(
      '/admin/settings',
      <String, String>{'t': t2, 'voice': 'on'},
      session: s2,
    );
    expect(
      refused.status,
      400,
      reason: bare.why('voice=on with no TURN secret must be 400 with a line '
          'saying why; got ${refused.shown}'),
    );
    expect(
      bare.dirState(),
      before,
      reason: bare.why('a refused voice=on must change nothing on disk; was '
          '$before, now ${bare.dirState()}'),
    );
  });

  // ---------------------------------------------------------------------
  // 10. Logout
  // ---------------------------------------------------------------------

  const String name10 = '10 logout: 303 to sign-in, cookie cleared, old '
      'cookie is the 404 page, audit holds login and logout';
  test(name10, () async {
    final AdminRig rig = await start(name10);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);

    final Res noToken = await rig.post(
      '/admin/logout',
      <String, String>{},
      session: session,
    );
    expect(
      noToken.status,
      403,
      reason: rig.why('logout without t must be 403; got ${noToken.shown}'),
    );
    expect(
      (await rig.get('/admin', session: session)).status,
      200,
      reason: rig.why('a refused logout must leave the session alive'),
    );

    final Res out = await rig.post(
      '/admin/logout',
      <String, String>{'t': t},
      session: session,
    );
    expect(
      out.status,
      303,
      reason: rig.why('logout with t must answer 303; got ${out.shown}'),
    );
    expect(
      out.locationPath,
      '/admin/login',
      reason: rig.why('logout must go to /admin/login; got '
          '"${out.header('location')}"'),
    );
    final List<String> cleared = out.adminCookies;
    expect(
      cleared,
      isNotEmpty,
      reason: rig.why('logout must clear the cookie; got ${out.setCookies}'),
    );
    expect(
      cleared.any((String c) =>
          c.contains('Max-Age=0') || c.startsWith('ludo_admin=;')),
      isTrue,
      reason: rig.why('the cleared cookie must carry Max-Age=0 or an empty '
          'value; got $cleared'),
    );
    final Res old = await rig.get('/admin', session: session);
    await _expectUnknownPage(rig, old, 'GET /admin with the logged-out cookie');
    final Res oldWrite = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '1'},
      session: session,
    );
    await _expectUnknownPage(
        rig, oldWrite, 'POST /admin/settings with the logged-out cookie');

    final DirState state = rig.dirState();
    expect(
      state.auditLines,
      hasLength(2),
      reason: rig.why('audit must hold exactly a login and a logout line; '
          'got $state'),
    );
    final Map<String, Object?> login = state.auditLine(0);
    final Map<String, Object?> logout = state.auditLine(1);
    expect(login['event'], 'login', reason: rig.why('first line: $login'));
    expect(logout['event'], 'logout', reason: rig.why('second line: $logout'));
    expect(login['admin'], _hash12(adminSub), reason: rig.why('$login'));
    expect(logout['admin'], _hash12(adminSub), reason: rig.why('$logout'));
    expect(
      login.containsKey('at') && logout.containsKey('at'),
      isTrue,
      reason: rig.why('both lines carry "at"; got $login and $logout'),
    );
  });

  // ---------------------------------------------------------------------
  // 11. Fairness
  // ---------------------------------------------------------------------

  const String name11 =
      '11 fairness: adminRoutes is exactly the 47.3 and 50.9 tables '
      'and no path names a game secret';
  test(name11, () {
    expect(
      adminRoutes,
      const <(String, String)>[
        ('GET', '/admin/login'),
        ('POST', '/admin/login'),
        ('GET', '/admin'),
        ('GET', '/admin/settings'),
        ('POST', '/admin/settings'),
        ('GET', '/admin/audit'),
        ('POST', '/admin/logout'),
        ('GET', '/admin/quick'),
        ('GET', '/admin/quick/new'),
        ('POST', '/admin/quick/new'),
        ('GET', '/admin/quick/edit'),
        ('POST', '/admin/quick/edit'),
        ('POST', '/admin/quick/builtins'),
        ('GET', '/admin/groups'),
        ('POST', '/admin/groups'),
        ('GET', '/admin/suggestions'),
        ('POST', '/admin/suggestions'),
        // X308: section 51.4, photo moderation.
        ('GET', '/admin/photos'),
        ('POST', '/admin/photos'),
      ],
      reason: '[$name11] adminRoutes must be the seven rows of the 47.3 '
          'table and the ten rows of the 50.9 table, in order. Reproduce: cd packages/ludo_server && flock '
          '/tmp/ludo-suite.lock dart test test/x266a_admin_test.dart -n '
          '"$name11"',
    );
    for (final (String method, String path) in adminRoutes) {
      for (final String word in <String>[
        'seed',
        'roll',
        'dice',
        'move',
        'result',
        'winner',
        'score',
      ]) {
        expect(
          path.toLowerCase().contains(word),
          isFalse,
          reason: '[$name11] $method $path must not contain "$word" (47.1 '
              'item 2)',
        );
      }
    }
  });

  // ---------------------------------------------------------------------
  // 12. parseAdminSubs
  // ---------------------------------------------------------------------

  const String name12 = '12 parseAdminSubs: null and blank are empty, a '
      'good list parses, a bad entry throws without its value';
  test(name12, () {
    final String a = accountHashOf('x266a-parse-a');
    final String b = accountHashOf('x266a-parse-b');
    expect(parseAdminSubs(null), isEmpty, reason: '[$name12] null');
    expect(parseAdminSubs(''), isEmpty, reason: '[$name12] empty string');
    expect(parseAdminSubs('   \t '), isEmpty, reason: '[$name12] blank');
    expect(
      parseAdminSubs('  $a ,\t$b  '),
      <String>{a, b},
      reason: '[$name12] two hashes with spaces around them',
    );
    expect(parseAdminSubs(a), <String>{a}, reason: '[$name12] a single hash');

    final Map<String, String> bad = <String, String>{
      'a short entry': 'deadbeef-short-value-marker',
      'an upper case entry': a.toUpperCase(),
      'a non hex entry': 'g' * 64,
      'a 63 character entry': a.substring(1),
      'a 65 character entry': '${a}0',
    };
    bad.forEach((String label, String value) {
      Object? caught;
      try {
        parseAdminSubs('$a, $value');
      } catch (e) {
        caught = e;
      }
      expect(
        caught,
        isA<FormatException>(),
        reason: '[$name12] $label among good entries must throw '
            'FormatException; got $caught',
      );
      final String message = (caught! as FormatException).message;
      expect(
        message,
        contains('LUDO_ADMIN_SUBS'),
        reason: '[$name12] the message for $label must name LUDO_ADMIN_SUBS; '
            'got "$message"',
      );
      expect(
        message.contains(value),
        isFalse,
        reason: '[$name12] the message for $label must not carry the bad '
            'value; got "$message"',
      );
    });
  });

  // ---------------------------------------------------------------------
  // 13. A bad settings file
  // ---------------------------------------------------------------------

  const String name13 = '13 bad settings file: the server starts on '
      'defaults and the file is set aside as settings.json.bad-<epoch>';
  test(name13, () async {
    final AdminRig rig = await start(
      name13,
      minClientBuild: 5,
      settingsJson: '{',
    );
    expect(
      await rig.appFloor(),
      5,
      reason: rig.why('a settings file that cannot be parsed must leave the '
          'floor at the environment value 5'),
    );
    final List<File> aside = rig.adminDir
        .listSync()
        .whereType<File>()
        .where((File f) =>
            f.uri.pathSegments.last.startsWith('settings.json.bad-'))
        .toList();
    expect(
      aside,
      hasLength(1),
      reason: rig.why('exactly one settings.json.bad-<epoch> file expected; '
          'directory holds ${rig.adminDir.listSync()}'),
    );
    expect(
      aside.single.readAsStringSync(),
      '{',
      reason: rig.why('the set-aside file must be the original bytes'),
    );
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final Res ok = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '7'},
      session: session,
    );
    expect(
      ok.status,
      303,
      reason: rig.why('after a bad file the panel must still take writes; '
          'got ${ok.shown}'),
    );
    expect(await rig.appFloor(), 7, reason: rig.why('the write must apply'));
  });

  // ---------------------------------------------------------------------
  // Further ugly cases of the same section
  // ---------------------------------------------------------------------

  const String name14 = '14 values outside their shape are 400 and change '
      'nothing, the edges of min_build are accepted';
  test(name14, () async {
    final AdminRig rig = await start(name14);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final DirState before = rig.dirState();
    final List<Map<String, String>> badForms = <Map<String, String>>[
      <String, String>{'min_build': '-1'},
      <String, String>{'min_build': '100001'},
      <String, String>{'min_build': 'abc'},
      <String, String>{'min_build': ''},
      <String, String>{'min_build': '1.5'},
      <String, String>{'min_build': '9' * 30},
      <String, String>{'voice': 'maybe'},
    ];
    for (final Map<String, String> form in badForms) {
      final Res res = await rig.post(
        '/admin/settings',
        <String, String>{'t': t, ...form},
        session: session,
      );
      expect(
        res.status,
        400,
        reason: rig.why('form $form must answer 400; got ${res.shown}'),
      );
      expect(
        rig.dirState(),
        before,
        reason: rig.why('form $form must change nothing; was $before, now '
            '${rig.dirState()}'),
      );
    }
    for (final String edge in <String>['0', '100000']) {
      final Res res = await rig.post(
        '/admin/settings',
        <String, String>{'t': t, 'min_build': edge},
        session: session,
      );
      expect(
        res.status,
        303,
        reason: rig.why('min_build=$edge is inside 0..100000 and must be '
            '303; got ${res.shown}'),
      );
    }
    expect(
      await rig.appFloor(),
      100000,
      reason: rig.why('min_build=100000 must be applied'),
    );
  });

  const String name15 = '15 wrong method on a session path is 405, a '
      'made-up or empty session cookie is the 404 page';
  test(name15, () async {
    final AdminRig rig = await start(name15);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    for (final (String method, String path) in <(String, String)>[
      ('POST', '/admin'),
      ('GET', '/admin/logout'),
      ('DELETE', '/admin/settings'),
      ('POST', '/admin/audit'),
    ]) {
      final Res res = method == 'POST'
          ? await rig.post(path, <String, String>{'t': t}, session: session)
          : await rig.request(method, path, session: session);
      expect(
        res.status,
        405,
        reason: rig.why('$method $path with a session must be 405; got '
            '${res.shown}'),
      );
    }
    expect(
      (await rig.get('/admin', session: session)).status,
      200,
      reason: rig.why('the 405s must not end the session'),
    );
    for (final String raw in <String>[
      'ludo_admin=',
      'ludo_admin=${session.id}x',
      'ludo_admin=${session.id.substring(1)}',
      'other=${session.id}',
    ]) {
      final Res res = await rig.get('/admin', rawCookie: raw);
      await _expectUnknownPage(rig, res, 'GET /admin with cookie "$raw"');
    }
  });

  const String name16 = '16 audit page: the last lines, newest first';
  test(name16, () async {
    final AdminRig rig = await start(name16);
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    for (final String value in <String>['4711', '4722', '4733']) {
      final Res res = await rig.post(
        '/admin/settings',
        <String, String>{'t': t, 'min_build': value},
        session: session,
      );
      expect(res.status, 303,
          reason: rig.why('min_build=$value: ${res.shown}'));
    }
    final Res page = await rig.get('/admin/audit', session: session);
    expect(
      page.status,
      200,
      reason: rig.why('GET /admin/audit must be 200; got ${page.shown}'),
    );
    final int newest = page.body.indexOf('4733');
    final int older = page.body.indexOf('4711');
    expect(
      newest >= 0 && older >= 0 && newest < older,
      isTrue,
      reason: rig.why(
          'the audit page must list the 4733 line before the 4711 line (newest '
          'first); positions $newest and $older in ${page.shown}'),
    );
    expect(
      page.body,
      contains('login'),
      reason: rig.why('the sign-in line must be on the audit page'),
    );
    expect(
      page.body,
      isNot(contains(session.id)),
      reason: rig.why('the audit page must never show the session id'),
    );
    expect(
      page.body,
      isNot(contains(accountHashOf(adminSub))),
      reason: rig.why('the audit page must show 12 hex of the hash, never '
          'all of it'),
    );
  });

  // ---------------------------------------------------------------------
  // 17 to 20. Return 1: a failing audit, an unusable voice file, the limit
  // ---------------------------------------------------------------------

  const String name17 = '17 audit append fails on a write: 500, settings.json '
      'byte for byte, floor and voice unchanged';
  test(name17, () async {
    final AdminRig rig = await start(
      name17,
      voiceEnabled: true,
      turnSecret: 'x266a-turn-secret-0123456789-abcdefghij',
    );
    final AdminRoom room = await rig.twoSeatRoom();
    final AdminSession session = await rig.login();
    final String t = await rig.writeToken(session);
    final Res first = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '900'},
      session: session,
    );
    expect(
      first.status,
      303,
      reason: rig.why('the setup write min_build=900 must answer 303; got '
          '${first.shown}'),
    );
    final String? settingsBefore = rig.dirState().settingsText;
    expect(
      settingsBefore,
      isNotNull,
      reason: rig.why('settings.json must exist after an accepted write'),
    );

    final File audit = File('${rig.adminDir.path}/audit.jsonl');
    audit.deleteSync();
    Directory(audit.path).createSync();

    final Res failed = await rig.post(
      '/admin/settings',
      <String, String>{'t': t, 'min_build': '950', 'voice': 'off'},
      session: session,
    );
    expect(
      failed.status,
      500,
      reason: rig.why('a write whose audit line cannot be appended must '
          'answer 500; got ${failed.shown}'),
    );
    expect(
      rig.dirState().settingsText,
      settingsBefore,
      reason: rig.why('a write whose audit line failed must leave '
          'settings.json byte for byte as it was ($settingsBefore); now '
          '${rig.dirState().settingsText}'),
    );
    expect(
      await rig.appFloor(),
      900,
      reason: rig.why('a write whose audit line failed must not move the '
          'floor from 900 (GET /app-floor)'),
    );
    final String talk = room.host.send('voice_talk', <String, Object?>{});
    final Map<String, Object?> reply = await room.host.answerTo(talk);
    expect(
      reply['t'],
      'voice_state',
      reason: rig.why('a write whose audit line failed must not switch voice '
          'off; voice_talk should be accepted (voice_state); got $reply'),
    );
  });

  const String name18 = '18 audit append fails on sign-in: no cookie, and '
      'any cookie on /admin is the 404 page';
  test(name18, () async {
    final AdminRig rig = await start(name18);
    Directory('${rig.adminDir.path}/audit.jsonl').createSync();

    final Res res = await rig.loginPost(rig.tokenFor(adminSub));
    expect(
      rig.sessionIdOf(res),
      isNull,
      reason: rig.why('a sign-in whose audit line cannot be appended must '
          'issue no ludo_admin cookie; got ${res.shown}, set-cookie '
          '${res.setCookies}'),
    );
    expect(
      res.adminCookies,
      isEmpty,
      reason: rig.why('no ludo_admin Set-Cookie of any kind may be sent; got '
          '${res.adminCookies}'),
    );
    for (final String raw in <String>[
      'ludo_admin=',
      'ludo_admin=0',
      'ludo_admin=${'a' * 32}',
      'ludo_admin=${'A1_-' * 11}',
    ]) {
      final Res page = await rig.get('/admin', rawCookie: raw);
      await _expectUnknownPage(rig, page, 'GET /admin with cookie "$raw"');
    }
  });

  const String name19 = '19 settings.json voice on without a usable TURN '
      'secret: voice stays off, one line printed, file unchanged';
  test(name19, () async {
    const String file = '{"voice":"on","min_build":700}';
    for (final String? secret in <String?>[null, 'short']) {
      final String label = secret == null ? 'no secret' : 'short secret';
      final AdminRig rig = await start(
        '$name19 ($label)',
        voiceEnabled: false,
        turnSecret: secret,
        settingsJson: file,
      );
      expect(
        rig.printed,
        contains('admin_settings voice_on_ignored reason=no_turn'),
        reason: rig.why('starting with voice "on" in settings.json and $label '
            'must print the line "admin_settings voice_on_ignored '
            'reason=no_turn"; printed ${rig.printed}'),
      );
      expect(
        rig.dirState().settingsText,
        file,
        reason: rig.why('the settings file must be left as it is; now '
            '${rig.dirState().settingsText}'),
      );
      expect(
        await rig.appFloor(),
        700,
        reason: rig.why('the rest of the file (min_build 700) must still be '
            'applied'),
      );
      final AdminRoom room = await rig.twoSeatRoom();
      final String talk = room.host.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> reply = await room.host.answerTo(talk);
      expect(
        reply['t'] == 'error' &&
            (reply['d']! as Map<String, Object?>)['code'] ==
                'VOICE_UNAVAILABLE',
        isTrue,
        reason: rig.why('with $label the file must not turn voice on; '
            'voice_talk must be refused VOICE_UNAVAILABLE; got $reply'),
      );
    }
  });

  const String name20 = '20 login rate limit: past the account window the '
      'answer is the 404 page and rate_limited, a valid post inside it is '
      'refused too, after the window it signs in';
  test(name20, () async {
    final AdminRig rig = await start(name20);
    // Section 36.4 / 44.4 window of the account routes: 10 POSTs in 60 s per IP.
    const int limit = 10;
    for (int i = 0; i < limit; i++) {
      final Res res = await rig.post(
        '/admin/login',
        <String, String>{
          'credential': 'forged-$i',
          'g_csrf_token': 'csrf-x266a',
        },
        rawCookie: 'g_csrf_token=csrf-x266a',
        space: false,
      );
      await _expectUnknownPage(rig, res, 'forged post $i inside the window');
    }
    int limited() => rig.printed
        .where((String l) => l.contains('admin_login result=rate_limited'))
        .length;
    expect(
      limited(),
      0,
      reason: rig.why('the first $limit posts are inside the window and must '
          'not log rate_limited; printed ${rig.printed}'),
    );

    final Res over = await rig.post(
      '/admin/login',
      <String, String>{
        'credential': 'forged-over',
        'g_csrf_token': 'csrf-x266a',
      },
      rawCookie: 'g_csrf_token=csrf-x266a',
      space: false,
    );
    await _expectUnknownPage(rig, over, 'forged post past the window');
    expect(
      over.status,
      404,
      reason: rig.why('a refused post must answer 404, never 429; got '
          '${over.shown}'),
    );
    expect(
      limited(),
      1,
      reason: rig.why('one refusal must log admin_login result=rate_limited '
          'once; printed ${rig.printed}'),
    );

    final Res valid = await rig.post(
      '/admin/login',
      <String, String>{
        'credential': rig.tokenFor(adminSub),
        'g_csrf_token': 'csrf-x266a',
      },
      rawCookie: 'g_csrf_token=csrf-x266a',
      space: false,
    );
    await _expectUnknownPage(
        rig, valid, 'a valid admin post inside the refused window');
    expect(
      valid.adminCookies,
      isEmpty,
      reason: rig.why('a valid post inside the refused window must issue no '
          'cookie; got ${valid.setCookies}'),
    );
    expect(
      limited(),
      2,
      reason: rig.why('the second refusal must log its own rate_limited '
          'line; printed ${rig.printed}'),
    );

    rig.clock.advance(const Duration(seconds: 61));
    final Res after = await rig.post(
      '/admin/login',
      <String, String>{
        'credential': rig.tokenFor(adminSub),
        'g_csrf_token': 'csrf-x266a',
      },
      rawCookie: 'g_csrf_token=csrf-x266a',
      space: false,
    );
    expect(
      after.status,
      200,
      reason: rig.why('61 s after the window opened a valid admin post must '
          'sign in (200); got ${after.shown}'),
    );
    expect(
      rig.sessionIdOf(after),
      isNotNull,
      reason: rig.why('the post after the window must carry a ludo_admin '
          'cookie; got ${after.setCookies}'),
    );
  });
}
