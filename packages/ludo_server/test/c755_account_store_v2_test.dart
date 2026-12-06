// Proof for docs/PROTOCOL.md sections 44.1 to 44.5 (order 755): AccountStore,
// version 2 file, keys, friend codes, friends, history and deletion.
//
// Written from the spec and the interface block of the order only. Every case
// builds a real store on a fresh temporary directory with a FakeClock moved by
// hand; nothing sleeps and nothing is random on the test side. A random value
// (a key, a friend code) is only ever checked for its shape and for the
// relations the spec fixes, so there is no seed: the scenario name in each
// failure message is what reproduces a case.
//
// Readings the spec leaves open, taken conservatively:
// - A v1 file is written back by `read` itself (the order says so); the spec
//   text alone says "on the next write", and both are satisfied.
// - `addFriend` of an unknown friend hash answers noSuchAccount.
// - What `addFriend` does when the list is full and the friend is already in
//   it is not asserted.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ludo_server/ludo_server.dart' show FakeClock;
import 'package:ludo_server/src/account_store.dart';
import 'package:test/test.dart';

const String _salt = 'c755-salt-0123456789-abcdefghijklmnop';
const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTUVWXYZ';
final RegExp _codeShape = RegExp(r'^[0-9A-HJKMNP-Z]{8}$');
final RegExp _keyShape = RegExp(r'^[A-Za-z0-9_-]{43}$');
final RegExp _hashShape = RegExp(r'^[0-9a-f]{64}$');

final DateTime _start = DateTime.utc(2026, 12, 6, 9);

class _Fx {
  _Fx(this.scenario) {
    root = Directory.systemTemp.createTempSync('c755-');
    dir = Directory('${root.path}/accounts');
    clock = FakeClock(_start);
    store = AccountStore(dir: dir, salt: _salt, clock: clock);
  }

  final String scenario;
  late final Directory root;
  late final Directory dir;
  late final FakeClock clock;
  late final AccountStore store;

  void dispose() => root.deleteSync(recursive: true);

  /// Creates the account for [sub] and returns its hash.
  String account(String sub, [String? name]) {
    store.upsert(sub, name ?? 'Name $sub');
    return store.hashOf(sub);
  }

  Map<String, Object?> file(String hash) {
    final File f = File('${dir.path}/$hash');
    expect(f.existsSync(), isTrue, reason: '$scenario: no file for $hash');
    return jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  }

  String keyFile(String key) => '${dir.path}/keys/${sha256Hex(key)}';

  int record(
    String hash, {
    int atMs = 1,
    int seats = 4,
    bool won = true,
    int humans = 1,
    String url = 'https://example.test/v/1',
    List<({String name, bool friend})> opponents = const <({
      String name,
      bool friend
    })>[],
  }) =>
      store.recordGame(
        hash,
        atMs: atMs,
        seats: seats,
        won: won,
        humanOpponents: humans,
        verifyUrl: url,
        opponents: opponents,
      );
}

String sha256Hex(String s) => sha256.convert(utf8.encode(s)).toString();

int _mode(String path) => FileStat.statSync(path).mode & 0x1ff;

List<String> _allNames(Directory d) => d
    .listSync(recursive: true)
    .map((FileSystemEntity e) => e.path.substring(d.path.length + 1))
    .toList();

void main() {
  late _Fx fx;

  void scenario(String name, void Function() body) {
    test(name, () {
      fx = _Fx(name);
      try {
        body();
      } finally {
        fx.dispose();
      }
    });
  }

  group('read and the version 2 file', () {
    scenario('read of an unknown hash is null', () {
      expect(
        fx.store.read('0' * 64),
        isNull,
        reason: '${fx.scenario}: no file must read as null',
      );
    });

    scenario('upsert writes a complete v2 file', () {
      final String h = fx.account('sub-a', 'Alice');
      final Map<String, Object?> m = fx.file(h);
      expect(m['v'], 2, reason: '${fx.scenario}: v, file=$m');
      expect(m['name'], 'Alice');
      expect(m['created_ms'], _start.millisecondsSinceEpoch);
      expect(m['last_ms'], _start.millisecondsSinceEpoch);
      expect(m['keys'], <Object?>[]);
      expect(m['friends'], <Object?>[]);
      expect(m['history'], <Object?>[]);
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[0, 0, 0, 0],
      );
      expect(
        m['friend_code'],
        matches(_codeShape),
        reason: '${fx.scenario}: friend_code in file ${m['friend_code']}',
      );
    });

    scenario('read returns the same map the file holds', () {
      final String h = fx.account('sub-a', 'Alice');
      expect(
        fx.store.read(h),
        fx.file(h),
        reason: '${fx.scenario}: read differs from the file',
      );
    });

    scenario('v1 file is migrated by read and written back as v2', () {
      const String sub = 'legacy-sub';
      final String h = fx.store.hashOf(sub);
      File('${fx.dir.path}/$h').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'name': 'Old Timer',
          'created_ms': 111,
          'last_ms': 222,
        }),
      );
      final Map<String, Object?>? m = fx.store.read(h);
      expect(m, isNotNull, reason: '${fx.scenario}: v1 file read as null');
      expect(m!['v'], 2);
      expect(m['name'], 'Old Timer');
      expect(m['created_ms'], 111);
      expect(m['last_ms'], 222);
      expect(m['keys'], <Object?>[]);
      expect(m['friends'], <Object?>[]);
      expect(m['history'], <Object?>[]);
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[0, 0, 0, 0],
      );
      final Object? code = m['friend_code'];
      expect(
        code,
        matches(_codeShape),
        reason: '${fx.scenario}: friend code of a migrated file: $code',
      );
      final Map<String, Object?> onDisk = fx.file(h);
      expect(
        onDisk['v'],
        2,
        reason: '${fx.scenario}: file on disk still v1: $onDisk',
      );
      expect(onDisk['friend_code'], code);
      expect(
        fx.store.accountForCode(code! as String),
        h,
        reason: '${fx.scenario}: migrated code not findable',
      );
      expect(
        File('${fx.dir.path}/codes/$code').readAsStringSync(),
        h,
        reason: '${fx.scenario}: codes/<CODE> must hold the hash',
      );
      expect(
        fx.store.read(h)!['friend_code'],
        code,
        reason: '${fx.scenario}: code changed on second read',
      );
    });

    scenario('upsert of a v1 file keeps its creation time and writes v2', () {
      final String h = fx.store.hashOf('legacy-2');
      File('${fx.dir.path}/$h')
          .writeAsStringSync('{"name":"Old","created_ms":5,"last_ms":6}');
      fx.clock.advance(const Duration(hours: 1));
      fx.store.upsert('legacy-2', 'New');
      final Map<String, Object?> m = fx.file(h);
      expect(m['v'], 2);
      expect(m['name'], 'New');
      expect(m['created_ms'], 5);
      expect(m['last_ms'], fx.clock.now.millisecondsSinceEpoch);
      expect(m['friend_code'], matches(_codeShape));
    });

    scenario('upsert keeps every v2 field and the friend code', () {
      final String a = fx.account('a', 'Alice');
      final String b = fx.account('b', 'Bob');
      final String code = fx.file(a)['friend_code']! as String;
      final String key = fx.store.issueKey('a');
      expect(fx.store.addFriend(a, b), FriendAdd.added);
      fx.record(a, atMs: 7, won: true, humans: 1);
      final Map<String, Object?> before = fx.file(a);
      fx.clock.advance(const Duration(days: 1));
      fx.store.upsert('a', 'Alice Renamed');
      final Map<String, Object?> after = fx.file(a);
      expect(after['name'], 'Alice Renamed');
      expect(after['created_ms'], before['created_ms']);
      expect(after['last_ms'], fx.clock.now.millisecondsSinceEpoch);
      for (final String field in <String>[
        'v',
        'keys',
        'friend_code',
        'friends',
        'points',
        'wins',
        'losses',
        'games',
        'history',
      ]) {
        expect(
          after[field],
          before[field],
          reason: '${fx.scenario}: upsert changed "$field"',
        );
      }
      expect(after['friend_code'], code);
      expect(
        fx.store.accountForKey(key),
        a,
        reason: '${fx.scenario}: key lost by upsert',
      );
    });
  });

  group('friend code', () {
    scenario('8 characters of the room-code alphabet, stable, findable', () {
      final String h = fx.account('a');
      final String code = fx.store.read(h)!['friend_code']! as String;
      expect(code.length, 8);
      for (final String ch in code.split('')) {
        expect(
          _alphabet.contains(ch),
          isTrue,
          reason: '${fx.scenario}: "$ch" of "$code" is outside the alphabet',
        );
      }
      expect(fx.store.read(h)!['friend_code'], code);
      expect(fx.store.accountForCode(code), h);
      expect(
        fx.store.accountForCode(code.toLowerCase()),
        h,
        reason: '${fx.scenario}: lower-case lookup of $code',
      );
      expect(File('${fx.dir.path}/codes/$code').readAsStringSync(), h);
    });

    scenario('codes differ between accounts', () {
      final Set<String> codes = <String>{};
      for (int i = 0; i < 25; i++) {
        final String h = fx.account('acct-$i');
        codes.add(fx.store.read(h)!['friend_code']! as String);
      }
      expect(codes.length, 25, reason: '${fx.scenario}: duplicate codes');
    });

    scenario('malformed and unknown codes find nothing', () {
      final String h = fx.account('a');
      final String code = fx.store.read(h)!['friend_code']! as String;
      final List<String> bad = <String>[
        '',
        code.substring(0, 7),
        '${code}A',
        'ABCDEFGH',
        'ILOILOIL',
        '${code.substring(0, 7)}O',
        '${code.substring(0, 7)}!',
        '../keys/x',
        '$code\n',
        ' $code',
        '00000000',
      ];
      for (final String candidate in bad) {
        if (candidate == code) {
          continue;
        }
        expect(
          fx.store.accountForCode(candidate),
          isNull,
          reason: '${fx.scenario}: "$candidate" must find no account',
        );
      }
    });
  });

  group('keys', () {
    scenario('issued key is 43 base64url characters and is looked up', () {
      final String h = fx.account('a');
      final String key = fx.store.issueKey('a');
      expect(key.length, 43);
      expect(key, matches(_keyShape));
      expect(fx.store.accountForKey(key), h);
      final File f = File(fx.keyFile(key));
      expect(
        f.existsSync(),
        isTrue,
        reason: '${fx.scenario}: no keys/<sha256 hex of key> file',
      );
      expect(
        f.readAsStringSync(),
        h,
        reason: '${fx.scenario}: key file must hold the account hash',
      );
      expect(
          fx.file(h)['keys'],
          <Object?>[
            sha256Hex(key),
          ],
          reason: '${fx.scenario}: keys list holds the hash, never the key');
      expect(
        jsonEncode(fx.file(h)).contains(key),
        isFalse,
        reason: '${fx.scenario}: raw key found in the account file',
      );
    });

    scenario('every key is new and each one works', () {
      final String h = fx.account('a');
      final List<String> keys = <String>[
        for (int i = 0; i < 5; i++) fx.store.issueKey('a'),
      ];
      expect(keys.toSet().length, 5);
      for (final String k in keys) {
        expect(fx.store.accountForKey(k), h);
      }
      expect(
          fx.file(h)['keys'],
          <Object?>[
            for (final String k in keys) sha256Hex(k),
          ],
          reason: '${fx.scenario}: keys list must be oldest first');
    });

    scenario('the sixth key evicts the oldest and its file', () {
      final String h = fx.account('a');
      final List<String> keys = <String>[
        for (int i = 0; i < 6; i++) fx.store.issueKey('a'),
      ];
      expect(
        fx.store.accountForKey(keys[0]),
        isNull,
        reason: '${fx.scenario}: first key still valid after the sixth',
      );
      expect(
        File(fx.keyFile(keys[0])).existsSync(),
        isFalse,
        reason: '${fx.scenario}: first key file still there',
      );
      for (int i = 1; i < 6; i++) {
        expect(
          fx.store.accountForKey(keys[i]),
          h,
          reason: '${fx.scenario}: key #$i must still work',
        );
      }
      expect(fx.file(h)['keys'], <Object?>[
        for (int i = 1; i < 6; i++) sha256Hex(keys[i]),
      ]);
      expect(
        Directory('${fx.dir.path}/keys').listSync().length,
        5,
        reason: '${fx.scenario}: keys/ must hold exactly 5 files',
      );
      final String seventh = fx.store.issueKey('a');
      expect(
        fx.store.accountForKey(keys[1]),
        isNull,
        reason: '${fx.scenario}: second key must go with the seventh',
      );
      expect(fx.store.accountForKey(seventh), h);
    });

    scenario('keys of one account do not evict the keys of another', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      final String kb = fx.store.issueKey('b');
      for (int i = 0; i < 7; i++) {
        fx.store.issueKey('a');
      }
      expect(fx.store.accountForKey(kb), b);
      expect(fx.file(a)['keys'], hasLength(5));
    });

    scenario('issueKey for an unknown account throws StateError', () {
      expect(
        () => fx.store.issueKey('nobody'),
        throwsA(isA<StateError>()),
        reason: '${fx.scenario}: issueKey must refuse a missing account',
      );
      final Directory keys = Directory('${fx.dir.path}/keys');
      if (keys.existsSync()) {
        expect(
          keys.listSync(),
          isEmpty,
          reason: '${fx.scenario}: a refused issueKey left a file',
        );
      }
    });

    scenario('malformed and unknown keys give null', () {
      fx.account('a');
      final String good = fx.store.issueKey('a');
      final List<String> bad = <String>[
        '',
        'abc',
        good.substring(1),
        '${good}A',
        '${good.substring(0, 42)}+',
        '${good.substring(0, 42)}/',
        '${good.substring(0, 42)}=',
        '../keys/${sha256Hex(good)}',
        '${good.substring(0, 42)}\n',
        ' $good',
        'A' * 43,
        'A' * 64,
      ];
      for (final String k in bad) {
        expect(
          fx.store.accountForKey(k),
          isNull,
          reason: '${fx.scenario}: "$k" must find no account',
        );
      }
    });

    scenario('a key whose file is gone gives null', () {
      fx.account('a');
      final String key = fx.store.issueKey('a');
      File(fx.keyFile(key)).deleteSync();
      expect(
        fx.store.accountForKey(key),
        isNull,
        reason: '${fx.scenario}: key still valid after its file vanished',
      );
    });

    scenario('the hash itself is not a key', () {
      fx.account('a');
      final String key = fx.store.issueKey('a');
      expect(
        fx.store.accountForKey(sha256Hex(key)),
        isNull,
        reason: '${fx.scenario}: the stored hash must not open the account',
      );
    });
  });

  group('friends', () {
    scenario('addFriend: added, already, self, noSuchAccount', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      final String c = fx.account('c');
      expect(fx.store.addFriend(a, b), FriendAdd.added);
      expect(fx.store.addFriend(a, c), FriendAdd.added);
      expect(
        fx.store.addFriend(a, b),
        FriendAdd.already,
        reason: '${fx.scenario}: second add of the same friend',
      );
      expect(fx.store.addFriend(a, a), FriendAdd.self);
      expect(fx.store.addFriend(a, 'f' * 64), FriendAdd.noSuchAccount);
      expect(
          fx.file(a)['friends'],
          <Object?>[
            b,
            c,
          ],
          reason: '${fx.scenario}: friends in the order added, no extras');
    });

    scenario('adding is one way', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      expect(fx.store.addFriend(a, b), FriendAdd.added);
      expect(
        fx.file(b)['friends'],
        <Object?>[],
        reason: '${fx.scenario}: B must not gain A',
      );
      expect(fx.file(a)['friends'], <Object?>[b]);
    });

    scenario('the 201st friend is full, 200 are kept in order', () {
      final String a = fx.account('viewer');
      final List<String> added = <String>[];
      for (int i = 0; i < 200; i++) {
        final String f = fx.account('f$i');
        expect(
          fx.store.addFriend(a, f),
          FriendAdd.added,
          reason: '${fx.scenario}: friend #${i + 1} must be accepted',
        );
        added.add(f);
      }
      final String extra = fx.account('f200');
      expect(
        fx.store.addFriend(a, extra),
        FriendAdd.full,
        reason: '${fx.scenario}: 201st friend',
      );
      expect(
        fx.file(a)['friends'],
        added,
        reason: '${fx.scenario}: list changed by the refused add',
      );
      expect(fx.store.removeFriend(a, added[0]), isTrue);
      expect(
        fx.store.addFriend(a, extra),
        FriendAdd.added,
        reason: '${fx.scenario}: a slot freed by remove must be usable',
      );
    });

    scenario('removeFriend takes one link and says whether it did', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      final String c = fx.account('c');
      fx.store.addFriend(a, b);
      fx.store.addFriend(a, c);
      fx.store.addFriend(b, a);
      expect(fx.store.removeFriend(a, b), isTrue);
      expect(fx.file(a)['friends'], <Object?>[c]);
      expect(
          fx.file(b)['friends'],
          <Object?>[
            a,
          ],
          reason: '${fx.scenario}: B list must be untouched');
      expect(
        fx.store.removeFriend(a, b),
        isFalse,
        reason: '${fx.scenario}: second removal',
      );
      expect(fx.store.removeFriend(a, 'e' * 64), isFalse);
      expect(fx.store.removeFriend(a, a), isFalse);
      expect(
        fx.store.read(b),
        isNotNull,
        reason: '${fx.scenario}: removing a link must not delete B',
      );
    });
  });

  group('recordGame', () {
    scenario('a win against one human at level 1 gives 10 and counts', () {
      final String h = fx.account('a');
      final int p = fx.record(h, atMs: 100, seats: 2, humans: 1);
      expect(p, 10);
      final Map<String, Object?> m = fx.store.read(h)!;
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[10, 1, 0, 1],
        reason: '${fx.scenario}: points, wins, losses, games',
      );
    });

    scenario('a loss gives 0 and counts as a loss', () {
      final String h = fx.account('a');
      fx.record(h, atMs: 1, humans: 3);
      final int p = fx.record(h, atMs: 2, won: false, humans: 3);
      expect(p, 0);
      final Map<String, Object?> m = fx.store.read(h)!;
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[30, 1, 1, 2],
      );
      final Map<String, Object?> first =
          (m['history']! as List<Object?>).first! as Map<String, Object?>;
      expect(first['won'], false);
      expect(first['place_points'], 0);
    });

    scenario('a win with no human opponent gives 0 but counts', () {
      final String h = fx.account('a');
      final int p = fx.record(h, humans: 0, seats: 4);
      expect(p, 0);
      final Map<String, Object?> m = fx.store.read(h)!;
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[0, 1, 0, 1],
      );
      final Map<String, Object?> e =
          (m['history']! as List<Object?>).single! as Map<String, Object?>;
      expect(e['place_points'], 0);
      expect(e['won'], true);
    });

    scenario('a loss with no human opponent changes only the counters', () {
      final String h = fx.account('a');
      expect(fx.record(h, humans: 0, won: false), 0);
      final Map<String, Object?> m = fx.store.read(h)!;
      expect(
        <Object?>[m['points'], m['wins'], m['losses'], m['games']],
        <Object?>[0, 0, 1, 1],
      );
    });

    scenario('the level used is the level BEFORE the win', () {
      final String h = fx.account('a');
      // 4 humans: 40 points, still level 1.
      expect(fx.record(h, atMs: 1, humans: 4), 40);
      // A win worth 10 takes the total to 50 (level 2), but pays level 1: 10.
      expect(
        fx.record(h, atMs: 2, humans: 1),
        10,
        reason: '${fx.scenario}: win at 40 points must pay for level 1',
      );
      // Now at 50 points, level 2: 10*1 + 2*(2-1) = 12.
      expect(
        fx.record(h, atMs: 3, humans: 1),
        12,
        reason: '${fx.scenario}: win at 50 points must pay for level 2',
      );
      expect(fx.store.read(h)!['points'], 62);
    });

    scenario('points never go down over a mixed run', () {
      final String h = fx.account('a');
      int last = 0;
      for (int i = 0; i < 40; i++) {
        fx.record(h, atMs: i, won: i % 3 == 0, humans: i % 4);
        final int now = fx.store.read(h)!['points']! as int;
        expect(
          now >= last,
          isTrue,
          reason: '${fx.scenario}: points fell from $last to $now at game $i',
        );
        last = now;
      }
    });

    scenario('history entry has exactly the fields of 44.2', () {
      final String h = fx.account('a');
      fx.record(
        h,
        atMs: 4242,
        seats: 3,
        humans: 1,
        url: 'https://example.test/v/abc',
        opponents: const <({String name, bool friend})>[
          (name: 'Bob', friend: true),
          (name: 'Computer 2', friend: false),
        ],
      );
      final Map<String, Object?> e =
          (fx.store.read(h)!['history']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(
          e.keys.toSet(),
          <String>{
            'at_ms',
            'seats',
            'won',
            'place_points',
            'verify_url',
            'opponents',
          },
          reason: '${fx.scenario}: entry keys, entry=$e');
      expect(e['at_ms'], 4242);
      expect(e['seats'], 3);
      expect(e['won'], true);
      expect(e['place_points'], 10);
      expect(e['verify_url'], 'https://example.test/v/abc');
      expect(
          e['opponents'],
          <Object?>[
            <String, Object?>{'name': 'Bob', 'friend': true},
            <String, Object?>{'name': 'Computer 2', 'friend': false},
          ],
          reason: '${fx.scenario}: opponents in the order given');
    });

    scenario('history is newest first and capped at 100', () {
      final String h = fx.account('a');
      for (int i = 0; i < 105; i++) {
        fx.record(h, atMs: i, won: i.isEven, humans: 1);
      }
      final Map<String, Object?> m = fx.store.read(h)!;
      final List<Object?> hist = m['history']! as List<Object?>;
      expect(
        hist.length,
        100,
        reason: '${fx.scenario}: history length after 105 games',
      );
      expect(
        (hist.first! as Map<String, Object?>)['at_ms'],
        104,
        reason: '${fx.scenario}: newest first',
      );
      expect(
        (hist.last! as Map<String, Object?>)['at_ms'],
        5,
        reason: '${fx.scenario}: the five oldest must be dropped',
      );
      expect(
        m['games'],
        105,
        reason: '${fx.scenario}: counters keep counting past the cap',
      );
      expect(m['wins'], 53);
      expect(m['losses'], 52);
    });
  });

  group('delete', () {
    scenario('removes account, keys, code and links from other accounts', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      final String c = fx.account('c');
      final String code = fx.store.read(a)!['friend_code']! as String;
      final String k1 = fx.store.issueKey('a');
      final String k2 = fx.store.issueKey('a');
      final String kb = fx.store.issueKey('b');
      fx.store.addFriend(b, a);
      fx.store.addFriend(b, c);
      fx.store.addFriend(c, a);
      fx.store.addFriend(c, b);
      fx.store.addFriend(a, b);

      expect(fx.store.delete('a'), isTrue);

      expect(
        File('${fx.dir.path}/$a').existsSync(),
        isFalse,
        reason: '${fx.scenario}: account file still there',
      );
      expect(fx.store.read(a), isNull);
      expect(fx.store.accountForKey(k1), isNull);
      expect(fx.store.accountForKey(k2), isNull);
      expect(
        File(fx.keyFile(k1)).existsSync(),
        isFalse,
        reason: '${fx.scenario}: key file 1 still there',
      );
      expect(
        File(fx.keyFile(k2)).existsSync(),
        isFalse,
        reason: '${fx.scenario}: key file 2 still there',
      );
      expect(
        File('${fx.dir.path}/codes/$code').existsSync(),
        isFalse,
        reason: '${fx.scenario}: code file still there',
      );
      expect(fx.store.accountForCode(code), isNull);
      expect(
          fx.file(b)['friends'],
          <Object?>[
            c,
          ],
          reason: '${fx.scenario}: A must leave B\'s list, C must stay');
      expect(
          fx.file(c)['friends'],
          <Object?>[
            b,
          ],
          reason: '${fx.scenario}: A must leave C\'s list, B must stay');
      expect(
        fx.store.accountForKey(kb),
        b,
        reason: '${fx.scenario}: another account\'s key was touched',
      );
      expect(fx.store.read(b), isNotNull);
      expect(
        fx.store.delete('a'),
        isFalse,
        reason: '${fx.scenario}: second delete',
      );
    });

    scenario('deleting an unknown account touches nothing', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      fx.store.addFriend(a, b);
      final String key = fx.store.issueKey('a');
      final List<String> before = _allNames(fx.dir)..sort();
      expect(fx.store.delete('ghost'), isFalse);
      expect(_allNames(fx.dir)..sort(), before);
      expect(fx.store.accountForKey(key), a);
      expect(fx.file(a)['friends'], <Object?>[b]);
    });

    scenario('the account can sign in again after deletion, fresh', () {
      final String a = fx.account('a');
      final String code = fx.store.read(a)!['friend_code']! as String;
      final String key = fx.store.issueKey('a');
      fx.record(a, humans: 2);
      fx.store.delete('a');
      fx.store.upsert('a', 'Again');
      final Map<String, Object?> m = fx.store.read(a)!;
      expect(m['points'], 0, reason: '${fx.scenario}: counters must restart');
      expect(m['history'], <Object?>[]);
      expect(m['keys'], <Object?>[]);
      expect(
        fx.store.accountForKey(key),
        isNull,
        reason: '${fx.scenario}: an old key came back to life',
      );
      expect(code, matches(_codeShape));
    });
  });

  group('files on disk', () {
    scenario('modes: files 0600, directories 0700', () {
      final String a = fx.account('a');
      final String b = fx.account('b');
      final String key = fx.store.issueKey('a');
      fx.store.addFriend(a, b);
      fx.record(a, humans: 1);
      final String code = fx.file(a)['friend_code']! as String;
      String mode(int m) => m.toRadixString(8);
      expect(
        mode(_mode(fx.dir.path)),
        '700',
        reason: '${fx.scenario}: account dir',
      );
      expect(
        mode(_mode('${fx.dir.path}/keys')),
        '700',
        reason: '${fx.scenario}: keys dir',
      );
      expect(
        mode(_mode('${fx.dir.path}/codes')),
        '700',
        reason: '${fx.scenario}: codes dir',
      );
      expect(
        mode(_mode('${fx.dir.path}/$a')),
        '600',
        reason: '${fx.scenario}: account file after writes',
      );
      expect(mode(_mode('${fx.dir.path}/$b')), '600');
      expect(
        mode(_mode(fx.keyFile(key))),
        '600',
        reason: '${fx.scenario}: key file',
      );
      expect(
        mode(_mode('${fx.dir.path}/codes/$code')),
        '600',
        reason: '${fx.scenario}: code file',
      );
    });

    scenario('modes survive a migration write', () {
      final String h = fx.store.hashOf('legacy');
      final File f = File('${fx.dir.path}/$h')
        ..writeAsStringSync('{"name":"O","created_ms":1,"last_ms":2}');
      Process.runSync('chmod', <String>['644', f.path]);
      fx.store.read(h);
      expect(
        _mode(f.path).toRadixString(8),
        '600',
        reason: '${fx.scenario}: migrated file must be 0600',
      );
    });

    scenario('no sub, name or key in any file name, no temporary left', () {
      const String sub = 'google-sub-1234567890';
      const String name = 'Zuzanna-Unique-Name';
      fx.store.upsert(sub, name);
      final String h = fx.store.hashOf(sub);
      final String key = fx.store.issueKey(sub);
      fx.account('other');
      fx.store.addFriend(h, fx.store.hashOf('other'));
      fx.record(h, humans: 1);
      final List<String> names = _allNames(fx.dir);
      for (final String n in names) {
        expect(
          n.contains(sub),
          isFalse,
          reason: '${fx.scenario}: sub in file name "$n"',
        );
        expect(
          n.contains(name),
          isFalse,
          reason: '${fx.scenario}: name in file name "$n"',
        );
        expect(
          n.contains(key),
          isFalse,
          reason: '${fx.scenario}: key in file name "$n"',
        );
        expect(
          n.contains('.tmp-'),
          isFalse,
          reason: '${fx.scenario}: temporary file left: "$n"',
        );
      }
      final List<String> top = fx.dir
          .listSync()
          .map(
            (FileSystemEntity e) =>
                e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
          )
          .toList();
      for (final String n in top) {
        expect(
          n == 'keys' || n == 'codes' || _hashShape.hasMatch(n),
          isTrue,
          reason: '${fx.scenario}: unexpected entry "$n" in the account dir',
        );
      }
      for (final String n in names.where((String n) => n.startsWith('keys/'))) {
        expect(
          n.substring(5),
          matches(_hashShape),
          reason: '${fx.scenario}: key file name must be a sha256 hex',
        );
      }
    });

    scenario('account directory with the two subdirectories still works', () {
      // A second store over the same directory sees the same accounts, and the
      // subdirectories and a stray temporary file do not confuse a delete walk.
      final String a = fx.account('a');
      final String b = fx.account('b');
      fx.store.addFriend(b, a);
      File('${fx.dir.path}/.tmp-deadbeef').writeAsStringSync('not json');
      final AccountStore again = AccountStore(
        dir: fx.dir,
        salt: _salt,
        clock: fx.clock,
      );
      expect(again.read(a), isNotNull);
      expect(
        again.delete('a'),
        isTrue,
        reason: '${fx.scenario}: delete walked into a non-account entry',
      );
      expect(again.read(b)!['friends'], <Object?>[]);
    });
  });
}
