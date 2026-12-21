// Order X305, section 50.3, 50.5, 50.7 and 50.9: the admin pages for custom
// quick messages, built-in switches and groups. Persistence, the audit
// trail, the write checks of 47.4 and the exact route table.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/src/admin.dart' show adminRoutes;
import 'package:ludo_server/src/quick_messages.dart';
import 'package:test/test.dart';

import 'support/x305_harness.dart';

const String _file = 'x305_admin_quick_messages_test.dart';

final String _h1 = accountHashOf('x305-admin-one');
final String _h2 = accountHashOf('x305-admin-two');

File _quickFile(AdminRig rig) => File('${rig.adminDir.path}/quick.json');

Map<String, Object?> _quickDoc(AdminRig rig) =>
    jsonDecode(_quickFile(rig).readAsStringSync()) as Map<String, Object?>;

/// The audit lines whose key starts with [prefix].
List<Map<String, Object?>> _audit(AdminRig rig, String prefix) =>
    <Map<String, Object?>>[
      for (final String l in rig.dirState().auditLines)
        if ((jsonDecode(l) as Map<String, Object?>)['key'] is String &&
            ((jsonDecode(l) as Map<String, Object?>)['key']! as String)
                .startsWith(prefix))
          jsonDecode(l) as Map<String, Object?>,
    ];

void main() {
  final X305Rigs rigs = X305Rigs();
  tearDown(rigs.closeAll);

  const String routesName = 'adminRoutes is the 47.3 table then the 50.9 '
      'table, and no path names a game secret';
  test(routesName, () {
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
      reason: x305Repro(_file, routesName),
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
        expect(path.contains(word), isFalse, reason: '$method $path: $word');
      }
    }
  });

  const String pagesName = 'the new pages need a session, render with the '
      'write token, and the Arabic field is right to left';
  test(pagesName, () async {
    final AdminRig rig = await rigs.start(pagesName);
    for (final String path in <String>[
      '/admin/quick',
      '/admin/quick/new',
      '/admin/quick/edit?id=c_aaaaaaaa',
      '/admin/groups',
      '/admin/suggestions',
    ]) {
      expect((await rig.get(path)).status, 404,
          reason: '$path without a session. ${x305Repro(_file, pagesName)}');
    }
    final Admin admin = await Admin.signIn(rig);
    for (final String path in <String>[
      '/admin/quick',
      '/admin/quick/new',
      '/admin/groups',
      '/admin/suggestions',
    ]) {
      final Res page = await admin.get(path);
      expect(page.status, 200, reason: '$path: ${page.shown}');
      expect(page.contentType, startsWith('text/html'));
      expect(page.body, contains('name="t" value="${admin.token}"'),
          reason: '$path carries the write token');
      expect(page.body, contains('href="/admin/quick"'), reason: path);
      expect(page.body, contains('href="/admin/groups"'), reason: path);
      expect(page.body, contains('href="/admin/suggestions"'), reason: path);
    }
    final Res form = await admin.get('/admin/quick/new');
    expect(
      RegExp(r'<input[^>]*name="ar"[^>]*dir="rtl"').hasMatch(form.body) ||
          RegExp(r'<input[^>]*dir="rtl"[^>]*name="ar"').hasMatch(form.body),
      isTrue,
      reason: 'the Arabic field carries dir="rtl": ${form.shown}',
    );
    for (final String sound in quickSoundIds) {
      expect(form.body, contains('value="$sound"'), reason: sound);
    }
    expect((await admin.get('/admin/quick/edit?id=c_aaaaaaaa')).status, 400,
        reason: 'an unknown id is a bad request');
  });

  const String addName = 'adding a message writes quick.json, one audit '
      'line, the list shows it escaped, and a restart keeps it';
  test(addName, () async {
    final AdminRig rig = await rigs.start(addName);
    final Admin admin = await Admin.signIn(rig);
    expect(_quickFile(rig).existsSync(), isFalse);
    final String id = await admin.add(
      en: '  Good   <b>game</b> ',
      ar: 'لعبة حلوة',
      sound: 'qc_good_game',
    );
    expect(customEmotePattern.hasMatch(id), isTrue, reason: id);

    final Map<String, Object?> doc = _quickDoc(rig);
    expect(doc['v'], 1, reason: x305Repro(_file, addName));
    final Map<String, Object?> stored =
        (doc['messages']! as List<Object?>).single! as Map<String, Object?>;
    expect(stored['id'], id);
    expect(stored['en'], 'Good <b>game</b>', reason: 'trimmed and collapsed');
    expect(stored['ar'], 'لعبة حلوة');
    expect(stored['sound'], 'qc_good_game');
    expect(stored['enabled'], isTrue);
    expect(stored['audience'], 'all');
    expect(stored['created_ms'], rig.clock.now.millisecondsSinceEpoch);

    final List<Map<String, Object?>> lines = _audit(rig, 'quick:');
    expect(lines, hasLength(1));
    expect(lines.single['key'], 'quick:$id');
    expect(lines.single['before'], isNull);
    expect(lines.single['after'], stored);
    expect(lines.single['admin'], isA<String>());
    expect(lines.single['at'], isA<String>());

    final Res list = await admin.get('/admin/quick');
    expect(list.body, contains(id));
    expect(list.body, isNot(contains('<b>game</b>')), reason: 'escaped');
    expect(list.body, contains('&lt;b&gt;game&lt;/b&gt;'));
    expect(list.body, contains('لعبة حلوة'));

    final AdminRig again =
        await rigs.start('$addName (restart)', adminDir: rig.adminDir);
    expect(again.registry.quick.state.byId(id)?.toJson(), stored,
        reason: 'a new server on the same directory loads the catalog');
  });

  const String badName = 'a bad form is 400 and changes nothing';
  test(badName, () async {
    final AdminRig rig = await rigs.start(badName);
    final Admin admin = await Admin.signIn(rig);
    final DirState before = rig.dirState();
    final List<Map<String, String>> bad = <Map<String, String>>[
      <String, String>{'en': '', 'ar': 'نعم', 'audience': 'all'},
      <String, String>{'en': 'Yes', 'ar': '', 'audience': 'all'},
      <String, String>{'en': 'a' * 41, 'ar': 'نعم', 'audience': 'all'},
      <String, String>{'en': 'two\nlines', 'ar': 'نعم', 'audience': 'all'},
      <String, String>{'en': 'rlo\u202E', 'ar': 'نعم', 'audience': 'all'},
      <String, String>{'en': 'fuck you', 'ar': 'نعم', 'audience': 'all'},
      <String, String>{
        'en': 'Yes',
        'ar': 'نعم',
        'audience': 'all',
        'sound': 'fb_win',
      },
      <String, String>{'en': 'Yes', 'ar': 'نعم', 'audience': 'everyone'},
      <String, String>{'en': 'Yes', 'ar': 'نعم', 'audience': 'group:nobody'},
      <String, String>{
        'en': 'Yes',
        'ar': 'نعم',
        'audience': 'all',
        'enabled': 'maybe',
      },
      <String, String>{'en': 'Yes', 'ar': 'نعم', 'audience': 'all', 'x': '1'},
      <String, String>{'en': 'Yes', 'ar': 'نعم'},
      <String, String>{
        'en': 'Yes',
        'ar': 'نعم',
        'audience': 'all',
        'from': 'nope',
      },
    ];
    for (final Map<String, String> form in bad) {
      final Res res = await admin.post('/admin/quick/new', form);
      expect(res.status, 400,
          reason: '$form: ${res.shown}. ${x305Repro(_file, badName)}');
    }
    expect(
        (await admin.post('/admin/quick/edit', <String, String>{
          'id': 'c_aaaaaaaa',
          'en': 'Yes',
          'ar': 'نعم',
          'audience': 'all',
        }))
            .status,
        400,
        reason: 'editing an unknown id');
    expect(rig.dirState(), before);
    expect(_quickFile(rig).existsSync(), isFalse);
    expect(rig.registry.quick.state.messages, isEmpty);
  });

  const String gateName = 'a wrong token is 403, a stale session is sent to '
      'sign in, and neither changes anything';
  test(gateName, () async {
    final AdminRig rig = await rigs.start(gateName);
    final Admin admin = await Admin.signIn(rig);
    final DirState before = rig.dirState();
    final Map<String, String> form = <String, String>{
      'en': 'Yes',
      'ar': 'نعم',
      'audience': 'all',
    };
    for (final String path in <String>[
      '/admin/quick/new',
      '/admin/quick/builtins',
      '/admin/groups',
      '/admin/suggestions',
    ]) {
      final Res res = await rig.post(
        path,
        <String, String>{'t': 'wrong', ...form},
        session: admin.session,
      );
      expect(res.status, 403, reason: '$path: ${res.shown}');
      expect((await rig.post(path, <String, String>{'t': admin.token})).status,
          404,
          reason: '$path without a session');
    }
    rig.clock.advance(const Duration(minutes: 11));
    final Res stale = await admin.post('/admin/quick/new', form);
    expect(stale.status, 303, reason: x305Repro(_file, gateName));
    expect(stale.locationPath, '/admin/login');
    expect(rig.dirState(), before);
    expect(rig.registry.quick.state.messages, isEmpty);
  });

  const String editName = 'an edit audits before and after, keeps id and '
      'created, and an unchanged save writes nothing';
  test(editName, () async {
    final AdminRig rig = await rigs.start(editName);
    final Admin admin = await Admin.signIn(rig);
    final String id = await admin.add(en: 'Hi', ar: 'هلا', sound: 'qc_hi');
    final Map<String, Object?> first =
        rig.registry.quick.state.byId(id)!.toJson();
    final Res res = await admin.post('/admin/quick/edit', <String, String>{
      'id': id,
      'en': 'Hello',
      'ar': 'هلا',
      'audience': 'signed_in',
      'sound': '',
      'enabled': 'off',
    });
    expect(res.status, 303, reason: res.shown);
    expect(res.locationPath, '/admin/quick');
    final QuickMessage m = rig.registry.quick.state.byId(id)!;
    expect(m.en, 'Hello');
    expect(m.sound, isNull);
    expect(m.enabled, isFalse);
    expect(m.audience, const AudienceSignedIn());
    expect(m.createdMs, first['created_ms']);
    final List<Map<String, Object?>> lines = _audit(rig, 'quick:');
    expect(lines, hasLength(2), reason: x305Repro(_file, editName));
    expect(lines.last['before'], first);
    expect(lines.last['after'], m.toJson());

    // The edit page shows the stored values.
    final Res page = await admin.get('/admin/quick/edit?id=$id');
    expect(page.status, 200);
    expect(page.body, contains('value="$id"'));
    expect(page.body, contains('Hello'));

    final DirState before = rig.dirState();
    final Res same = await admin.post('/admin/quick/edit', <String, String>{
      'id': id,
      'en': 'Hello',
      'ar': 'هلا',
      'audience': 'signed_in',
    });
    expect(same.status, 303, reason: 'enabled left out keeps the old value');
    expect(rig.dirState(), before, reason: 'no change, no line');
  });

  const String capName = 'at most 40 enabled lines; a disabled one may '
      'still be added';
  test(capName, () async {
    final AdminRig rig = await rigs.start(capName);
    final Admin admin = await Admin.signIn(rig);
    for (int i = 0; i < quickMaxEnabled; i++) {
      await admin.add(en: 'Line $i', ar: 'سطر $i');
    }
    final Res over = await admin.post('/admin/quick/new', <String, String>{
      'en': 'One more',
      'ar': 'واحد كمان',
      'audience': 'all',
    });
    expect(over.status, 400,
        reason: '${over.shown}. '
            '${x305Repro(_file, capName)}');
    await admin.add(en: 'Off line', ar: 'مطفأ', enabled: 'off');
    expect(rig.registry.quick.state.messages, hasLength(quickMaxEnabled + 1));
    expect(rig.registry.quick.state.enabledCount, quickMaxEnabled);
  });

  const String builtinName = 'built-in switches audit each change, ignore '
      'a no-op and refuse a bad value or an unknown id';
  test(builtinName, () async {
    final AdminRig rig = await rigs.start(builtinName);
    final Admin admin = await Admin.signIn(rig);
    final Res off = await admin.post(
        '/admin/quick/builtins', <String, String>{'hi': 'off', 'nice': 'on'});
    expect(off.status, 303, reason: off.shown);
    expect(rig.registry.quick.state.builtinsOff, <String>{'hi'});
    List<Map<String, Object?>> lines = _audit(rig, 'quick_builtin:');
    expect(lines, hasLength(1), reason: 'nice was already on');
    expect(lines.single['key'], 'quick_builtin:hi');
    expect(lines.single['before'], 'on');
    expect(lines.single['after'], 'off');
    expect(_quickDoc(rig)['builtins_off'], <String>['hi']);

    final DirState before = rig.dirState();
    expect(
        (await admin
                .post('/admin/quick/builtins', <String, String>{'hi': 'off'}))
            .status,
        303);
    expect(rig.dirState(), before, reason: 'a no-op writes nothing');
    for (final Map<String, String> bad in <Map<String, String>>[
      <String, String>{'hi': 'maybe'},
      <String, String>{'c_aaaaaaaa': 'off'},
      <String, String>{},
    ]) {
      expect((await admin.post('/admin/quick/builtins', bad)).status, 400,
          reason: '$bad. ${x305Repro(_file, builtinName)}');
    }
    expect(rig.dirState(), before);

    await admin.post('/admin/quick/builtins', <String, String>{'hi': 'on'});
    expect(rig.registry.quick.state.builtinsOff, isEmpty);
    lines = _audit(rig, 'quick_builtin:');
    expect(lines.last['before'], 'off');
    expect(lines.last['after'], 'on');
  });

  const String groupName = 'groups: saved with hash prefixes in the audit, '
      'bad members refused, a used group cannot be dropped';
  test(groupName, () async {
    final AdminRig rig = await rigs.start(groupName);
    final Admin admin = await Admin.signIn(rig);
    await admin.group('vip', <String>[_h1]);
    expect(rig.registry.quick.state.groups['vip'], <String>{_h1});
    List<Map<String, Object?>> lines = _audit(rig, 'group:');
    expect(lines.single['key'], 'group:vip');
    expect(lines.single['before'], isNull);
    expect(lines.single['after'], <String, Object?>{
      'count': 1,
      'added': <String>[_h1.substring(0, 12)],
      'removed': <String>[],
    });
    expect(rig.dirState().auditText, isNot(contains(_h1)),
        reason: 'the audit holds 12-hex prefixes, never a whole hash. '
            '${x305Repro(_file, groupName)}');

    await admin.group('vip', <String>[_h2]);
    lines = _audit(rig, 'group:');
    expect(lines.last['before'], <String, Object?>{'count': 1});
    expect((lines.last['after']! as Map<String, Object?>)['removed'],
        <String>[_h1.substring(0, 12)]);

    final DirState before = rig.dirState();
    for (final Map<String, String> bad in <Map<String, String>>[
      <String, String>{'name': 'VIP', 'members': ''},
      <String, String>{'name': 'vip', 'members': 'not-a-hash'},
      <String, String>{'name': 'vip', 'members': _h1.toUpperCase()},
      <String, String>{'name': 'vip'},
      <String, String>{'name': 'nobody', 'drop': 'yes'},
      <String, String>{'name': 'vip', 'drop': 'no'},
    ]) {
      expect((await admin.post('/admin/groups', bad)).status, 400,
          reason: '$bad');
    }
    expect(rig.dirState(), before);

    final String id =
        await admin.add(en: 'VIP', ar: 'مميز', audience: 'group:vip');
    final Res used = await admin
        .post('/admin/groups', <String, String>{'name': 'vip', 'drop': 'yes'});
    expect(used.status, 400, reason: 'used by $id');
    expect(used.body, contains(id));
    final Res groupsPage = await admin.get('/admin/groups');
    expect(groupsPage.body, contains(id), reason: 'the page shows who uses it');

    await admin.post('/admin/quick/edit', <String, String>{
      'id': id,
      'en': 'VIP',
      'ar': 'مميز',
      'audience': 'all',
    });
    final Res dropped = await admin
        .post('/admin/groups', <String, String>{'name': 'vip', 'drop': 'yes'});
    expect(dropped.status, 303, reason: dropped.shown);
    expect(rig.registry.quick.state.groups, isEmpty);
    expect(_audit(rig, 'group:').last['after'], isNull);
  });

  const String setAsideName = 'a broken quick.json is set aside at start and '
      'the catalog starts empty';
  test(setAsideName, () async {
    final AdminRig first = await rigs.start(setAsideName);
    _quickFile(first).writeAsStringSync('{"v":1,"messages":[{"id":"x"}]}');
    final AdminRig rig =
        await rigs.start('$setAsideName (start)', adminDir: first.adminDir);
    expect(rig.registry.quick.state.messages, isEmpty,
        reason: x305Repro(_file, setAsideName));
    expect(_quickFile(rig).existsSync(), isFalse);
    expect(
      rig.adminDir
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .where((String n) => n.startsWith('quick.json.bad-')),
      hasLength(1),
    );
    // The panel still works and writes a fresh file.
    final Admin admin = await Admin.signIn(rig);
    await admin.add(en: 'Fresh', ar: 'جديد');
    expect((_quickDoc(rig)['messages']! as List<Object?>), hasLength(1));
  });
}
