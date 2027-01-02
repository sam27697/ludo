// Proof for docs/PROTOCOL.md section 58 (order 801): a name that breaks the
// rules is shown as `Player`.
//
// Written from the protocol and the interfaces fixed in order 801. Every wire,
// account and panel case runs a real WireServer on a loopback port, speaks
// real HTTP and the real game socket to it, and uses a real temporary account
// and admin directory. Time is a FakeClock moved by hand; the only waits are
// for a frame or for a condition. The server's `Random` is seeded with 266
// (the rig of `support/x266a_harness.dart`). The history case uses the rig
// of `support/x91_harness.dart`, which takes a ruleset.
//
// Re-run one case from packages/ludo_server with
// `dart test test/c801_name_filter_test.dart -n '<test name>'`.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/c700_harness.dart' show C700Client;
import 'support/test_install.dart';
import 'support/x266a2_harness.dart';
import 'support/x91_harness.dart' show X91Rig;

const String _file = 'test/c801_name_filter_test.dart';

/// A name the chat filter blocks.
const String _rude = 'fuck boy';

/// A second one, in Arabic script.
const String _rudeAr = 'شرموطة';

String _repro(String scenario) => '[$scenario] seed=$rigSeed. Reproduce: cd '
    'packages/ludo_server && flock /tmp/ludo-suite.lock dart test $_file '
    '-n "$scenario"';

/// Names that pass unchanged (section 58 rules 2 and 3).
const List<String> _ordinary = <String>[
  'Nik', 'Nikita', 'Assad', 'Hassan', 'Dickson', 'Hancock', 'Kosta', 'Qusai', //
  'Ayman', 'Zebari', 'قصي', 'كسرى', 'الكسواني', 'الزعبي', 'زبيدة', 'تيسير',
  'خراساني', 'Ahmad', 'Mohamad', 'Sara', 'Lina', 'Omar', 'Ali', 'Fatima',
  'Layla', 'Noor', 'Rami', 'Samer', 'Kareem', 'Youssef', 'Mariam', 'Huda',
  'John', 'Mary', 'James', 'Emma', 'Olivia', 'Lucas', 'Sofia', 'Maria', 'Ivan',
  'Olga', 'Chen', 'Priya', 'Arjun', 'Kenji', 'Amara', 'Cassandra', 'Sussex',
  'Classic Sam', 'Scunthorpe', 'Essam', 'Anas', 'Tariq', 'Jad', 'Ghassan',
  'Bassel', 'Dana', 'Rasha', 'Wael', 'Ziad', 'Maher', 'Nabil', 'أحمد', 'محمد',
  'سارة', 'لينا', 'عمر', 'علي', 'فاطمة', 'ليلى', 'نور', 'رامي', 'سامر',
  'كريم', 'يوسف', 'مريم', 'هدى', 'Nassim', 'Shadi', 'Abu Ali', 'Um Omar',
  'عبدالله', 'Player',
  // Order 806: near a hate or staff name, and somebody's own.
  'Nazih', 'Nazik', 'Nazira', 'Nazia', 'Nazli', 'نزيه', 'نازك', 'نازية',
  'Admir', 'Adnan', 'Amin', 'Yasmin', 'Badminton', 'أمين', 'إدمون', 'Isis',
  'Osama', 'Saddam', 'Hitesh', 'Modar', 'مشرف', 'المشرف', 'Stafford', 'Ludo',
  'Ludo King', 'Support Ali', 'Ali System', 'Fair', 'Daisha', 'Sami 1988',
];

/// The allowed list of rule 3, alone, inside a full name, in other cases.
const List<String> _allowed = <String>[
  'Zoubi', 'Alzoubi', 'Zobi', 'Zibi', 'Cumming', 'زامل', 'الزامل', //
  'zoubi', 'ZOUBI', 'cUmMiNg', 'Ahmad Zoubi', 'Zoubi Ahmad', 'Sara Alzoubi',
  'Omar Zobi', 'Rami Zibi', 'John Cumming', 'سامر الزامل', 'زامل العلي',
  'Zoubi Zibi',
  // Order 805: the other spellings of the same family name.
  'Zubi', 'Al Zubi', 'Al-Zubi', 'Zubi Ahmad', 'ZUBI', 'Zubie', 'Zubbi',
  'Zoobi', 'Al Zoobi', 'Zoobie', 'Zoubie', 'Zoubbi', 'Zobie', 'Zobbi',
  'El Zubi', 'Az Zubi', 'Alzubi', "Zu'bi", "Al-Zu'bi",
  // Digits at the end of an allowed word.
  'Zoubi1', 'Zoubi99', 'Zubi7', 'Cumming99', 'Zubi1 Ahmad', 'Zoubi_99',
  'Zubi٩٩', 'Zubi١', 'الزامل7',
];

final Map<String, String> _blocked = <String, String>{
  'English': 'fuck',
  'English, mixed case': 'FuCk YoU',
  'English inside a full name': 'Ahmad bitch',
  'spaced letters': 'f u c k',
  'Arabic': 'كس امك',
  'Arabic, one word': 'شرموطة',
  'Arabic spaced letters': 'ك.س.ا.م.ك',
  'arabizi': 'kos omak',
  'arabizi word': 'sharmouta',
  'arabizi with a digit': '3arsa',
  'allowed word beside a blocked one': 'Zoubi fuck',
  'allowed Arabic word beside a blocked one': 'الزامل شرموطة',
  'blocked word before an allowed one': 'fuck Cumming',
  // Order 805.
  'allowed spelling beside a blocked word': 'Zubi fuck',
  'allowed word with digits beside a blocked one': 'Zoubi99 fuck',
  'blocked word with digits at its end': 'fuck99',
  'digits alone do not clear a blocked word': 'sharmouta1',
  'digits inside an allowed word are not dropped': 'Zub1i',
  'an insult that is also a name, Dick': 'Dick',
  'an insult that is also a name, Khara': 'Khara',
  'an insult that is also a name, Kos': 'Kos Omar',
  'an insult that is also a name, Tiz': 'Tiz',
  // Order 806.
  for (final String name in _reserved) 'reserved, $name': name,
};

/// Section 58 rule 8: hate names and staff names.
const List<String> _reserved = <String>[
  // A whole word anywhere.
  'Hitler', 'hitlar', 'Adolf Hitler', 'HITLER', 'Nazi', 'Nazis', 'Neonazi', //
  'Nazi Karimi', 'Daesh', 'Daech', 'Admin', 'Admins', 'Administrator',
  'Moderator', 'Admin Ahmad', 'Ahmad Admin', 'Ludo Moderator', 'هتلر', 'نازي',
  'النازي', 'داعش', 'داعشي', 'الداعشي', 'ادمن', 'الأدمن', 'أدمين',
  'الادمين', 'أدمن اللعبة',
  // Digits after the word, and digits for letters.
  'Hitler88', 'Admin1', 'Admin_1', 'ادمن٢', 'H1tler', 'Adm1n', '4dmin',
  'Hitl3r 88', 'Adm1n1',
  // Look-alike letters, accents, invisible characters, letters apart.
  'Аdmin', 'Ádmin', 'Ad\u200Bmin', 'A d m i n', 'H.i.t.l.e.r', 'Neo-Nazi',
  // Anywhere in the letters.
  'ProveFair', 'Prove Fair', 'prove.fair', 'ProveFair Team', 'Pr0veFair',
  'The ProveFair App', 'Ludo RNG', 'LudoRNG', 'Ludo-RNG Official',
  // Only as the whole name.
  'Support', 'Support Team', 'Staff', 'System', 'Ludo Support', 'Ludo Staff',
  'Ludo Team', 'Ludo Official', 'Support 24', 'Supp0rt', 'الدعم', 'الدعم الفني',
  'فريق الدعم', 'الإدارة', 'الادارة', 'إدارة اللعبة',
];

// --- the rig ----------------------------------------------------------------

Map<String, Object?> _d(Map<String, Object?> frame) =>
    frame['d']! as Map<String, Object?>;

List<Map<String, Object?>> _maps(Object? list) => <Map<String, Object?>>[
      for (final Object? e in list! as List<Object?>)
        e! as Map<String, Object?>,
    ];

/// Seat number to shown name, from a `room` frame.
Map<int, String> _seatNames(Map<String, Object?> room) => <int, String>{
      for (final Map<String, Object?> s in _maps(_d(room)['seats']))
        if (s['name'] != null) s['seat']! as int: s['name']! as String,
    };

class _Player {
  _Player(this.wire, this.install);

  final AdminWire wire;
  final String install;
}

Future<_Player> _socket(AdminRig rig) async =>
    _Player(await rig.openWire(), freshTestInstall());

class _Hosted {
  _Hosted(this.host, this.room);

  final _Player host;
  final Map<String, Object?> room;

  String get code => _d(room)['code']! as String;
  String get linkId => _d(room)['link_id']! as String;
}

Future<_Hosted> _create(
  AdminRig rig,
  String name, {
  int players = 4,
  String? accountKey,
}) async {
  final _Player host = await _socket(rig);
  host.wire.send('create_room', <String, Object?>{
    'name': name,
    'players': players,
    'install': host.install,
    if (accountKey != null) 'account_key': accountKey,
  });
  await host.wire.untilType('seat_assigned');
  final Map<String, Object?> room = await host.wire.untilType('room');
  await host.wire.sync();
  return _Hosted(host, room);
}

/// Joins by code (or by link) and returns the socket, its seat and the
/// joiner's snapshot.
Future<(_Player, int, Map<String, Object?>)> _join(
  AdminRig rig,
  _Hosted h,
  String name, {
  bool byLink = false,
}) async {
  final _Player p = await _socket(rig);
  p.wire.send('join_room', <String, Object?>{
    if (byLink) 'link': h.linkId else 'code': h.code,
    'name': name,
    'install': p.install,
  });
  final Map<String, Object?> seat = await p.wire.untilType('seat_assigned');
  final Map<String, Object?> room = await p.wire.untilType('room');
  return (p, _d(seat)['seat']! as int, room);
}

/// A fresh snapshot for [p], who must be the host.
Future<Map<String, Object?>> _hostSnapshot(_Player p) async {
  p.wire.send('set_guest_approval', <String, Object?>{'enabled': false});
  return p.wire.untilType('room');
}

// --- the panel --------------------------------------------------------------

/// Signs the admin in and posts the settings form with [fields].
Future<Res> _postSettings(AdminRig rig, Map<String, String> fields) async {
  final AdminSession session = await rig.login();
  final String t = await rig.writeToken(session);
  return rig.post(
    '/admin/settings',
    <String, String>{'t': t, ...fields},
    session: session,
  );
}

Future<void> _setBlocked(
  AdminRig rig,
  String scenario,
  List<String> names,
) async {
  final Res res = await _postSettings(
    rig,
    <String, String>{'blocked_names': names.join('\r\n')},
  );
  expect(
    res.status,
    303,
    reason: '${_repro(scenario)}: the settings form with blocked_names=$names '
        'must be accepted with 303; got ${res.shown}',
  );
}

List<Object?>? _storedList(AdminRig rig) {
  final String? text = rig.dirState().settingsText;
  if (text == null) {
    return null;
  }
  return (jsonDecode(text) as Map<String, Object?>)['blocked_names']
      as List<Object?>?;
}

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#47;', '/')
    .replaceAll('&amp;', '&');

/// The raw inside of the `blocked_names` text area of the settings page.
Future<String> _textArea(AdminRig rig, String scenario) async {
  final AdminSession session = await rig.login();
  final Res page = await rig.get('/admin/settings', session: session);
  final Match? m = RegExp(
    r'<textarea\b[^>]*\bname="blocked_names"[^>]*>(.*?)</textarea>',
    dotAll: true,
  ).firstMatch(page.body);
  if (m == null) {
    fail('${_repro(scenario)}: the settings page must carry a text area named '
        'blocked_names; got ${page.shown}');
  }
  return m.group(1)!;
}

Future<List<String>> _pageList(AdminRig rig, String scenario) async => <String>[
      for (final String line
          in _unescape(await _textArea(rig, scenario)).split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];

// --- accounts ---------------------------------------------------------------

class _Acct {
  _Acct(this.sub, this.key);

  final String sub;
  final String key;

  String get hash => accountHashOf(sub);
  Map<String, String> get auth => <String, String>{
        'authorization': 'Bearer $key',
      };
}

Future<Map<String, Object?>> _json(
  AdminRig rig,
  String scenario,
  String method,
  String path, {
  Object? body,
  _Acct? as,
}) async {
  final Res res = await rig.request(
    method,
    path,
    body: body == null ? null : jsonEncode(body),
    headers: <String, String>{
      if (body != null) 'content-type': 'application/json',
      ...?as?.auth,
    },
  );
  expect(
    res.status,
    200,
    reason: '${_repro(scenario)}: $method $path must answer 200; got '
        '${res.shown}',
  );
  return jsonDecode(res.body) as Map<String, Object?>;
}

/// Signs [sub] in with the Google name [name]; returns the account and the
/// answer.
Future<(_Acct, Map<String, Object?>)> _signIn(
  AdminRig rig,
  String scenario,
  String sub,
  String name,
) async {
  final Map<String, Object?> answer = await _json(
    rig,
    scenario,
    'POST',
    '/auth/google',
    body: <String, Object?>{'id_token': rig.tokenFor(sub, name: name)},
  );
  return (_Acct(sub, answer['account_key']! as String), answer);
}

AccountStore _store(AdminRig rig) =>
    AccountStore(dir: rig.accountDir, salt: rigSalt, clock: rig.clock);

/// One finished game in the account of [who], as written before this change.
void _record(AdminRig rig, _Acct who, List<String> opponents) {
  _store(rig).recordGame(
    who.hash,
    atMs: rig.clock.now.millisecondsSinceEpoch,
    seats: opponents.length + 1,
    won: true,
    humanOpponents: opponents.length,
    verifyUrl: '',
    opponents: <({String name, bool friend})>[
      for (final String n in opponents) (name: n, friend: false),
    ],
  );
}

Map<String, Object?> _accountFile(AdminRig rig, _Acct a) =>
    jsonDecode(File('${rig.accountDir.path}/${a.hash}').readAsStringSync())
        as Map<String, Object?>;

/// Every account name another player can be shown, as [viewer] reads them,
/// with [other] already a friend of [viewer] and both in this week's league.
Future<Map<String, Object?>> _namesSeen(
  AdminRig rig,
  String scenario,
  _Acct viewer,
  _Acct other,
) async {
  final Map<String, Object?> mine =
      await _json(rig, scenario, 'GET', '/account/profile', as: viewer);
  final Map<String, Object?> theirs =
      await _json(rig, scenario, 'GET', '/account/profile', as: other);
  final Map<String, Object?> added = await _json(
      rig, scenario, 'POST', '/account/friends/add',
      body: <String, Object?>{'code': theirs['friend_code']}, as: viewer);
  final Map<String, Object?> friends =
      await _json(rig, scenario, 'GET', '/account/friends', as: viewer);
  final Map<String, Object?> league =
      await _json(rig, scenario, 'GET', '/account/league', as: viewer);
  return <String, Object?>{
    'their profile': theirs['name'],
    'opponents in my history': <Object?>[
      for (final Map<String, Object?> e in _maps(mine['history']))
        for (final Map<String, Object?> o in _maps(e['opponents'])) o['name'],
    ],
    'friends/add': (added['friend']! as Map<String, Object?>)['name'],
    'friends': <Object?>[
      for (final Map<String, Object?> f in _maps(friends['friends'])) f['name'],
    ],
    'league': <Object?>[
      for (final Map<String, Object?> r in _maps(league['rows'])) r['name'],
    ]..sort((Object? a, Object? b) => '$a'.compareTo('$b')),
  };
}

Map<String, Object?> _expectedNames(String other, String viewer) =>
    <String, Object?>{
      'their profile': other,
      'opponents in my history': <Object?>[other],
      'friends/add': other,
      'friends': <Object?>[other],
      'league': <Object?>[other, viewer]
        ..sort((Object? a, Object? b) => '$a'.compareTo('$b')),
    };

void main() {
  final List<AdminRig> rigs = <AdminRig>[];

  tearDown(() async {
    for (final AdminRig r in rigs.reversed) {
      await r.close();
    }
    rigs.clear();
  });

  Future<AdminRig> start(
    String scenario, {
    Directory? adminDir,
    String? settingsJson,
  }) async {
    final AdminRig rig = await AdminRig.start(
      scenario,
      adminDir: adminDir,
      settingsJson: settingsJson,
    );
    rigs.add(rig);
    return rig;
  }

  group('58 rules 1 to 3: shownName', () {
    test('the neutral name is Player', () {
      expect(neutralName, 'Player');
    });

    test('ordinary names pass unchanged', () {
      expect(_ordinary.length, greaterThanOrEqualTo(60));
      final Map<String, String> changed = <String, String>{
        for (final String n in _ordinary)
          if (shownName(n) != n) n: shownName(n),
      };
      expect(changed, isEmpty,
          reason: 'expected every name unchanged; these were replaced: '
              '$changed. ${_repro('ordinary names pass unchanged')}');
    });

    test('allowed family names pass, alone and in a full name', () {
      final Map<String, String> changed = <String, String>{
        for (final String n in _allowed)
          if (shownName(n) != n) n: shownName(n),
      };
      expect(changed, isEmpty,
          reason: 'rule 3: expected unchanged, got $changed. '
              '${_repro('allowed family names pass, alone and in a full name')}');
    });

    for (final MapEntry<String, String> c in _blocked.entries) {
      test('blocked: ${c.key}', () {
        expect(shownName(c.value), 'Player',
            reason: 'shownName("${c.value}") must be Player. '
                '${_repro('blocked: ${c.key}')}');
      });
    }

    test('the empty name stays empty', () {
      expect(shownName(''), '');
      expect(shownName('', blocked: <String>{nameKey('Sam')}), '');
    });

    test('nameKey trims, joins runs of whitespace and lower-cases', () {
      expect(nameKey('  Zed \t\t PERSON  '), 'zed person');
      expect(nameKey('Zed\u00a0 Person'), 'zed person');
      expect(nameKey('سامر   علي'), 'سامر علي');
      expect(nameKey('   '), '');
    });

    test('admin list: case and inner spaces do not matter', () {
      final Set<String> list = <String>{nameKey('Zed Person')};
      for (final String n in <String>[
        'Zed Person',
        'zed person',
        'ZED PERSON',
        '  Zed    Person ',
      ]) {
        expect(shownName(n, blocked: list), 'Player',
            reason: '"$n" with list $list. '
                '${_repro('admin list: case and inner spaces do not matter')}');
      }
    });

    test('admin list: the whole name only', () {
      final Set<String> list = <String>{nameKey('Zed'), nameKey('Ann Lee')};
      for (final String n in <String>[
        'Zedd',
        'Zed Person',
        'Big Zed',
        'Ann',
        'Lee',
        'Ann Leeds',
        'AnnLee',
      ]) {
        expect(shownName(n, blocked: list), n,
            reason: '"$n" only contains or resembles an entry of $list. '
                '${_repro('admin list: the whole name only')}');
      }
    });

    test('nameKey drops invisible format characters', () {
      for (final String c in <String>[
        '\u200b', '\u200c', '\u200d', '\u200e', '\u200f', '\u202a', '\u202e', //
        '\u2060', '\u2066', '\u2069', '\ufeff', '\u00ad', '\u061c',
      ]) {
        final String code = 'U+${c.runes.first.toRadixString(16)}';
        expect(nameKey('Ze${c}d Person'), 'zed person', reason: code);
        expect(nameKey('${c}Zed Person$c'), 'zed person', reason: code);
        expect(nameKey('Zed $c Person'), 'zed person', reason: code);
        expect(nameKey('$c Zed Person $c'), 'zed person', reason: code);
      }
      expect(nameKey('\u200b'), '');
    });

    test('admin list: an invisible character does not dodge it', () {
      final Set<String> list = <String>{nameKey('Zed Person')};
      for (final String n in <String>[
        'Zed\u200b Person',
        'Z\u200ded Person',
        'Zed Person\u2060',
        'Zed \ufeffPerson',
      ]) {
        expect(shownName(n, blocked: list), 'Player', reason: '"$n"');
      }
      expect(
        shownName('Zed Person', blocked: <String>{nameKey('Zed\u200b Person')}),
        'Player',
        reason: 'the invisible character is in the entry itself',
      );
      expect(shownName('Sa\u200bm', blocked: list), 'Sa\u200bm',
          reason: 'only the comparison drops it, the name is unchanged');
    });

    test('admin list beats an allowed spelling with digits', () {
      expect(
          shownName('Zubi99', blocked: <String>{nameKey('zubi99')}), 'Player');
      expect(shownName('Zubi99', blocked: <String>{nameKey('zubi')}), 'Zubi99',
          reason: 'digits are dropped for the allowed list only');
    });

    test('admin list beats the allowed list', () {
      final Set<String> list = <String>{nameKey('zoubi'), nameKey('زامل')};
      expect(shownName('Zoubi', blocked: list), 'Player');
      expect(shownName('زامل', blocked: list), 'Player');
      expect(shownName('Ahmad Zoubi', blocked: list), 'Ahmad Zoubi',
          reason: 'the list is checked on the whole name');
    });
  });

  group('58 rule 5: seats on the wire', () {
    for (final bool byLink in <bool>[false, true]) {
      final String how = byLink ? 'link' : 'code';
      final String scenario = 'create and join by $how with blocked names';
      test(scenario, () async {
        final AdminRig rig = await start(scenario);
        final _Hosted h = await _create(rig, _rude);
        expect(_seatNames(h.room), <int, String>{0: 'Player'},
            reason: 'create_room "$_rude": the host snapshot. '
                '${_repro(scenario)}');

        final (_Player guest, int seat, Map<String, Object?> room) =
            await _join(rig, h, _rudeAr, byLink: byLink);
        final Map<int, String> want = <int, String>{
          0: 'Player',
          seat: 'Player'
        };
        expect(_seatNames(room), want,
            reason: 'join by $how: the joiner snapshot. ${_repro(scenario)}');
        final Map<String, Object?> joined =
            await h.host.wire.untilType('player_joined');
        expect(_d(joined)['name'], 'Player',
            reason: 'join by $how: player_joined to the host, got $joined. '
                '${_repro(scenario)}');
        final Map<String, Object?> again = await _hostSnapshot(h.host);
        expect(_seatNames(again), want,
            reason: 'the host snapshot after the join. ${_repro(scenario)}');
        await guest.wire.close();
      });
    }

    const String clean = 'control: clean names are unchanged on the wire';
    test(clean, () async {
      final AdminRig rig = await start(clean);
      final _Hosted h = await _create(rig, 'Nikita');
      final (_, int s1, _) = await _join(rig, h, 'Ahmad Zoubi');
      final Map<String, Object?> j1 =
          await h.host.wire.untilType('player_joined');
      final (_, int s2, Map<String, Object?> room) =
          await _join(rig, h, 'قصي', byLink: true);
      expect(_d(j1)['name'], 'Ahmad Zoubi', reason: _repro(clean));
      expect(_seatNames(room),
          <int, String>{0: 'Nikita', s1: 'Ahmad Zoubi', s2: 'قصي'},
          reason: _repro(clean));
    });

    const String pair = 'find_game: two blocked names matched';
    test(pair, () async {
      final AdminRig rig = await start(pair);
      final _Player a = await _socket(rig);
      a.wire.send(
          'find_game', <String, Object?>{'name': _rude, 'install': a.install});
      await a.wire.untilType('queued');
      final _Player b = await _socket(rig);
      b.wire.send('find_game',
          <String, Object?>{'name': _rudeAr, 'install': b.install});
      await a.wire.untilType('seat_assigned');
      final Map<String, Object?> roomA = await a.wire.untilType('room');
      await b.wire.untilType('seat_assigned');
      final Map<String, Object?> roomB = await b.wire.untilType('room');
      final Map<String, Object?> joined =
          await a.wire.untilType('player_joined');
      expect(_seatNames(roomA).values, everyElement('Player'),
          reason: 'head snapshot $roomA. ${_repro(pair)}');
      expect(_d(joined)['name'], 'Player',
          reason: 'player_joined to the head, got $joined. ${_repro(pair)}');
      expect(_seatNames(roomB).values.toList(), <String>['Player', 'Player'],
          reason: 'second snapshot $roomB. ${_repro(pair)}');

      final _Player c = await _socket(rig);
      c.wire.send('find_game',
          <String, Object?>{'name': 'f u c k', 'install': c.install});
      await c.wire.untilType('seat_assigned');
      final Map<String, Object?> roomC = await c.wire.untilType('room');
      expect(_seatNames(roomC).values.toList(),
          <String>['Player', 'Player', 'Player'],
          reason: 'seated at once in the open room. ${_repro(pair)}');
      for (final _Player other in <_Player>[a, b]) {
        final Map<String, Object?> j =
            await other.wire.untilType('player_joined');
        expect(_d(j)['name'], 'Player', reason: '$j. ${_repro(pair)}');
      }
    });

    const String computer = 'play_computer with a blocked name';
    test(computer, () async {
      final AdminRig rig = await start(computer);
      final _Player p = await _socket(rig);
      p.wire.send('play_computer', <String, Object?>{
        'name': _rude,
        'players': 2,
        'install': p.install,
      });
      final Map<String, Object?> seat = await p.wire.untilType('seat_assigned');
      final Map<String, Object?> room = await p.wire.untilType('room');
      expect(_seatNames(room)[_d(seat)['seat']], 'Player',
          reason: 'play_computer is accepted and reads Player; got $room. '
              '${_repro(computer)}');
    });

    const String knock = 'a knock with a blocked name, then accepted';
    test(knock, () async {
      final AdminRig rig = await start(knock);
      final _Hosted h = await _create(rig, 'Nikita');
      h.host.wire
          .send('set_guest_approval', <String, Object?>{'enabled': true});
      await h.host.wire.untilType('room');
      final _Player k = await _socket(rig);
      k.wire.send('join_room', <String, Object?>{
        'code': h.code,
        'name': _rude,
        'install': k.install,
      });
      await k.wire.untilType('knock_pending');
      final Map<String, Object?> push = await h.host.wire.untilType('knock');
      expect(_d(push)['name'], 'Player',
          reason: 'the knock push, got $push. ${_repro(knock)}');
      // Section 31 item 3: the host is pushed `knock` alone, so its snapshot
      // is asked for.
      h.host.wire
          .send('set_guest_approval', <String, Object?>{'enabled': true});
      final Map<String, Object?> withKnock =
          await h.host.wire.untilType('room');
      expect(_maps(_d(withKnock)['knocks']).single['name'], 'Player',
          reason: 'knocks of the host snapshot: $withKnock. ${_repro(knock)}');
      h.host.wire.send('answer_knock', <String, Object?>{
        'knock_id': _d(push)['knock_id'],
        'accept': true,
      });
      await k.wire.untilType('seat_assigned');
      final Map<String, Object?> room = await k.wire.untilType('room');
      expect(_seatNames(room).values.toList(), <String>['Nikita', 'Player'],
          reason: 'the accepted knocker: $room. ${_repro(knock)}');
      final Map<String, Object?> joined =
          await h.host.wire.untilType('player_joined');
      expect(_d(joined)['name'], 'Player', reason: _repro(knock));
    });

    const String refused = 'control: a name section 4 refuses is still '
        'BAD_FIELD';
    test(refused, () async {
      final AdminRig rig = await start(refused);
      final _Hosted h = await _create(rig, 'Nikita');
      final List<String> names = <String>[
        '',
        '   ',
        'fuck fuck fuck fuck fuckk',
        'fuck\u0007',
      ];
      expect(names[2].length, 25);
      for (final String name in names) {
        final Map<String, (String, Map<String, Object?>)> sends =
            <String, (String, Map<String, Object?>)>{
          'create_room': (
            'create_room',
            <String, Object?>{'name': name, 'players': 2}
          ),
          'join_room': (
            'join_room',
            <String, Object?>{'code': h.code, 'name': name}
          ),
          'find_game': ('find_game', <String, Object?>{'name': name}),
          'play_computer': (
            'play_computer',
            <String, Object?>{'name': name, 'players': 2}
          ),
        };
        for (final MapEntry<String, (String, Map<String, Object?>)> s
            in sends.entries) {
          final _Player p = await _socket(rig);
          final String id = p.wire.send(s.value.$1, <String, Object?>{
            ...s.value.$2,
            'install': p.install,
          });
          final Map<String, Object?> res = await p.wire.answerTo(id);
          expect(res['t'] == 'error' ? _d(res)['code'] : res['t'], 'BAD_FIELD',
              reason: '${s.key} with name ${jsonEncode(name)} must be '
                  'BAD_FIELD; got $res. ${_repro(refused)}');
        }
      }
    });

    const String listed = 'admin list acts on the next join, a taken seat '
        'keeps its name';
    test(listed, () async {
      final AdminRig rig = await start(listed);
      final _Hosted h = await _create(rig, 'Zed Person');
      await _setBlocked(rig, listed, <String>['zed person']);
      final (_, int s1, Map<String, Object?> room1) =
          await _join(rig, h, ' ZED   Person ');
      expect(_seatNames(room1), <int, String>{0: 'Zed Person', s1: 'Player'},
          reason: 'seat 0 was taken before the name was listed. '
              '${_repro(listed)}');

      await _setBlocked(rig, listed, <String>[]);
      final (_, int s2, Map<String, Object?> room2) =
          await _join(rig, h, 'Zed Person');
      expect(_seatNames(room2),
          <int, String>{0: 'Zed Person', s1: 'Player', s2: 'Zed Person'},
          reason: 'after the list was cleared. ${_repro(listed)}');
    });

    const String line = 'a name is judged when its player enters the line';
    test(line, () async {
      final AdminRig rig = await start(line);
      await _setBlocked(rig, line, <String>['Zed Person']);
      final _Player a = await _socket(rig);
      a.wire.send('find_game',
          <String, Object?>{'name': 'Zed Person', 'install': a.install});
      await a.wire.untilType('queued');
      await _setBlocked(rig, line, <String>[]);
      final _Player b = await _socket(rig);
      b.wire.send(
          'find_game', <String, Object?>{'name': 'Omar', 'install': b.install});
      await b.wire.untilType('seat_assigned');
      final Map<String, Object?> room = await b.wire.untilType('room');
      expect(_seatNames(room).values.toList(), <String>['Player', 'Omar'],
          reason: 'queued while listed, seated after. ${_repro(line)}');
    });

    const String history = 'the other player\'s history gets the shown name';
    test(history, () async {
      // Ruleset 2026-11: a kick in play ends a two seat game, so it is
      // recorded without playing it out.
      final X91Rig r = X91Rig(ruleset: '2026-11');
      addTearDown(r.dispose);
      await r.boot();
      final String key = await r.keyFor('h1', name: 'Host Account');
      final C700Client host = await r.open('host');
      host.send('create_room', <String, Object?>{
        'name': 'Nikita',
        'players': 2,
        'install': r.freshInstall('host'),
        'account_key': key,
      });
      final Map<String, Object?> room = await host.untilType('room');
      final C700Client guest = await r.open('guest');
      guest.send('join_room', <String, Object?>{
        'code': _d(room)['code'],
        'name': _rude,
        'install': r.freshInstall('guest'),
      });
      final int seat =
          _d(await guest.untilType('seat_assigned'))['seat']! as int;
      await host.untilType('player_joined');
      host.send('start_game', <String, Object?>{});
      await host.untilType('turn');
      host.send('kick', <String, Object?>{'seat': seat});
      await host.untilType('game_over');
      // The entry is written around game_over; the round trip orders the read.
      host.send('ping', <String, Object?>{});
      await host.untilType('pong');
      final List<Map<String, Object?>> entries =
          _maps(r.accountJson('h1')['history']);
      expect(entries, hasLength(1),
          reason: 'one history entry for the host. ${_repro(history)}');
      expect(_maps(entries.single['opponents']).single['name'], 'Player',
          reason: 'stored entry ${entries.single}. ${_repro(history)}');
    });
  });

  group('58 rule 6: accounts', () {
    const String google = 'a blocked Google name reads Player in every answer';
    test(google, () async {
      final AdminRig rig = await start(google);
      final (_Acct bad, Map<String, Object?> auth) =
          await _signIn(rig, google, 'bad1', _rude);
      expect(auth['name'], 'Player',
          reason: 'POST /auth/google, got ${auth['name']}. ${_repro(google)}');
      final (_Acct me, _) = await _signIn(rig, google, 'me1', 'Nikita');
      _record(rig, me, <String>[_rudeAr]);
      _record(rig, bad, <String>['Nikita']);

      final Map<String, Object?> seen = await _namesSeen(rig, google, me, bad);
      expect(seen, _expectedNames('Player', 'Nikita'), reason: _repro(google));

      expect(_accountFile(rig, bad)['name'], _rude,
          reason: 'the account file keeps the Google name. ${_repro(google)}');
      final Map<String, Object?> entry =
          _maps(_accountFile(rig, me)['history']).single;
      expect(_maps(entry['opponents']).single['name'], _rudeAr,
          reason: 'replaced on read, not rewritten. ${_repro(google)}');
    });

    const String control = 'control: clean account names are unchanged';
    test(control, () async {
      final AdminRig rig = await start(control);
      final (_Acct other, Map<String, Object?> auth) =
          await _signIn(rig, control, 'o2', 'Ahmad Zoubi');
      expect(auth['name'], 'Ahmad Zoubi', reason: _repro(control));
      final (_Acct me, _) = await _signIn(rig, control, 'me2', 'Nikita');
      _record(rig, me, <String>['Ahmad Zoubi']);
      _record(rig, other, <String>['Nikita']);
      expect(await _namesSeen(rig, control, me, other),
          _expectedNames('Ahmad Zoubi', 'Nikita'),
          reason: _repro(control));
    });

    const String toggle = 'the admin list hides an account name and removing '
        'it brings the name back';
    test(toggle, () async {
      final AdminRig rig = await start(toggle);
      final (_Acct other, _) = await _signIn(rig, toggle, 'o3', 'Zed Person');
      final (_Acct me, _) = await _signIn(rig, toggle, 'me3', 'Nikita');
      _record(rig, me, <String>['Zed Person']);
      _record(rig, other, <String>['Nikita']);
      expect(await _namesSeen(rig, toggle, me, other),
          _expectedNames('Zed Person', 'Nikita'),
          reason: 'before listing. ${_repro(toggle)}');

      await _setBlocked(rig, toggle, <String>['zed  person']);
      rig.clock.advance(leagueCacheLife);
      final (_, Map<String, Object?> listed) =
          await _signIn(rig, toggle, 'o3', 'Zed Person');
      expect(listed['name'], 'Player', reason: 'auth. ${_repro(toggle)}');
      expect(await _namesSeen(rig, toggle, me, other),
          _expectedNames('Player', 'Nikita'),
          reason: 'listed. ${_repro(toggle)}');
      expect(_accountFile(rig, other)['name'], 'Zed Person',
          reason: _repro(toggle));

      await _setBlocked(rig, toggle, <String>[]);
      rig.clock.advance(leagueCacheLife);
      expect(await _namesSeen(rig, toggle, me, other),
          _expectedNames('Zed Person', 'Nikita'),
          reason: 'removed from the list. ${_repro(toggle)}');
    });
  });

  group('58 rule 4: the admin list', () {
    const String roundTrip = 'write, read back escaped, clear';
    test(roundTrip, () async {
      final AdminRig rig = await start(roundTrip);
      const List<String> names = <String>[
        'Zed Person',
        '</textarea><b>&"x\'',
        'سامر علي',
      ];
      await _setBlocked(rig, roundTrip, names);
      expect(_storedList(rig), names, reason: _repro(roundTrip));
      final String raw = await _textArea(rig, roundTrip);
      expect(raw, isNot(contains('<')),
          reason: 'the names must be escaped in the page: $raw. '
              '${_repro(roundTrip)}');
      expect(await _pageList(rig, roundTrip), names, reason: _repro(roundTrip));

      await _setBlocked(rig, roundTrip, <String>[]);
      expect(_storedList(rig) ?? <Object?>[], isEmpty,
          reason: 'an empty field clears the list. ${_repro(roundTrip)}');
      expect(await _pageList(rig, roundTrip), isEmpty,
          reason: _repro(roundTrip));
    });

    const String absent = 'a form without the field leaves the list alone';
    test(absent, () async {
      final AdminRig rig = await start(absent);
      await _setBlocked(rig, absent, <String>['Zed Person']);
      final Res res = await _postSettings(rig, <String, String>{'chat': 'off'});
      expect(res.status, 303, reason: '${res.shown}. ${_repro(absent)}');
      expect(_storedList(rig), <String>['Zed Person'], reason: _repro(absent));
      expect(await _pageList(rig, absent), <String>['Zed Person'],
          reason: _repro(absent));
    });

    const String limits = '101 names or a 41 character name are 400 and '
        'nothing changes';
    test(limits, () async {
      final AdminRig rig = await start(limits);
      await _setBlocked(rig, limits, <String>['a' * 40, 'b']);
      final Map<String, String> bad = <String, String>{
        '101 names': <String>[for (int i = 0; i < 101; i++) 'n$i'].join('\n'),
        'a 41 character name': 'ok\n${'a' * 41}',
        'a 41 letter Arabic name': 'ب' * 41,
      };
      for (final MapEntry<String, String> c in bad.entries) {
        for (final Map<String, String> extra in <Map<String, String>>[
          <String, String>{},
          <String, String>{'chat': 'off'},
        ]) {
          final AdminSession session = await rig.login();
          final String t = await rig.writeToken(session);
          final DirState before = rig.dirState();
          final Res res = await rig.post(
            '/admin/settings',
            <String, String>{'t': t, 'blocked_names': c.value, ...extra},
            session: session,
          );
          expect(res.status, 400,
              reason: '${c.key} with $extra: expected 400, got ${res.shown}. '
                  '${_repro(limits)}');
          final DirState after = rig.dirState();
          expect(after.settingsText, before.settingsText,
              reason: '${c.key}: settings changed. ${_repro(limits)}');
          expect(
              after.auditLines
                  .where((String l) => !l.contains('"event"'))
                  .length,
              before.auditLines
                  .where((String l) => !l.contains('"event"'))
                  .length,
              reason: '${c.key}: an audit line was added. ${_repro(limits)}');
        }
      }
      expect(await _pageList(rig, limits), <String>['a' * 40, 'b'],
          reason: _repro(limits));
    });

    const String trimmed = 'lines are trimmed, empty ones dropped, duplicates '
        'keep the first spelling';
    test(trimmed, () async {
      final AdminRig rig = await start(trimmed);
      await _setBlocked(rig, trimmed, <String>[
        '  Zed Person  ',
        '',
        'zed    PERSON',
        '   ',
        'ZED PERSON',
        'Other',
        'other ',
      ]);
      expect(_storedList(rig), unorderedEquals(<String>['Zed Person', 'Other']),
          reason: _repro(trimmed));
    });

    const String full = '100 names of 40 Arabic letters fit in the form';
    test(full, () async {
      final AdminRig rig = await start(full);
      const String letters = 'ابتثجحخدذر';
      final List<String> names = <String>[
        for (int i = 0; i < 100; i++)
          '${'م' * 38}${letters[i ~/ 10]}${letters[i % 10]}',
      ];
      expect(names.toSet().length, 100);
      expect(names.every((String n) => n.length == 40), isTrue);
      await _setBlocked(rig, full, <String>['', ...names, '']);
      expect(_storedList(rig), names, reason: _repro(full));
    });

    const String restart = 'the list survives a restart';
    test(restart, () async {
      final AdminRig first = await start(restart);
      await _setBlocked(first, restart, <String>['Zed Person']);
      final AdminRig second = await start(restart, adminDir: first.adminDir);
      expect(await _pageList(second, restart), <String>['Zed Person'],
          reason: _repro(restart));
      final _Hosted h = await _create(second, 'zed person');
      expect(_seatNames(h.room), <int, String>{0: 'Player'},
          reason: _repro(restart));
    });

    const Map<String, String> shapes = <String, String>{
      'a string': '{"blocked_names":"Zed Person","chat":"off"}',
      'a list with a number': '{"blocked_names":["Zed Person",7],'
          '"chat":"off"}',
      'an object': '{"blocked_names":{},"chat":"off"}',
      'null': '{"blocked_names":null,"chat":"off"}',
    };
    for (final MapEntry<String, String> s in shapes.entries) {
      final String scenario = 'bad shape in the file (${s.key}) sets it aside';
      test(scenario, () async {
        final AdminRig rig = await start(scenario, settingsJson: s.value);
        final List<String> files = <String>[
          for (final FileSystemEntity e in rig.adminDir.listSync())
            e.uri.pathSegments.last,
        ];
        expect(files.where((String f) => f.startsWith('settings.json.bad-')),
            hasLength(1),
            reason: '${s.value} must be set aside; directory holds $files. '
                '${_repro(scenario)}');
        expect((await rig.notice())['chat'], isTrue,
            reason: 'the server starts on defaults. ${_repro(scenario)}');
        final _Hosted h = await _create(rig, 'Zed Person');
        expect(_seatNames(h.room), <int, String>{0: 'Zed Person'},
            reason: _repro(scenario));
      });
    }

    const String audit = 'the audit line has both lists, the log has counts '
        'and no name';
    test(audit, () async {
      final AdminRig rig = await start(audit);
      const List<String> one = <String>['Qqalpha', 'Qqbravo'];
      const List<String> two = <String>[
        'Qqalpha',
        'Qqcharlie',
        'Qqdelta',
        'Qqecho',
        'Qqfoxtrot',
      ];
      await _setBlocked(rig, audit, one);
      final int logged = rig.printed.length;
      await _setBlocked(rig, audit, two);
      final List<Map<String, Object?>> lines = <Map<String, Object?>>[
        for (final String l in rig.dirState().auditLines)
          if ((jsonDecode(l) as Map<String, Object?>)['key'] == 'blocked_names')
            jsonDecode(l) as Map<String, Object?>,
      ];
      expect(lines, hasLength(2), reason: _repro(audit));
      expect(lines.first['before'], isEmpty, reason: _repro(audit));
      expect(lines.first['after'], one, reason: _repro(audit));
      expect(lines.last['before'], one, reason: _repro(audit));
      expect(lines.last['after'], two, reason: _repro(audit));

      final List<String> log = rig.printed
          .sublist(logged)
          .where((String l) => l.contains('blocked_names'))
          .toList();
      expect(log, hasLength(1),
          reason: 'one log line for the change; printed ${rig.printed}. '
              '${_repro(audit)}');
      expect(log.single, matches(RegExp(r'\b2\b')), reason: _repro(audit));
      expect(log.single, matches(RegExp(r'\b5\b')), reason: _repro(audit));
      for (final String line in rig.printed) {
        expect(line.toLowerCase(), isNot(contains('qq')),
            reason: 'a log line carries a listed name: $line. '
                '${_repro(audit)}');
      }
    });

    const String rollback = 'a failed audit write rolls the list back';
    test(rollback, () async {
      final AdminRig rig = await start(rollback);
      await _setBlocked(rig, rollback, <String>['Zed Person']);
      final AdminSession session = await rig.login();
      final String t = await rig.writeToken(session);
      final String? before = rig.dirState().settingsText;
      final File log = File('${rig.adminDir.path}/audit.jsonl')..deleteSync();
      Directory(log.path).createSync();

      final Res res = await rig.post(
        '/admin/settings',
        <String, String>{'t': t, 'blocked_names': 'Other Person'},
        session: session,
      );
      expect(res.status, 500, reason: '${res.shown}. ${_repro(rollback)}');
      expect(rig.dirState().settingsText, before, reason: _repro(rollback));
      final _Hosted h = await _create(rig, 'Other Person');
      expect(_seatNames(h.room), <int, String>{0: 'Other Person'},
          reason: 'the new name must not be in force. ${_repro(rollback)}');
      final (_, int seat, Map<String, Object?> room) =
          await _join(rig, h, 'Zed Person');
      expect(_seatNames(room)[seat], 'Player',
          reason: 'the old list must still be in force. ${_repro(rollback)}');
    });
  });

  group('58 rule 7: the rules page', () {
    test('dated 2026-12-31', () {
      expect(rulesLastUpdated, '2026-12-31');
    });

    for (final String language in <String>['en', 'ar']) {
      test('$language: Player is named under Names', () {
        final String html = buildRulesPageHtml(language: language);
        final Match? section = RegExp(
          r'<h2 id="names">(.*?)(?=<h2|</main|</body)',
          dotAll: true,
        ).firstMatch(html);
        expect(section, isNotNull, reason: 'no Names section in $html');
        expect(section!.group(1), matches(RegExp(r'\bPlayer\b')),
            reason: '$language Names section: ${section.group(1)}');
        expect(html, contains('2026-12-31'));
      });
    }
  });
}
