// Test support for order X305, section 50: the admin quick messages, their
// audiences and player suggestions. Built on the section 47 rig (a real
// WireServer on a loopback port, a FakeClock, a real admin directory), so
// every case speaks real HTTP and the real game socket.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/src/quick_messages.dart';
import 'package:test/test.dart';

import 'x266a_harness.dart';

export 'x266a_harness.dart';

/// The command that reruns one case of [file].
String x305Repro(String file, String name) =>
    'Reproduce: cd packages/ludo_server && dart test test/$file -n "$name"';

/// Rigs a test opened, closed after it.
class X305Rigs {
  final List<AdminRig> rigs = <AdminRig>[];

  Future<AdminRig> start(
    String scenario, {
    bool admin = true,
    bool signIn = true,
    Directory? adminDir,
  }) async {
    final AdminRig rig = await AdminRig.start(
      scenario,
      admin: admin,
      signIn: signIn,
      adminDir: adminDir,
    );
    rigs.add(rig);
    return rig;
  }

  Future<void> closeAll() async {
    for (final AdminRig r in rigs.reversed) {
      await r.close();
    }
    rigs.clear();
  }
}

int _ipN = 0;

/// Signs [sub] in over `POST /auth/google` from a fresh address and returns
/// the account key of section 44.1.
Future<String> accountKeyFor(AdminRig rig, String sub) async {
  final int n = ++_ipN;
  final HttpClientRequest req =
      await rig.client.postUrl(rig.httpUri('/auth/google'));
  req.followRedirects = false;
  req.headers.set('content-type', 'application/json');
  req.headers.set('X-Forwarded-For', '10.30.5.${n % 250 + 1}');
  final List<int> body = utf8.encode(jsonEncode(<String, Object?>{
    'id_token': rig.tokenFor(sub, name: 'Player'),
  }));
  req.contentLength = body.length;
  req.add(body);
  final HttpClientResponse res = await req.close();
  final String text = await utf8.decodeStream(res);
  if (res.statusCode != 200) {
    fail('fixture: sign-in of $sub must answer 200; got ${res.statusCode} '
        '$text');
  }
  return (jsonDecode(text) as Map<String, Object?>)['account_key']! as String;
}

/// A signed-in admin session and its write token.
class Admin {
  Admin(this.rig, this.session, this.token);

  final AdminRig rig;
  final AdminSession session;
  final String token;

  static Future<Admin> signIn(AdminRig rig) async {
    final AdminSession s = await rig.login();
    return Admin(rig, s, await rig.writeToken(s));
  }

  /// A form POST carrying the write token.
  Future<Res> post(String path, Map<String, String> fields) =>
      rig.post(path, <String, String>{'t': token, ...fields}, session: session);

  Future<Res> get(String path) => rig.get(path, session: session);

  /// Adds a custom message through the panel and returns its new id.
  Future<String> add({
    required String en,
    required String ar,
    String audience = 'all',
    String sound = '',
    String enabled = 'on',
  }) async {
    final Set<String> before = ids(rig);
    final Res res = await post('/admin/quick/new', <String, String>{
      'en': en,
      'ar': ar,
      'audience': audience,
      'sound': sound,
      'enabled': enabled,
    });
    expect(res.status, 303,
        reason: 'fixture: adding "$en" must be 303; got '
            '${res.shown}');
    final Set<String> after = ids(rig);
    final Set<String> added = after.difference(before);
    expect(added, hasLength(1), reason: 'fixture: one id must be added');
    return added.single;
  }

  /// Saves the group [name] with [members].
  Future<void> group(String name, List<String> members) async {
    final Res res = await post('/admin/groups', <String, String>{
      'name': name,
      'members': members.join('\n'),
    });
    expect(res.status, 303,
        reason: 'fixture: saving group $name must be 303; got ${res.shown}');
  }
}

/// The custom ids the live catalog holds.
Set<String> ids(AdminRig rig) => <String>{
      for (final QuickMessage m in rig.registry.quick.state.messages) m.id,
    };

/// One seated socket.
class Seated {
  Seated(this.wire, this.code);

  final AdminWire wire;
  final String code;
}

int _seatN = 0;

/// Creates a 2-seat room on a fresh socket, with an install and, when given,
/// an account key. Everything the seating sent is drained.
Future<Seated> createSeated(AdminRig rig, {String? accountKey}) async {
  final AdminWire w = await rig.openWire();
  final int n = ++_seatN;
  w.send('create_room', <String, Object?>{
    'name': 'Seat$n',
    'players': 2,
    'install': 'inst-x305-create-$n-0123456789',
    if (accountKey != null) 'account_key': accountKey,
  });
  await w.untilType('seat_assigned');
  final Map<String, Object?> room = await w.untilType('room');
  await w.sync();
  return Seated(w, (room['d']! as Map<String, Object?>)['code']! as String);
}

/// Joins [code] on a fresh socket.
Future<Seated> joinSeated(AdminRig rig, String code,
    {String? accountKey}) async {
  final AdminWire w = await rig.openWire();
  final int n = ++_seatN;
  w.send('join_room', <String, Object?>{
    'code': code,
    'name': 'Seat$n',
    'install': 'inst-x305-join-$n-0123456789',
    if (accountKey != null) 'account_key': accountKey,
  });
  await w.untilType('seat_assigned');
  await w.untilType('room');
  await w.sync();
  return Seated(w, code);
}

/// Sends `quick_catalog` and returns the answer frame.
Future<Map<String, Object?>> askCatalog(AdminWire w) async {
  final String id = w.send('quick_catalog', <String, Object?>{});
  return w.answerTo(id);
}

/// The `d` of a frame.
Map<String, Object?> d(Map<String, Object?> frame) =>
    frame['d']! as Map<String, Object?>;

/// The ids in a `quick_catalog` view.
List<String> viewIds(Map<String, Object?> frame) => <String>[
      for (final Object? m in d(frame)['messages']! as List<Object?>)
        (m! as Map<String, Object?>)['id']! as String,
    ];

/// Sends an `emote` and returns the answer to it.
Future<Map<String, Object?>> emote(AdminWire w, String id) async {
  final String mid = w.send('emote', <String, Object?>{'emote': id});
  return w.answerTo(mid);
}

/// The error code of [frame], or null when it is not an error.
String? errorCode(Map<String, Object?> frame) =>
    frame['t'] == 'error' ? d(frame)['code'] as String? : null;
