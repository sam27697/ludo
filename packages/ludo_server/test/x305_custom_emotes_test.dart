// Order X305, section 50.2 to 50.6: the custom quick message catalog on the
// game socket. Catalog validation, audience filtering, admission of custom
// ids, the push on change, and what an old client (one that never asks for
// the catalog) sees.

import 'package:ludo_server/src/emote.dart' show emoteIds;
import 'package:ludo_server/src/quick_messages.dart';
import 'package:test/test.dart';

import 'support/x305_harness.dart';

const String _file = 'x305_custom_emotes_test.dart';

final String _h1 = accountHashOf('x305-player-one');
final String _h2 = accountHashOf('x305-player-two');

QuickMessage _m(
  String id, {
  QuickAudience audience = const AudienceAll(),
  bool enabled = true,
}) =>
    QuickMessage(
      id: id,
      en: 'Hello $id',
      ar: 'مرحبا',
      sound: null,
      enabled: enabled,
      audience: audience,
      createdMs: 1,
    );

void main() {
  final X305Rigs rigs = X305Rigs();
  tearDown(rigs.closeAll);

  group('catalog validation (50.2, 50.3, 50.7 item 1)', () {
    test('text rule: trim, collapse, 1 to 40 code points, bans, filter', () {
      expect(checkedQuickText('  Well   played  '), 'Well played');
      expect(checkedQuickText('a' * 40), 'a' * 40);
      expect(checkedQuickText('a' * 41), isNull);
      expect(checkedQuickText('😀' * 40), '😀' * 40,
          reason: 'an emoji is one code point');
      expect(checkedQuickText(''), isNull);
      expect(checkedQuickText('   '), isNull);
      expect(checkedQuickText('line\nbreak'), isNull);
      expect(checkedQuickText('rlo\u202Etext'), isNull);
      expect(checkedQuickText('zw\u200Bsp'), isNull);
      expect(checkedQuickText('fuck you'), isNull,
          reason: 'the chat filter of section 42 rule 6 applies');
      expect(checkedQuickText('يلا نلعب'), 'يلا نلعب');
      expect(checkedQuickText(7), isNull);
    });

    test('audience shapes', () {
      expect(QuickAudience.parse('all'), const AudienceAll());
      expect(QuickAudience.parse('signed_in'), const AudienceSignedIn());
      expect(QuickAudience.parse('group:vip_1'), const AudienceGroup('vip_1'));
      for (final Object? bad in <Object?>[
        'group:',
        'group:VIP',
        'group:${'a' * 33}',
        'everyone',
        null,
        3,
      ]) {
        expect(QuickAudience.parse(bad), isNull, reason: '$bad');
      }
    });

    test('ids never meet a built-in id and the sound list is the qc clips', () {
      for (final String id in emoteIds) {
        expect(customEmotePattern.hasMatch(id), isFalse);
      }
      expect(quickSoundIds, hasLength(17));
      expect(quickSoundIds.every((String s) => s.startsWith('qc_')), isTrue);
      expect(builtinEmoteOrder.toSet(), emoteIds);
    });

    test('a stored catalog round-trips and a broken one is refused', () {
      final QuickState state = QuickState(
        messages: <QuickMessage>[
          _m('c_aaaaaaaa'),
          _m('c_bbbbbbbb', audience: const AudienceGroup('vip')),
        ],
        groups: <String, Set<String>>{
          'vip': <String>{_h1}
        },
        builtinsOff: <String>{'oops'},
      );
      final QuickState back = QuickState.fromJson(state.toJson());
      expect(back.toJson(), state.toJson());

      Map<String, Object?> doc() => Map<String, Object?>.of(state.toJson());
      final List<Map<String, Object?>> broken = <Map<String, Object?>>[
        doc()..['v'] = 2,
        doc()..['extra'] = 1,
        doc()..['builtins_off'] = <String>['nope'],
        doc()
          ..['groups'] = <String, Object?>{
            'vip': <String>['xyz']
          },
        // A message naming a group that does not exist.
        doc()..['groups'] = <String, Object?>{},
        doc()
          ..['messages'] = <Object?>[
            _m('c_aaaaaaaa').toJson(),
            _m('c_aaaaaaaa').toJson(),
          ],
        doc()
          ..['messages'] = <Object?>[
            for (int i = 0; i < 41; i++)
              _m('c_${i.toString().padLeft(8, '0')}').toJson(),
          ],
        doc()
          ..['messages'] = <Object?>[
            <String, Object?>{..._m('c_aaaaaaaa').toJson(), 'sound': 'fb_win'},
          ],
        doc()
          ..['messages'] = <Object?>[
            <String, Object?>{..._m('c_aaaaaaaa').toJson(), 'id': 'hi'},
          ],
      ];
      for (final Map<String, Object?> b in broken) {
        expect(() => QuickState.fromJson(b), throwsFormatException,
            reason: '$b');
      }
    });
  });

  group('audience filtering (50.2 item 5, 50.4 item 2)', () {
    test('viewFor and sendable', () {
      final QuickState state = QuickState(
        messages: <QuickMessage>[
          _m('c_all00000'),
          _m('c_sign0000', audience: const AudienceSignedIn()),
          _m('c_grp00000', audience: const AudienceGroup('vip')),
          _m('c_off00000', enabled: false),
        ],
        groups: <String, Set<String>>{
          'vip': <String>{_h1}
        },
        builtinsOff: <String>{'whose_are_you', 'hi'},
      );
      List<String> ids(String? h) => <String>[
            for (final Object? m in state.viewFor(h)['messages']! as List)
              (m! as Map<String, Object?>)['id']! as String,
          ];
      expect(ids(null), <String>['c_all00000']);
      expect(ids(_h2), <String>['c_all00000', 'c_sign0000']);
      expect(ids(_h1), <String>['c_all00000', 'c_sign0000', 'c_grp00000']);
      expect(state.viewFor(null)['off'], <String>['hi', 'whose_are_you'],
          reason: 'off is in the sheet order');
      expect(state.viewFor(null)['v'], 1);
      expect(state.sendable('c_grp00000', _h2), isNull);
      expect(state.sendable('c_grp00000', _h1), isNotNull);
      expect(state.sendable('c_off00000', _h1), isNull);
      expect(state.sendable('c_nope0000', _h1), isNull);
      expect(
        (state.viewFor(null)['messages']! as List).single,
        <String, Object?>{
          'id': 'c_all00000',
          'en': 'Hello c_all00000',
          'ar': 'مرحبا',
          'sound': null,
        },
        reason: 'the view never carries the audience',
      );
    });

    const String wireName = 'each seat is answered the view of its own '
        'audience: guest, signed in, group member';
    test(wireName, () async {
      final AdminRig rig = await rigs.start(wireName);
      final Admin admin = await Admin.signIn(rig);
      await admin.group('vip', <String>[_h1]);
      final String all = await admin.add(en: 'For all', ar: 'للجميع');
      final String signed = await admin.add(
          en: 'Signed', ar: 'مسجل', audience: 'signed_in', sound: 'qc_hi');
      final String vip =
          await admin.add(en: 'VIP', ar: 'مميز', audience: 'group:vip');
      await admin.add(en: 'Off', ar: 'مطفأ', enabled: 'off');

      final Seated guest = await createSeated(rig);
      final Seated two = await createSeated(rig,
          accountKey: await accountKeyFor(rig, 'x305-player-two'));
      final Seated one = await createSeated(rig,
          accountKey: await accountKeyFor(rig, 'x305-player-one'));
      final AdminWire unseated = await rig.openWire();

      expect(viewIds(await askCatalog(guest.wire)), <String>[all],
          reason: x305Repro(_file, wireName));
      expect(viewIds(await askCatalog(two.wire)), <String>[all, signed]);
      expect(viewIds(await askCatalog(one.wire)), <String>[all, signed, vip]);
      expect(viewIds(await askCatalog(unseated)), <String>[all],
          reason: 'a socket with no seat is a guest');
      final Map<String, Object?> f = await askCatalog(two.wire);
      expect(f['t'], 'quick_catalog');
      expect(d(f).keys.toSet(), <String>{'v', 'messages', 'off'});
      expect((d(f)['messages']! as List<Object?>)[1], <String, Object?>{
        'id': signed,
        'en': 'Signed',
        'ar': 'مسجل',
        'sound': 'qc_hi',
      });
      expect(f.containsKey('seq'), isFalse);
      expect(d(f).containsKey('seq'), isFalse);
    });

    const String badName = 'quick_catalog with any key in d is BAD_FIELD';
    test(badName, () async {
      final AdminRig rig = await rigs.start(badName);
      final AdminWire w = await rig.openWire();
      final String id = w.send('quick_catalog', <String, Object?>{'x': 1});
      expect(errorCode(await w.answerTo(id)), 'BAD_FIELD');
    });
  });

  group('admission of custom ids (50.6)', () {
    const String name = 'a custom line goes to both seats with its words, '
        'a built-in line is pushed exactly as before';
    test(name, () async {
      final AdminRig rig = await rigs.start(name);
      final Admin admin = await Admin.signIn(rig);
      final String id =
          await admin.add(en: 'Nice dice', ar: 'زهر حلو', sound: 'qc_lucky');
      final Seated host = await createSeated(rig);
      final Seated guest = await joinSeated(rig, host.code);
      await host.wire.sync();

      final Map<String, Object?> mine = await emote(guest.wire, id);
      expect(mine['t'], 'emote', reason: x305Repro(_file, name));
      final Map<String, Object?> want = <String, Object?>{
        'seat': 2,
        'emote': id,
        'custom': <String, Object?>{
          'en': 'Nice dice',
          'ar': 'زهر حلو',
          'sound': 'qc_lucky',
        },
      };
      expect(d(mine), want);
      final Map<String, Object?> theirs = await host.wire.untilType('emote');
      expect(d(theirs), want);
      expect(theirs.containsKey('re'), isFalse);

      rig.clock.advance(const Duration(seconds: 5));
      final Map<String, Object?> builtin = await emote(guest.wire, 'hi');
      expect(d(builtin), <String, Object?>{'seat': 2, 'emote': 'hi'});
    });

    const String refuseName = 'unknown, disabled, out of audience and '
        'switched-off lines are EMOTE_UNAVAILABLE; a malformed id is '
        'BAD_FIELD; none of them counts for the cadence';
    test(refuseName, () async {
      final AdminRig rig = await rigs.start(refuseName);
      final Admin admin = await Admin.signIn(rig);
      await admin.group('vip', <String>[_h1]);
      final String off = await admin.add(en: 'Off', ar: 'مطفأ', enabled: 'off');
      final String vip =
          await admin.add(en: 'VIP', ar: 'مميز', audience: 'group:vip');
      final String signed =
          await admin.add(en: 'Signed', ar: 'مسجل', audience: 'signed_in');
      final Res sw = await admin
          .post('/admin/quick/builtins', <String, String>{'oops': 'off'});
      expect(sw.status, 303);

      final Seated guest = await createSeated(rig);
      final Seated two = await joinSeated(rig, guest.code,
          accountKey: await accountKeyFor(rig, 'x305-player-two'));

      for (final String bad in <String>[
        'c_zzzzzzzz',
        off,
        vip,
        signed,
        'oops',
      ]) {
        expect(errorCode(await emote(guest.wire, bad)), 'EMOTE_UNAVAILABLE',
            reason: '$bad from a guest. ${x305Repro(_file, refuseName)}');
      }
      expect(errorCode(await emote(two.wire, vip)), 'EMOTE_UNAVAILABLE',
          reason: 'a signed-in seat outside the group');
      for (final String bad in <String>[
        'c_ABCDEFGH',
        'c_short',
        'x_aaaaaaaa'
      ]) {
        expect(errorCode(await emote(guest.wire, bad)), 'BAD_FIELD',
            reason: bad);
      }
      // None of those counted: an admitted line now, then the next one is
      // held by the 3 s gap as usual.
      expect((await emote(two.wire, signed))['t'], 'emote');
      expect((await emote(guest.wire, 'hi'))['t'], 'emote');
      expect(errorCode(await emote(guest.wire, 'nice')), 'RATE_LIMITED',
          reason: 'one cadence budget for built-in and custom lines');
      rig.clock.advance(const Duration(seconds: 3));
      final String all = await admin.add(en: 'All', ar: 'الكل');
      rig.clock.advance(const Duration(seconds: 3));
      expect((await emote(guest.wire, all))['t'], 'emote');
      expect(errorCode(await emote(guest.wire, all)), 'RATE_LIMITED');
    });

    const String memberName = 'a group member may send the group line and the '
        'guest beside them receives its words';
    test(memberName, () async {
      final AdminRig rig = await rigs.start(memberName);
      final Admin admin = await Admin.signIn(rig);
      await admin.group('vip', <String>[_h1]);
      final String vip =
          await admin.add(en: 'VIP', ar: 'مميز', audience: 'group:vip');
      final Seated one = await createSeated(rig,
          accountKey: await accountKeyFor(rig, 'x305-player-one'));
      final Seated guest = await joinSeated(rig, one.code);
      await one.wire.sync();
      expect((await emote(one.wire, vip))['t'], 'emote',
          reason: x305Repro(_file, memberName));
      final Map<String, Object?> got = await guest.wire.untilType('emote');
      expect((d(got)['custom']! as Map<String, Object?>)['en'], 'VIP');
    });

    const String noLogName =
        'a custom line is not in game_log and moves no seq';
    test(noLogName, () async {
      final AdminRig rig = await rigs.start(noLogName);
      final Admin admin = await Admin.signIn(rig);
      final String id = await admin.add(en: 'Hey', ar: 'هلا');
      final Seated host = await createSeated(rig);
      final int seq = rig.registry.lookup(host.code)!.seq;
      expect((await emote(host.wire, id))['t'], 'emote');
      expect(rig.registry.lookup(host.code)!.seq, seq);
      expect(
        rig.registry
            .lookup(host.code)!
            .gameLog
            .any((Map<String, Object?> f) => f['t'] == 'emote'),
        isFalse,
      );
    });
  });

  group('pushes (50.4 item 4)', () {
    const String name = 'a subscribed socket is pushed each change of its '
        'view; an unchanged view is not pushed';
    test(name, () async {
      final AdminRig rig = await rigs.start(name);
      final Admin admin = await Admin.signIn(rig);
      final Seated guest = await createSeated(rig);
      final Seated signedIn = await joinSeated(rig, guest.code,
          accountKey: await accountKeyFor(rig, 'x305-player-two'));
      final Map<String, Object?> first = await askCatalog(guest.wire);
      expect(viewIds(first), isEmpty);
      expect(d(first)['off'], isEmpty);
      await askCatalog(signedIn.wire);
      await guest.wire.sync();
      await signedIn.wire.sync();

      final String all = await admin.add(en: 'All', ar: 'الكل');
      List<Map<String, Object?>> pushed = (await guest.wire.sync())
          .where((Map<String, Object?> f) => f['t'] == 'quick_catalog')
          .toList();
      expect(pushed, hasLength(1), reason: x305Repro(_file, name));
      expect(viewIds(pushed.single), <String>[all]);
      expect(pushed.single.containsKey('re'), isFalse);
      await signedIn.wire.sync();

      // A signed_in line changes the signed-in view only.
      final String signed =
          await admin.add(en: 'Signed', ar: 'مسجل', audience: 'signed_in');
      expect(
        (await guest.wire.sync())
            .where((Map<String, Object?> f) => f['t'] == 'quick_catalog'),
        isEmpty,
        reason: 'the guest view did not change, so nothing is pushed',
      );
      pushed = (await signedIn.wire.sync())
          .where((Map<String, Object?> f) => f['t'] == 'quick_catalog')
          .toList();
      expect(viewIds(pushed.single), <String>[all, signed]);

      // A built-in switch reaches everyone.
      await admin.post('/admin/quick/builtins', <String, String>{'hi': 'off'});
      for (final Seated s in <Seated>[guest, signedIn]) {
        final List<Map<String, Object?>> got = (await s.wire.sync())
            .where((Map<String, Object?> f) => f['t'] == 'quick_catalog')
            .toList();
        expect(d(got.single)['off'], <String>['hi']);
      }

      // Disabling a line takes it out.
      await admin.post('/admin/quick/edit', <String, String>{
        'id': all,
        'en': 'All',
        'ar': 'الكل',
        'audience': 'all',
        'enabled': 'off',
      });
      pushed = (await guest.wire.sync())
          .where((Map<String, Object?> f) => f['t'] == 'quick_catalog')
          .toList();
      expect(viewIds(pushed.single), isEmpty);
    });

    const String seatName = 'a subscribed socket that is seated with an '
        'account is pushed the view of its new seat';
    test(seatName, () async {
      final AdminRig rig = await rigs.start(seatName);
      final Admin admin = await Admin.signIn(rig);
      final String signed =
          await admin.add(en: 'Signed', ar: 'مسجل', audience: 'signed_in');
      final AdminWire w = await rig.openWire();
      expect(viewIds(await askCatalog(w)), isEmpty);
      final String key = await accountKeyFor(rig, 'x305-player-one');
      w.send('create_room', <String, Object?>{
        'name': 'Later',
        'players': 2,
        'install': 'inst-x305-later-0123456789',
        'account_key': key,
      });
      final List<String> order = <String>[];
      Map<String, Object?>? catalog;
      for (final Map<String, Object?> f in await w.sync()) {
        order.add('${f['t']}');
        if (f['t'] == 'quick_catalog') {
          catalog = f;
        }
      }
      expect(order.indexOf('quick_catalog'), greaterThan(order.indexOf('room')),
          reason: 'pushed right after the room that seats it. $order. '
              '${x305Repro(_file, seatName)}');
      expect(viewIds(catalog!), <String>[signed]);
    });
  });

  group('old clients (50.4 item 3, 50.6 item 5)', () {
    const String name = 'a socket that never asks gets no quick_catalog frame '
        'through seating and admin writes, and built-in emotes are unchanged';
    test(name, () async {
      final AdminRig rig = await rigs.start(name);
      final Admin admin = await Admin.signIn(rig);
      final Seated host = await createSeated(rig);
      final Seated guest = await joinSeated(rig, host.code);
      final String id = await admin.add(en: 'New', ar: 'جديد');
      await admin
          .post('/admin/quick/builtins', <String, String>{'nice': 'off'});
      final List<Map<String, Object?>> seen = <Map<String, Object?>>[
        ...await host.wire.sync(),
        ...await guest.wire.sync(),
      ];
      expect(seen.where((Map<String, Object?> f) => f['t'] == 'quick_catalog'),
          isEmpty,
          reason: x305Repro(_file, name));
      final Map<String, Object?> hi = await emote(host.wire, 'hi');
      expect(d(hi).keys.toSet(), <String>{'seat', 'emote'});
      // The old client receives a custom line it does not know: it has the
      // id it ignores (section 41 item 3) and a key it never reads.
      rig.clock.advance(const Duration(seconds: 3));
      expect((await emote(guest.wire, id))['t'], 'emote');
      final Map<String, Object?> got = await host.wire.untilType('emote');
      expect(d(got)['emote'], id);
    });

    const String offName = 'with the panel off the catalog is empty, every '
        'built-in is admitted, and a custom id is EMOTE_UNAVAILABLE';
    test(offName, () async {
      final AdminRig rig = await rigs.start(offName, admin: false);
      final Seated host = await createSeated(rig);
      expect(viewIds(await askCatalog(host.wire)), isEmpty);
      for (final String id in builtinEmoteOrder) {
        rig.clock.advance(const Duration(seconds: 7));
        expect((await emote(host.wire, id))['t'], 'emote', reason: id);
      }
      rig.clock.advance(const Duration(seconds: 7));
      expect(
          errorCode(await emote(host.wire, 'c_aaaaaaaa')), 'EMOTE_UNAVAILABLE');
    });
  });
}
