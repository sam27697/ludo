// Proof for docs/PROTOCOL.md section 51.3 (order X308): the weekly league.
// Week keys and boundaries in UTC, the league of a level, the weekly totals
// the store keeps beside the section 44.5 points (which do not change), the
// ranking and its tie-break, the `GET /account/league` answer, its cache, the
// previous week, and its auth.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/x308_harness.dart';

const String _file = 'x308_league_test.dart';

/// Wednesday 2026-12-23 12:00 UTC, inside ISO week 2026-W52.
final DateTime _wednesday = DateTime.utc(2026, 12, 23, 12);

int _ms(DateTime at) => at.millisecondsSinceEpoch;

/// One finished game for [hash] in the store, as section 44.6 records it.
int _game(
  AccountStore store,
  String hash,
  DateTime at, {
  required bool won,
  int humans = 1,
}) =>
    store.recordGame(
      hash,
      atMs: _ms(at),
      seats: humans + 1,
      won: won,
      humanOpponents: humans,
      verifyUrl: '',
      opponents: <({String name, bool friend})>[
        for (int i = 0; i < humans; i++) (name: 'Opponent $i', friend: false),
      ],
    );

void main() {
  group('51.3 item 1: the week', () {
    final Map<DateTime, String> keys = <DateTime, String>{
      DateTime.utc(2026, 12, 27, 23, 59, 59): '2026-W52',
      DateTime.utc(2026, 12, 28): '2026-W53',
      DateTime.utc(2026, 12, 21): '2026-W52',
      DateTime.utc(2027, 1, 3, 23, 59, 59, 999): '2026-W53',
      DateTime.utc(2027, 1, 4): '2027-W01',
      DateTime.utc(2021, 1, 3, 12): '2020-W53',
      DateTime.utc(2024, 12, 30): '2025-W01',
      DateTime.utc(2026, 1, 1): '2026-W01',
    };
    keys.forEach((DateTime at, String key) {
      test('${at.toIso8601String()} is $key', () {
        expect(weekKeyOf(at), key, reason: x308Repro(_file, key));
      });
    });

    test('Sunday 23:59:59 and Monday 00:00 UTC are different weeks', () {
      final DateTime sunday = DateTime.utc(2026, 12, 27, 23, 59, 59);
      final DateTime monday = DateTime.utc(2026, 12, 28);
      expect(weekStartOf(sunday), DateTime.utc(2026, 12, 21));
      expect(weekStartOf(monday), monday);
      expect(weekKeyOf(sunday), isNot(weekKeyOf(monday)));
      expect(previousWeekKeyOf(monday), weekKeyOf(sunday));
    });

    test('a local time is read in UTC', () {
      final DateTime local = DateTime.utc(2026, 12, 27, 23, 30).toLocal();
      expect(weekKeyOf(local), '2026-W52');
    });
  });

  group('51.3 item 2: the league of a level', () {
    test('bands', () {
      expect(<int>[for (int l = 1; l <= 12; l++) leagueForLevel(l)],
          <int>[1, 1, 2, 2, 3, 3, 4, 4, 4, 5, 5, 5]);
    });
  });

  group('51.3 item 3: ranking', () {
    test('points first, then who reached them first, then the hash', () {
      const LeagueEntry a =
          LeagueEntry(hash: 'b', league: 1, points: 20, reachedMs: 500);
      const LeagueEntry b =
          LeagueEntry(hash: 'a', league: 1, points: 10, reachedMs: 100);
      const LeagueEntry c =
          LeagueEntry(hash: 'c', league: 1, points: 10, reachedMs: 200);
      const LeagueEntry d =
          LeagueEntry(hash: 'd', league: 1, points: 10, reachedMs: 200);
      const LeagueEntry other =
          LeagueEntry(hash: 'e', league: 2, points: 99, reachedMs: 1);
      final LeagueWeek week =
          LeagueWeek('2026-W52', <LeagueEntry>[d, c, other, b, a]);
      expect(week.table(1).map((LeagueEntry e) => e.hash).toList(),
          <String>['b', 'a', 'c', 'd']);
      expect(week.rankOf('b'), 1);
      expect(week.rankOf('d'), 4);
      expect(week.rankOf('e'), 1, reason: 'its own league');
      expect(week.rankOf('zz'), isNull);
    });
  });

  group('51.3: the store keeps the week beside the 44.5 points', () {
    late X308Rig rig;
    setUp(() async => rig = await X308Rig.start(now: _wednesday));
    tearDown(() async => rig.close());

    test('points awarded are unchanged; the week sums them', () {
      final X308Acct a = rig.account('w1');
      final int first = _game(rig.store!, a.hash, _wednesday, won: true);
      expect(first, pointsForWin(humanOpponents: 1, levelBefore: 1));
      final int second = _game(
          rig.store!, a.hash, _wednesday.add(const Duration(hours: 1)),
          won: true, humans: 3);
      expect(second, pointsForWin(humanOpponents: 3, levelBefore: 1));
      _game(rig.store!, a.hash, _wednesday.add(const Duration(hours: 2)),
          won: false);
      final Map<String, Object?> f = rig.file(a.hash);
      expect(f['points'], first + second);
      expect(f['week'], '2026-W52');
      expect(f['week_points'], first + second);
      expect(f['week_games'], 3);
      expect(f['week_league'], 1);
      expect(f['week_ms'], _ms(_wednesday.add(const Duration(hours: 1))),
          reason: 'the time the points were last raised, not the loss');
    });

    test('a game on Monday 00:00 starts a new week; the old one is kept', () {
      final X308Acct a = rig.account('w2');
      _game(rig.store!, a.hash, DateTime.utc(2026, 12, 27, 23, 59, 59),
          won: true);
      _game(rig.store!, a.hash, DateTime.utc(2026, 12, 28), won: true);
      final Map<String, Object?> f = rig.file(a.hash);
      expect(f['week'], '2026-W53');
      expect(f['week_points'], 10);
      expect(f['week_games'], 1);
      expect(f['prev_week'], '2026-W52');
      expect(f['prev_points'], 10);
      expect(f['prev_games'], 1);
    });

    test('a skipped week clears the previous one', () {
      final X308Acct a = rig.account('w3');
      _game(rig.store!, a.hash, _wednesday, won: true);
      _game(rig.store!, a.hash, _wednesday.add(const Duration(days: 14)),
          won: true);
      final Map<String, Object?> f = rig.file(a.hash);
      expect(f['week'], weekKeyOf(_wednesday.add(const Duration(days: 14))));
      expect(f.containsKey('prev_week'), isFalse,
          reason: 'an empty previous week is not written (51.6)');
    });

    test('the league is fixed by the level before the first game of the week',
        () {
      final X308Acct a = rig.account('w4');
      final Map<String, Object?> f = rig.file(a.hash);
      f['points'] = 190; // level 2
      File('${rig.accountDir.path}/${a.hash}').writeAsStringSync(jsonEncode(f));
      _game(rig.store!, a.hash, _wednesday, won: true, humans: 3);
      final Map<String, Object?> after = rig.file(a.hash);
      expect(levelFor(after['points']! as int), 3);
      expect(after['week_league'], 1, reason: 'still the league it began in');
      _game(rig.store!, a.hash, _wednesday.add(const Duration(days: 7)),
          won: false);
      expect(rig.file(a.hash)['week_league'], 2, reason: 'next week');
    });

    test('an account that never played since X308 keeps the 44.2 keys', () {
      final X308Acct a = rig.account('w5');
      expect(rig.file(a.hash).keys.toSet(), <String>{
        'v',
        'name',
        'created_ms',
        'last_ms',
        'keys',
        'friend_code',
        'friends',
        'points',
        'wins',
        'losses',
        'games',
        'history',
      });
    });
  });

  group('51.3 item 4: GET /account/league', () {
    late X308Rig rig;
    setUp(() async => rig = await X308Rig.start(now: _wednesday));
    tearDown(() async => rig.close());

    test('auth: no key 401, wrong method 405', () async {
      final X308Res none = await rig.get('/account/league');
      expect(none.status, 401, reason: none.shown);
      expect(none.map['code'], 'NO_ACCOUNT');
      final X308Acct a = rig.account('l0');
      final X308Res post =
          await rig.request('POST', '/account/league', headers: a.auth);
      expect(post.status, 405);
      expect(post.header('allow'), 'GET');
    });

    test('the table, ranks, ties, the caller and the time left', () async {
      final X308Acct a = rig.account('l1', name: 'Alpha');
      final X308Acct b = rig.account('l2', name: 'Bravo');
      final X308Acct c = rig.account('l3', name: 'Charlie');
      final X308Acct d = rig.account('l4', name: 'Delta');
      final DateTime t = _wednesday.subtract(const Duration(hours: 5));
      _game(rig.store!, b.hash, t.add(const Duration(minutes: 2)), won: true);
      _game(rig.store!, a.hash, t.add(const Duration(minutes: 1)), won: true);
      _game(rig.store!, c.hash, t, won: false);
      final String photo =
          (await rig.putPhoto(b, lossy(256, 256))).map['photo']! as String;

      final X308Res res = await rig.get('/account/league', as: b);
      expect(res.status, 200, reason: res.shown);
      final Map<String, Object?> m = res.map;
      expect(m.keys.toSet(), <String>{
        'week',
        'ends_ms',
        'seconds_left',
        'league',
        'players',
        'rows',
        'me',
        'last_week',
      });
      expect(m['week'], '2026-W52');
      expect(m['ends_ms'], _ms(DateTime.utc(2026, 12, 28)));
      expect(m['seconds_left'], 4 * 86400 + 12 * 3600);
      expect(m['league'], 1);
      expect(m['players'], 3);
      expect(m['me'], <String, Object?>{'rank': 2, 'points': 10});
      expect(m['last_week'], isNull);
      final List<Map<String, Object?>> rows = <Map<String, Object?>>[
        for (final Object? r in m['rows']! as List<Object?>)
          r! as Map<String, Object?>,
      ];
      expect(rows.map((Map<String, Object?> r) => r['name']).toList(),
          <String>['Alpha', 'Bravo', 'Charlie'],
          reason: 'equal points: who reached them first ranks higher');
      expect(rows[0], <String, Object?>{
        'rank': 1,
        'name': 'Alpha',
        'level': 1,
        'points': 10,
      });
      expect(rows[1], <String, Object?>{
        'rank': 2,
        'name': 'Bravo',
        'level': 1,
        'points': 10,
        'photo': photo,
        'me': true,
      });
      expect(rows[2]['points'], 0);

      final X308Res forD = await rig.get('/account/league', as: d);
      expect(forD.map['me'], isNull, reason: 'no game this week');
      expect(forD.map['league'], 1, reason: 'the league of its level');
      expect((forD.map['rows']! as List<Object?>).length, 3);
      for (final String line in rig.printed) {
        expect(line.contains(b.hash), isFalse, reason: line);
      }
    });

    test('equal points and equal times fall back to the hash order', () async {
      final X308Acct a = rig.account('t1');
      final X308Acct b = rig.account('t2');
      _game(rig.store!, a.hash, _wednesday, won: false);
      _game(rig.store!, b.hash, _wednesday, won: false);
      final List<String> want = <String>[a.hash, b.hash]..sort();
      final X308Res res = await rig.get('/account/league', as: a);
      expect(res.map['me'],
          <String, Object?>{'rank': want.indexOf(a.hash) + 1, 'points': 0});
    });

    test('rows are capped at 30; the caller still gets its rank', () async {
      final List<X308Acct> all = <X308Acct>[
        for (int i = 0; i < 33; i++) rig.account('cap$i'),
      ];
      for (int i = 0; i < all.length; i++) {
        _game(rig.store!, all[i].hash,
            _wednesday.subtract(Duration(minutes: 100 - i)),
            won: false);
      }
      final X308Res res = await rig.get('/account/league', as: all.last);
      expect(res.map['players'], 33);
      expect((res.map['rows']! as List<Object?>).length, 30);
      expect(res.map['me'], <String, Object?>{'rank': 33, 'points': 0});
    });

    test('the table is rebuilt at most once a minute', () async {
      final X308Acct a = rig.account('c1');
      final X308Acct b = rig.account('c2');
      _game(rig.store!, a.hash, _wednesday, won: true);
      _game(rig.store!, b.hash, _wednesday, won: false);
      expect((await rig.get('/account/league', as: b)).map['me'],
          <String, Object?>{'rank': 2, 'points': 0});
      _game(rig.store!, b.hash, _wednesday, won: true, humans: 2);
      expect((await rig.get('/account/league', as: b)).map['me'],
          <String, Object?>{'rank': 2, 'points': 0},
          reason: 'inside the minute the cached table is served');
      rig.clock.advance(leagueCacheLife);
      expect((await rig.get('/account/league', as: b)).map['me'],
          <String, Object?>{'rank': 1, 'points': 20});
    });

    test('the next week: last week rank kept, new table empty', () async {
      final X308Acct a = rig.account('n1');
      final X308Acct b = rig.account('n2');
      final X308Acct c = rig.account('n3');
      _game(rig.store!, a.hash, _wednesday, won: true, humans: 2);
      _game(rig.store!, b.hash, _wednesday, won: true);
      _game(rig.store!, c.hash, _wednesday, won: false);
      rig.clock.advance(const Duration(days: 4, hours: 12)); // Mon 00:00
      expect(weekKeyOf(rig.clock.now), '2026-W53');
      _game(rig.store!, a.hash, rig.clock.now, won: false);

      final X308Res forA = await rig.get('/account/league', as: a);
      expect(forA.map['week'], '2026-W53');
      expect(forA.map['players'], 1);
      expect(forA.map['me'], <String, Object?>{'rank': 1, 'points': 0});
      expect(forA.map['last_week'], <String, Object?>{
        'week': '2026-W52',
        'league': 1,
        'rank': 1,
        'players': 3,
        'points': 20,
      });
      final X308Res forB = await rig.get('/account/league', as: b);
      expect(forB.map['me'], isNull);
      expect((forB.map['last_week']! as Map<String, Object?>)['rank'], 2,
          reason: 'read from a file that has not rolled over');

      rig.clock.advance(const Duration(days: 7));
      final X308Res twoLater = await rig.get('/account/league', as: b);
      expect(twoLater.map['last_week'], isNull,
          reason: 'kept for one week only');
    });

    test('a deleted account leaves the table when it is next built', () async {
      final X308Acct a = rig.account('del1');
      final X308Acct b = rig.account('del2');
      _game(rig.store!, a.hash, _wednesday, won: true);
      _game(rig.store!, b.hash, _wednesday, won: false);
      expect((await rig.get('/account/league', as: b)).map['players'], 2);
      rig.store!.delete('del1');
      rig.clock.advance(leagueCacheLife);
      expect((await rig.get('/account/league', as: b)).map['players'], 1);
    });
  });

  group('51.3: sign-in off', () {
    test('503 SIGN_IN_OFF', () async {
      final X308Rig rig = await X308Rig.start(signIn: false);
      addTearDown(rig.close);
      final X308Res res = await rig.get('/account/league');
      expect(res.status, 503);
      expect(res.map['code'], 'SIGN_IN_OFF');
    });
  });
}
