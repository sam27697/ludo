// X91 leg C: the account key of docs/PROTOCOL.md section 44.1 on the
// device and on the wire. The key is kept in the key store (never in
// SharedPreferences), rides on the five room frames of section 44.6 item 1
// only while signed in, and is forgotten on sign-out, on deletion and on a
// 401 from the record routes.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/account_record.dart';
import 'package:ludo_client/src/net/connection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/c721_fakes.dart';

const String kKey = 'KEY-x91c-0123456789abcdefghijklmnopqrstuvwxyz';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    debugAccountServiceOverride = null;
    accountKeyReader = () => null;
  });

  C721Parts signInParts() {
    final C721Parts p = C721Parts();
    p.http.setRoute(
      '/auth/google',
      200,
      jsonEncode(<String, Object?>{'name': 'Layla', 'account_key': kKey}),
    );
    return p;
  }

  group('the key on the device', () {
    test('sign-in keeps the key in the key store, never in prefs', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      expect(await p.service.signIn(), AccountOutcome.ok);
      expect(p.service.accountKey, kKey);
      expect(p.keys.value, kKey);
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      for (final String k in prefs.getKeys()) {
        expect('${prefs.get(k)}', isNot(contains(kKey)), reason: k);
      }
    });

    test('a later run reads the key back only while signed in', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      await p.service.signIn();
      final AccountService again = AccountService(
        origin: kC721Origin,
        google: p.google,
        http: p.http.call,
        keys: p.keys,
      );
      await again.load();
      expect(again.signedIn, isTrue);
      expect(again.accountKey, kKey);
    });

    test('sign-out and deletion forget the key', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      await p.service.signIn();
      await p.service.signOut();
      expect(p.service.accountKey, isNull);
      expect(p.keys.value, isNull);

      await p.service.signIn();
      expect(p.keys.value, kKey);
      expect(await p.service.deleteAccount(), AccountOutcome.ok);
      expect(p.service.accountKey, isNull);
      expect(p.keys.value, isNull);
    });

    test('a server with no account_key still signs in, keyless', () async {
      final C721Parts p = C721Parts();
      await p.service.load();
      expect(await p.service.signIn(), AccountOutcome.ok);
      expect(p.service.signedIn, isTrue);
      expect(p.service.accountKey, isNull);
    });

    test('a 401 on a record route forgets the key', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      await p.service.signIn();
      p.http.errorAnswer('/account/profile', 401, 'NO_ACCOUNT');
      final RecordResult<AccountProfile> r = await AccountRecordApi(p.service)
          .profile();
      expect(r.problem, RecordProblem.signInAgain);
      expect(p.service.accountKey, isNull);
      expect(p.keys.value, isNull);
      expect(p.service.signedIn, isTrue);
      expect(p.http.to('/account/profile').single.bearer, kKey);
    });

    test('no key: a record call sends nothing', () async {
      final C721Parts p = C721Parts();
      await p.service.load();
      await p.service.signIn();
      final RecordResult<AccountProfile> r = await AccountRecordApi(p.service)
          .profile();
      expect(r.problem, RecordProblem.signInAgain);
      expect(p.http.to('/account/profile'), isEmpty);
    });
  });

  group('the key on the room frames', () {
    Future<(RoomConnection, FakeTransport)> open() async {
      final FakeTransport transport = FakeTransport();
      final RoomConnection connection = RoomConnection(
        url: Uri.parse('wss://x91c.invalid/ws'),
        connect: (Uri url) async => transport,
      );
      await connection.open();
      addTearDown(connection.close);
      return (connection, transport);
    }

    Map<String, Object?> lastData(FakeTransport t) =>
        (jsonDecode(t.sentRaw.last) as Map<String, Object?>)['d']!
            as Map<String, Object?>;

    Future<List<Map<String, Object?>>> sendAll() async {
      final (RoomConnection c, FakeTransport t) = await open();
      final List<Map<String, Object?>> out = <Map<String, Object?>>[];
      void ignore(Future<Object?> f) => f.then<void>((_) {}, onError: (_) {});
      ignore(c.createRoom(name: 'a', players: 2));
      out.add(lastData(t));
      ignore(c.joinRoom(code: 'ABC', name: 'a'));
      out.add(lastData(t));
      ignore(c.resume(code: 'ABC', seatToken: 'tok'));
      out.add(lastData(t));
      ignore(c.playComputer(name: 'a', players: 2));
      out.add(lastData(t));
      ignore(c.findGame(name: 'a', install: 'i'));
      out.add(lastData(t));
      ignore(c.request('join_room', <String, Object?>{'code': 'ABC'}));
      out.add(lastData(t));
      ignore(c.roll());
      out.add(lastData(t));
      return out;
    }

    test('signed in: the five frames carry it, others do not', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      await p.service.signIn();
      debugAccountServiceOverride = p.service;
      accountKeyReader = signedInAccountKey;
      final List<Map<String, Object?>> sent = await sendAll();
      for (int i = 0; i < 6; i++) {
        expect(sent[i]['account_key'], kKey, reason: 'frame $i');
      }
      expect(sent[6].containsKey('account_key'), isFalse, reason: 'roll');
    });

    test('signed out: no frame carries it', () async {
      final C721Parts p = signInParts();
      await p.service.load();
      await p.service.signIn();
      await p.service.signOut();
      debugAccountServiceOverride = p.service;
      accountKeyReader = signedInAccountKey;
      for (final Map<String, Object?> d in await sendAll()) {
        expect(d.containsKey('account_key'), isFalse);
      }
    });

    test('a guest who never signed in sends none', () async {
      final C721Parts p = C721Parts();
      await p.service.load();
      debugAccountServiceOverride = p.service;
      accountKeyReader = signedInAccountKey;
      for (final Map<String, Object?> d in await sendAll()) {
        expect(d.containsKey('account_key'), isFalse);
      }
    });
  });
}
