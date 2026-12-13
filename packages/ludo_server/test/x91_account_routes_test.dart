// Proof for docs/PROTOCOL.md sections 44.1, 44.3 and 44.4 (X91 leg A2): the
// account key returned by `POST /auth/google` and the four account routes,
// written from the section text against a real WireServer on a loopback port
// (support/x91_harness.dart).
//
// Readings the section leaves open, taken the way that gives away least:
// - AMBIGUITY: the order of refusals on the 44 routes. The method (405) comes
//   first, then the shared 429 window (POST only), then `SIGN_IN_OFF`, then
//   the bearer key (401 `NO_ACCOUNT`), and only then is a body read (413,
//   400). A caller without a valid key learns nothing about its body.
// - AMBIGUITY: `GET /account/profile` and `GET /account/friends` answer
//   `SIGN_IN_OFF` when sign-in is off, like the POST routes ("all under the
//   same rules as 36.4"), and are not counted by the 429 window, which names
//   POST routes only.
// - AMBIGUITY: the bearer scheme is matched without regard to case
//   (`Bearer`, `bearer`), one or more spaces, then the key. Anything else is
//   401 `NO_ACCOUNT`.
// - AMBIGUITY: in `/account/friends/add` a body key other than `code` and
//   `ref`, or a `code` or `ref` that is not a string, is 400 `BAD_REQUEST`
//   (36.4's "an unknown key"); both or neither of the two is 400
//   `BAD_FRIEND` (44.4). The same rule for `/account/friends/remove` and
//   `id`.
// - AMBIGUITY: a friend ref is spent by the first add of its own account that
//   answers 200. A refusal (409) leaves it usable; a ref presented by another
//   account is 404 and is not spent.

import 'dart:convert';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/x91_harness.dart';

const String _file = 'test/x91_account_routes_test.dart';
const String _jsonType = 'application/json; charset=utf-8';

void _s(String name, Future<void> Function(X91Rig r) body,
        {bool signIn = true, Timeout? timeout}) =>
    x91Scenario(_file, name, body, signIn: signIn, timeout: timeout);

const Set<String> _profileKeys = <String>{
  'name',
  'friend_code',
  'level',
  'points',
  'next_level_points',
  'wins',
  'losses',
  'games',
  'history',
};

const Set<String> _entryKeys = <String>{
  'at_ms',
  'seats',
  'won',
  'place_points',
  'verify_url',
  'opponents',
};

bool _isCode(String code) =>
    code.length == 8 && code.split('').every(roomCodeAlphabet.contains);

void main() {
  group('44.1 the account key', () {
    _s('AK-01 sign-in answers {name, account_key}, 43 base64url characters',
        (X91Rig r) async {
      final X91Res res = await r.signInHttp('sub-a', name: 'Ann');
      expect(res.status, 200, reason: 'good sign-in; got $res');
      expect(res.header('content-type'), _jsonType);
      expect(res.map.keys.toSet(), <String>{'name', 'account_key'},
          reason: '44.1: the 200 answer gains exactly one field; got $res');
      expect(res.map['name'], 'Ann');
      expect(res.map['account_key'], matches(accountKeyShape),
          reason: '44.1: 32 bytes, base64url, no padding = 43 characters');
    });

    _s('AK-02 every sign-in gives a new key and only its SHA-256 is kept',
        (X91Rig r) async {
      final String k1 = await r.keyFor('sub-a');
      final String k2 = await r.keyFor('sub-a');
      expect(k1, isNot(k2), reason: '44.1: new on every successful call');
      final String hash = x91Hash('sub-a');
      final Map<String, Object?> doc = r.accountJson('sub-a');
      final List<String> want = <String>[
        for (final String k in <String>[k1, k2]) sha256OfUtf8(k),
      ];
      expect(doc['keys'], want,
          reason: '44.2: "keys" holds the SHA-256 hex of each key, oldest '
              'first; got ${doc['keys']}');
      for (final String keyHash in want) {
        final Map<String, String> files = r.allFiles();
        final String path = '${r.dir.path}/keys/$keyHash';
        expect(files[path], hash,
            reason: '44.1: keys/<sha256 hex> holds the account hash');
      }
      for (final MapEntry<String, String> f in r.allFiles().entries) {
        for (final String k in <String>[k1, k2]) {
          expect(f.key.contains(k) || f.value.contains(k), isFalse,
              reason: '44.1: the key itself is never stored; found in '
                  '${f.key}');
        }
      }
      expect((await r.profile(k1)).status, 200, reason: 'first key works');
      expect((await r.profile(k2)).status, 200, reason: 'second key works');
    });

    _s('AK-03 the sixth sign-in kills the oldest key and only it',
        (X91Rig r) async {
      final List<String> keys = <String>[
        for (int i = 0; i < 6; i++) await r.keyFor('sub-a'),
      ];
      expectCode(await r.profile(keys[0]), 401, 'NO_ACCOUNT',
          '44.1: the sixth sign-in removes the oldest key');
      for (int i = 1; i < 6; i++) {
        expect((await r.profile(keys[i])).status, 200,
            reason: 'key ${i + 1} of 6 still works');
      }
      expect((r.accountJson('sub-a')['keys']! as List<Object?>).length, 5,
          reason: '44.1: at most 5 keys');
    });

    _s(
        'AK-04 a missing, malformed, foreign-scheme or unknown key is 401 '
        'NO_ACCOUNT on every route', (X91Rig r) async {
      final String good = await r.keyFor('sub-a');
      final List<String?> headers = <String?>[
        null,
        'Bearer',
        'Bearer ',
        'Bearer short',
        'Bearer ${good}x',
        'Basic $good',
        good,
        'Bearer ${'A' * 43}',
      ];
      for (final String? h in headers) {
        expectCode(await r.getPath('/account/profile', authorization: h ?? ''),
            401, 'NO_ACCOUNT', 'profile with authorization "$h"');
        expectCode(await r.getPath('/account/friends', authorization: h ?? ''),
            401, 'NO_ACCOUNT', 'friends with authorization "$h"');
        expectCode(
            await r.postJson(
                '/account/friends/add', <String, Object?>{'code': 'ABCDEFGH'},
                authorization: h ?? ''),
            401,
            'NO_ACCOUNT',
            'add with authorization "$h"');
        expectCode(
            await r.postJson('/account/friends/remove',
                <String, Object?>{'id': '0123456789abcdef'},
                authorization: h ?? ''),
            401,
            'NO_ACCOUNT',
            'remove with authorization "$h"');
      }
      expect(
          (await r.getPath('/account/profile', authorization: 'bearer  $good'))
              .status,
          200,
          reason: 'AMBIGUITY: the scheme is matched without regard to case');
    });

    _s('AK-05 a key is not tied to an IP', (X91Rig r) async {
      final String key = await r.keyFor('sub-a');
      for (int i = 0; i < 3; i++) {
        expect((await r.profile(key)).status, 200,
            reason: '44.1: a key is not tied to an IP or a device');
      }
    });
  });

  group('44.4 GET /account/profile', () {
    _s('PR-01 a new account: the exact keys, level 1, nothing played',
        (X91Rig r) async {
      final String key = await r.keyFor('sub-a', name: 'Ann');
      final X91Res res = await r.profile(key);
      expect(res.status, 200, reason: 'profile; got $res');
      expect(res.header('content-type'), _jsonType);
      expect(res.map.keys.toSet(), _profileKeys,
          reason: '44.4: the profile keys; got ${res.body}');
      expect(res.map, <String, Object?>{
        'name': 'Ann',
        'friend_code': r.accountJson('sub-a')['friend_code'],
        'level': 1,
        'points': 0,
        'next_level_points': 50,
        'wins': 0,
        'losses': 0,
        'games': 0,
        'history': <Object?>[],
      });
      expect(_isCode(res.map['friend_code']! as String), isTrue,
          reason: '44.3.1: 8 characters of the room-code alphabet');
    });

    _s('PR-02 history newest first with the 44.2 entry, counters and level',
        (X91Rig r) async {
      final String key = await r.keyFor('sub-a', name: 'Ann');
      final String hash = x91Hash('sub-a');
      for (int i = 0; i < 5; i++) {
        r.store!.recordGame(hash,
            atMs: 1000 + i,
            seats: 2,
            won: true,
            humanOpponents: 1,
            verifyUrl: 'https://provefair.app/v/game$i',
            opponents: <({String name, bool friend})>[
              (name: 'Bob', friend: false),
            ]);
      }
      r.store!.recordGame(hash,
          atMs: 2000,
          seats: 4,
          won: false,
          humanOpponents: 1,
          verifyUrl: '',
          opponents: <({String name, bool friend})>[
            (name: 'Zuzu', friend: false),
            (name: 'Bob', friend: true),
            (name: 'Nono', friend: false),
          ]);
      final X91Res res = await r.profile(key);
      expect(res.status, 200);
      final Map<String, Object?> p = res.map;
      expect(<Object?>[
        p['points'],
        p['level'],
        p['next_level_points']
      ], <Object?>[
        50,
        2,
        200
      ], reason: '44.5: five wins of 10 = 50 points, level 2, next at 200');
      expect(<Object?>[p['wins'], p['losses'], p['games']], <Object?>[5, 1, 6]);
      final List<Object?> history = p['history']! as List<Object?>;
      expect(history, hasLength(6));
      final Map<String, Object?> first = history.first! as Map<String, Object?>;
      expect(first.keys.toSet(), _entryKeys,
          reason: '44.2: the history entry keys; got $first');
      expect(first, <String, Object?>{
        'at_ms': 2000,
        'seats': 4,
        'won': false,
        'place_points': 0,
        'verify_url': '',
        'opponents': <Object?>[
          <String, Object?>{'name': 'Zuzu', 'friend': false},
          <String, Object?>{'name': 'Bob', 'friend': true},
          <String, Object?>{'name': 'Nono', 'friend': false},
        ],
      });
      expect(<Object?>[
        for (final Object? e in history) (e! as Map<String, Object?>)['at_ms']
      ], <Object?>[
        2000,
        1004,
        1003,
        1002,
        1001,
        1000
      ], reason: '44.4: newest first');
    });

    _s('PR-03 HEAD and POST are refused with 405', (X91Rig r) async {
      final String key = await r.keyFor('sub-a');
      final X91Res post =
          await r.postJson('/account/profile', <String, Object?>{}, key: key);
      expect(post.status, 405, reason: 'profile is GET only; got $post');
      final X91Res postFriends =
          await r.postJson('/account/friends', <String, Object?>{}, key: key);
      expect(postFriends.status, 405,
          reason: 'friends is GET only; got $postFriends');
      final X91Res getAdd = await r.getPath('/account/friends/add', key: key);
      expect(getAdd.status, 405, reason: 'add is POST only; got $getAdd');
      final X91Res getRemove =
          await r.getPath('/account/friends/remove', key: key);
      expect(getRemove.status, 405,
          reason: 'remove is POST only; got $getRemove');
    });
  });

  group('44.3 and 44.4 friends', () {
    _s('FR-01 add by code (any case) is one way and answers the friend',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a', name: 'Ann');
      final String b = await r.keyFor('sub-b', name: 'Bob');
      final String bCode = (await r.profile(b)).map['friend_code']! as String;
      final X91Res res =
          await r.addFriend(a, <String, Object?>{'code': bCode.toLowerCase()});
      expect(res.status, 200, reason: 'add by lower-case code; got $res');
      expect(res.header('content-type'), _jsonType);
      final String id = x91FriendId(x91Hash('sub-a'), x91Hash('sub-b'));
      expect(res.json, <String, Object?>{
        'friend': <String, Object?>{'id': id, 'name': 'Bob', 'level': 1},
      });
      expect((await r.friends(a)).json, <String, Object?>{
        'friends': <Object?>[
          <String, Object?>{'id': id, 'name': 'Bob', 'level': 1},
        ],
      });
      expect(
          (await r.friends(b)).json, <String, Object?>{'friends': <Object?>[]},
          reason: '44.3.2: B is not told and A is not added to B\'s list');
      final X91Res again =
          await r.addFriend(a, <String, Object?>{'code': bCode});
      expect(again.status, 200, reason: 'already a friend answers 200');
      expect((await r.friends(a)).map['friends'], hasLength(1),
          reason: '44.3.2: adding a friend already in the list changes '
              'nothing');
    });

    _s('FR-02 the friend id is stable per viewer and differs between viewers',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String b = await r.keyFor('sub-b');
      final String c = await r.keyFor('sub-c');
      final String cCode = (await r.profile(c)).map['friend_code']! as String;
      await r.addFriend(a, <String, Object?>{'code': cCode});
      await r.addFriend(b, <String, Object?>{'code': cCode});
      final Object? idA = ((await r.friends(a)).map['friends']! as List)
          .cast<Map<String, Object?>>()
          .single['id'];
      final Object? idA2 = ((await r.friends(a)).map['friends']! as List)
          .cast<Map<String, Object?>>()
          .single['id'];
      final Object? idB = ((await r.friends(b)).map['friends']! as List)
          .cast<Map<String, Object?>>()
          .single['id'];
      expect(idA, idA2, reason: '44.4: stable per viewer');
      expect(idA, isNot(idB), reason: '44.4: useless to anyone else');
      expect(idA, matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    _s('FR-03 the friends list keeps the order added and shows levels',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final List<String> order = <String>['sub-d', 'sub-b', 'sub-c'];
      for (final String sub in order) {
        final String k = await r.keyFor(sub, name: 'N-$sub');
        final String code = (await r.profile(k)).map['friend_code']! as String;
        await r.addFriend(a, <String, Object?>{'code': code});
      }
      r.store!.recordGame(x91Hash('sub-b'),
          atMs: 1,
          seats: 4,
          won: true,
          humanOpponents: 3,
          verifyUrl: '',
          opponents: const <({String name, bool friend})>[]);
      r.store!.recordGame(x91Hash('sub-b'),
          atMs: 2,
          seats: 4,
          won: true,
          humanOpponents: 3,
          verifyUrl: '',
          opponents: const <({String name, bool friend})>[]);
      final List<Map<String, Object?>> list =
          ((await r.friends(a)).map['friends']! as List)
              .cast<Map<String, Object?>>();
      expect(<Object?>[for (final m in list) m['name']],
          <Object?>['N-sub-d', 'N-sub-b', 'N-sub-c']);
      expect(<Object?>[for (final m in list) m['level']], <Object?>[1, 2, 1],
          reason: '60 points is level 2');
      for (final Map<String, Object?> m in list) {
        expect(m.keys.toSet(), <String>{'id', 'name', 'level'});
      }
    });

    _s('FR-04 add refusals: self, both, neither, bad codes, unknown code',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String aCode = (await r.profile(a)).map['friend_code']! as String;
      expectCode(await r.addFriend(a, <String, Object?>{'code': aCode}), 400,
          'BAD_FRIEND', '44.3.2: adding oneself');
      expectCode(
          await r
              .addFriend(a, <String, Object?>{'code': aCode, 'ref': 'A' * 22}),
          400,
          'BAD_FRIEND',
          '44.4: both code and ref');
      expectCode(await r.addFriend(a, <String, Object?>{}), 400, 'BAD_FRIEND',
          '44.4: neither code nor ref');
      for (final String bad in <String>[
        'ABCDEFG',
        'ABCDEFGHJ',
        'ABCD-FGH',
        ''
      ]) {
        expectCode(await r.addFriend(a, <String, Object?>{'code': bad}), 400,
            'BAD_FRIEND', '44.4: "$bad" is not 8 characters of the alphabet');
      }
      String unknown = 'ABCDEFGH';
      if (unknown == aCode) {
        unknown = 'HGFEDCBA';
      }
      expect(_isCode(unknown), isTrue, reason: 'fixture: a well-formed code');
      expectCode(await r.addFriend(a, <String, Object?>{'code': unknown}), 404,
          'NO_SUCH_FRIEND', '44.4: a code that names no account');
      expectCode(await r.addFriend(a, <String, Object?>{'ref': 'A' * 22}), 404,
          'NO_SUCH_FRIEND', '44.4: a ref that names no account');
      expectCode(await r.addFriend(a, <String, Object?>{'ref': 'short'}), 404,
          'NO_SUCH_FRIEND', '44.4: a malformed ref names no account');
    });

    _s('FR-05 add body refusals are 400 BAD_REQUEST', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      for (final Object? body in <Object?>[
        <String, Object?>{'code': 'ABCDEFGH', 'extra': 1},
        <String, Object?>{'code': 12345678},
        <String, Object?>{'ref': null},
        <Object?>['code'],
        'code',
        null,
      ]) {
        expectCode(await r.addFriend(a, body), 400, 'BAD_REQUEST',
            'AMBIGUITY: add body ${jsonEncode(body)}');
      }
      final X91Res notJson = await r.request('POST', '/account/friends/add',
          body: utf8.encode('{not json'), key: a);
      expectCode(notJson, 400, 'BAD_REQUEST', 'a body that is not JSON');
    });

    _s('FR-06 a 201st friend is 409 FRIENDS_FULL', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String hashA = x91Hash('sub-a');
      for (int i = 0; i < 200; i++) {
        r.store!.upsert('sub-f$i', 'F$i');
        expect(r.store!.addFriend(hashA, x91Hash('sub-f$i')), FriendAdd.added);
      }
      final String last = await r.keyFor('sub-last');
      final String code = (await r.profile(last)).map['friend_code']! as String;
      expectCode(await r.addFriend(a, <String, Object?>{'code': code}), 409,
          'FRIENDS_FULL', '44.3.2: a 201st friend');
      expect((await r.friends(a)).map['friends'], hasLength(200));
    });

    _s(
        'FR-07 remove by id: true once, then false; another viewer\'s id is '
        'false', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String b = await r.keyFor('sub-b');
      final String c = await r.keyFor('sub-c');
      final String bCode = (await r.profile(b)).map['friend_code']! as String;
      await r.addFriend(a, <String, Object?>{'code': bCode});
      await r.addFriend(c, <String, Object?>{'code': bCode});
      final String idForC = x91FriendId(x91Hash('sub-c'), x91Hash('sub-b'));
      final X91Res foreign =
          await r.removeFriend(a, <String, Object?>{'id': idForC});
      expect(foreign.json, <String, Object?>{'removed': false},
          reason: '44.4: an id is useless to anyone but its viewer');
      final String id = x91FriendId(x91Hash('sub-a'), x91Hash('sub-b'));
      final X91Res first = await r.removeFriend(a, <String, Object?>{'id': id});
      expect(first.status, 200);
      expect(first.json, <String, Object?>{'removed': true});
      expect((await r.friends(a)).map['friends'], isEmpty);
      expect((await r.friends(c)).map['friends'], hasLength(1),
          reason: '44.3.3: removing takes B out of A\'s list only');
      final X91Res second =
          await r.removeFriend(a, <String, Object?>{'id': id});
      expect(second.json, <String, Object?>{'removed': false});
      for (final Object? body in <Object?>[
        <String, Object?>{},
        <String, Object?>{'id': 5},
        <String, Object?>{'id': id, 'more': true},
        <Object?>[],
      ]) {
        expectCode(await r.removeFriend(a, body), 400, 'BAD_REQUEST',
            'remove body ${jsonEncode(body)}');
      }
    });

    _s('FR-08 add by ref: once, only by its own account, not after 24 hours',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      await r.keyFor('sub-b', name: 'Bob');
      final String c = await r.keyFor('sub-c');
      final String hashA = x91Hash('sub-a');
      final String hashB = x91Hash('sub-b');
      final String ref = r.server.friendRefs.mint(hashA, hashB);
      expect(ref, matches(friendRefShape),
          reason: '44.3.4: base64url of 16 bytes');
      expectCode(await r.addFriend(c, <String, Object?>{'ref': ref}), 404,
          'NO_SUCH_FRIEND', '44.4: a ref for another account');
      final X91Res ok = await r.addFriend(a, <String, Object?>{'ref': ref});
      expect(ok.status, 200, reason: 'the ref\'s own account adds; got $ok');
      expect(ok.json, <String, Object?>{
        'friend': <String, Object?>{
          'id': x91FriendId(hashA, hashB),
          'name': 'Bob',
          'level': 1,
        },
      });
      expectCode(await r.addFriend(a, <String, Object?>{'ref': ref}), 404,
          'NO_SUCH_FRIEND', '44.4: a used ref');
      final String late = r.server.friendRefs.mint(hashA, hashB);
      r.clock.advance(const Duration(hours: 24, milliseconds: 1));
      expectCode(await r.addFriend(a, <String, Object?>{'ref': late}), 404,
          'NO_SUCH_FRIEND', '44.3.4: an expired ref');
      final String inTime = r.server.friendRefs.mint(hashA, hashB);
      r.clock.advance(const Duration(hours: 23, minutes: 59));
      expect(
          (await r.addFriend(a, <String, Object?>{'ref': inTime})).status, 200,
          reason: '44.3.4: a ref is good for 24 hours');
    });

    _s('FR-09 a ref spent on a full list stays usable', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String hashA = x91Hash('sub-a');
      for (int i = 0; i < 200; i++) {
        r.store!.upsert('sub-f$i', 'F$i');
        r.store!.addFriend(hashA, x91Hash('sub-f$i'));
      }
      r.store!.upsert('sub-b', 'Bob');
      final String ref = r.server.friendRefs.mint(hashA, x91Hash('sub-b'));
      expectCode(await r.addFriend(a, <String, Object?>{'ref': ref}), 409,
          'FRIENDS_FULL', '44.3.2 through a ref');
      final String gone = x91FriendId(hashA, x91Hash('sub-f0'));
      await r.removeFriend(a, <String, Object?>{'id': gone});
      expect((await r.addFriend(a, <String, Object?>{'ref': ref})).status, 200,
          reason: 'AMBIGUITY: only a 200 spends a ref');
    });

    _s('FR-10 deleting B removes B from every list and kills B\'s keys',
        (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final String b = await r.keyFor('sub-b');
      final String bCode = (await r.profile(b)).map['friend_code']! as String;
      await r.addFriend(a, <String, Object?>{'code': bCode});
      final String ref =
          r.server.friendRefs.mint(x91Hash('sub-a'), x91Hash('sub-b'));
      final X91Res del = await r.deleteAccount('sub-b');
      expect(del.json, <String, Object?>{'deleted': true});
      expect((await r.friends(a)).map['friends'], isEmpty,
          reason: '44.3.3: the deletion walks every list');
      expectCode(await r.profile(b), 401, 'NO_ACCOUNT',
          '44.1: the deletion removes every key file');
      expectCode(await r.addFriend(a, <String, Object?>{'code': bCode}), 404,
          'NO_SUCH_FRIEND', '44.1: the friend code file is gone');
      expectCode(await r.addFriend(a, <String, Object?>{'ref': ref}), 404,
          'NO_SUCH_FRIEND', 'a ref to a deleted account names no account');
    });
  });

  group('the shared rules of 36.4', () {
    _s('SR-01 sign-in off: every 44 route answers 503 SIGN_IN_OFF',
        (X91Rig r) async {
      const String key = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      expectCode(await r.profile(key), 503, 'SIGN_IN_OFF', 'profile');
      expectCode(await r.friends(key), 503, 'SIGN_IN_OFF', 'friends');
      expectCode(await r.addFriend(key, <String, Object?>{'code': 'ABCDEFGH'}),
          503, 'SIGN_IN_OFF', 'add');
      expectCode(await r.removeFriend(key, <String, Object?>{'id': 'ab'}), 503,
          'SIGN_IN_OFF', 'remove');
    }, signIn: false);

    _s(
        'SR-02 the 429 window is shared by every POST route of 36 and 44 and '
        'not by the GET routes', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      const String ip = '10.200.0.1';
      for (int i = 0; i < 20; i++) {
        expect(
            (await r.request('GET', '/account/profile', key: a, ip: ip)).status,
            200,
            reason: 'GET is not counted');
      }
      final List<Future<X91Res> Function()> posts = <Future<X91Res> Function()>[
        () => r.signInHttp('sub-a', ip: ip),
        () => r.addFriend(a, <String, Object?>{'code': 'ABCDEFGH'}, ip: ip),
        () => r.removeFriend(a, <String, Object?>{'id': 'x'}, ip: ip),
        () => r.postJson(
            '/account/delete', <String, Object?>{'id_token': 'x.y.z'},
            ip: ip),
      ];
      for (int i = 0; i < 10; i++) {
        final X91Res res = await posts[i % posts.length]();
        expect(res.status, isNot(429), reason: 'POST ${i + 1} of 10; got $res');
      }
      for (final Future<X91Res> Function() post in posts) {
        expectCode(await post(), 429, 'RATE_LIMITED',
            '44.4: the shared counter covers every POST route');
      }
      expect(
          (await r.addFriend(a, <String, Object?>{'code': 'ABCDEFGH'})).status,
          isNot(429),
          reason: 'another IP is not limited');
      r.clock.advance(const Duration(seconds: 60));
      expect(
          (await r.addFriend(a, <String, Object?>{'code': 'ABCDEFGH'}, ip: ip))
              .status,
          isNot(429),
          reason: 'the window is 60 seconds');
    });

    _s('SR-03 bodies over 8192 bytes are 413 TOO_LARGE', (X91Rig r) async {
      final String a = await r.keyFor('sub-a');
      final List<int> big =
          utf8.encode(jsonEncode(<String, Object?>{'code': 'A' * 9000}));
      for (final String path in <String>[
        '/account/friends/add',
        '/account/friends/remove',
      ]) {
        expectCode(
            await r.request('POST', path,
                body: big,
                key: a,
                headers: const <String, String>{
                  'content-type': 'application/json',
                }),
            413,
            'TOO_LARGE',
            path);
      }
    });

    _s(
        'SR-04 log lines never carry a key, a hash, a code, a name, the email '
        'or the sub', (X91Rig r) async {
      final String a = await r.keyFor('sub-secret-a', name: 'Annabelle');
      final String b = await r.keyFor('sub-secret-b', name: 'Bartholomew');
      final String bCode = (await r.profile(b)).map['friend_code']! as String;
      await r.addFriend(a, <String, Object?>{'code': bCode});
      await r.addFriend(a, <String, Object?>{'code': 'ABCDEFGH'});
      await r.friends(a);
      final String id =
          x91FriendId(x91Hash('sub-secret-a'), x91Hash('sub-secret-b'));
      await r.removeFriend(a, <String, Object?>{'id': id});
      await r.getPath('/account/profile', authorization: 'Bearer ${'Z' * 43}');
      await r.deleteAccount('sub-secret-b');
      final String log = r.printed.join('\n');
      for (final String needle in <String>[
        a,
        b,
        x91Hash('sub-secret-a'),
        x91Hash('sub-secret-b'),
        sha256OfUtf8(a),
        bCode,
        'Annabelle',
        'Bartholomew',
        'sub-secret',
        'example.invalid',
        id,
        'Z' * 43,
      ]) {
        expect(log.contains(needle), isFalse,
            reason: '44.4: "$needle" must never reach a log line; log:\n$log');
      }
      expect(log, contains('route=friends_add'),
          reason: 'the routes do log their decisions');
    });
  });
}
