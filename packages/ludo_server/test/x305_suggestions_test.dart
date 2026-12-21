// Order X305, section 50.8 and 50.9 items 4 and 5: quick messages players
// suggest. The wire frame and its ladder, the limits per socket, account and
// install, the stored line, and the panel's accept and dismiss.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_server/src/clock.dart';
import 'package:ludo_server/src/quick_suggestions.dart';
import 'package:test/test.dart';

import 'support/x305_harness.dart';

const String _file = 'x305_suggestions_test.dart';

File _store(AdminRig rig) => File('${rig.adminDir.path}/suggestions.jsonl');

List<Map<String, Object?>> _lines(AdminRig rig) => _store(rig).existsSync()
    ? <Map<String, Object?>>[
        for (final String l in _store(rig).readAsLinesSync())
          if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, Object?>,
      ]
    : const <Map<String, Object?>>[];

Future<Map<String, Object?>> _suggest(AdminWire w, Object? text,
    {Map<String, Object?>? raw}) async {
  final String id =
      w.send('suggest_quick', raw ?? <String, Object?>{'text': text});
  return w.answerTo(id);
}

void main() {
  final X305Rigs rigs = X305Rigs();
  tearDown(rigs.closeAll);

  const String storeName = 'a guest suggestion is answered, stored with no '
      'account and never broadcast or logged';
  test(storeName, () async {
    final AdminRig rig = await rigs.start(storeName);
    final Seated host = await createSeated(rig);
    final Seated guest = await joinSeated(rig, host.code);
    await host.wire.sync();

    final Map<String, Object?> ok =
        await _suggest(guest.wire, '  Lucky   roll  again ');
    expect(ok['t'], 'suggest_quick', reason: x305Repro(_file, storeName));
    expect(d(ok), isEmpty);
    expect(ok['re'], isNotNull);
    final Map<String, Object?> line = _lines(rig).single;
    expect(line.keys.toSet(), <String>{'id', 'at', 'text', 'account'});
    expect(suggestionIdPattern.hasMatch(line['id']! as String), isTrue);
    expect(line['at'], rig.clock.now.millisecondsSinceEpoch);
    expect(line['text'], 'Lucky roll again');
    expect(line['account'], isNull);
    expect(
      (await host.wire.sync())
          .where((Map<String, Object?> f) => f['t'] == 'suggest_quick'),
      isEmpty,
      reason: 'nothing goes to the other seat',
    );
    expect(rig.printed.where((String p) => p.contains('Lucky')), isEmpty,
        reason: 'the text never reaches a log line');
  });

  const String accountName = 'a signed-in suggestion keeps the 12-hex prefix '
      'of the account hash, nothing more';
  test(accountName, () async {
    final AdminRig rig = await rigs.start(accountName);
    final Seated one = await createSeated(rig,
        accountKey: await accountKeyFor(rig, 'x305-suggest-one'));
    expect((await _suggest(one.wire, 'يلا بسرعة'))['t'], 'suggest_quick');
    final Map<String, Object?> line = _lines(rig).single;
    expect(line['account'], accountHashOf('x305-suggest-one').substring(0, 12),
        reason: x305Repro(_file, accountName));
    expect(line['text'], 'يلا بسرعة');
  });

  const String badName = 'a bad payload is BAD_FIELD and does not count; an '
      'unseated socket is refused';
  test(badName, () async {
    final AdminRig rig = await rigs.start(badName);
    final Seated host = await createSeated(rig);
    for (final Map<String, Object?> raw in <Map<String, Object?>>[
      <String, Object?>{},
      <String, Object?>{'text': ''},
      <String, Object?>{'text': '   '},
      <String, Object?>{'text': 'a' * 41},
      <String, Object?>{'text': 'two\nlines'},
      <String, Object?>{'text': 'zw\u200Bsp'},
      <String, Object?>{'text': 7},
      <String, Object?>{'text': 'ok', 'extra': 1},
    ]) {
      expect(errorCode(await _suggest(host.wire, null, raw: raw)), 'BAD_FIELD',
          reason: '$raw. ${x305Repro(_file, badName)}');
    }
    for (int i = 0; i < 3; i++) {
      expect((await _suggest(host.wire, 'Line $i'))['t'], 'suggest_quick',
          reason: 'bad payloads did not count');
    }
    final AdminWire loose = await rig.openWire();
    expect(errorCode(await _suggest(loose, 'Hello')), isNotNull);
    expect(_lines(rig), hasLength(3));
  });

  const String limitName = '3 per socket per 24 hours with retry_ms, a '
      'filtered attempt counts, the window frees them again';
  test(limitName, () async {
    final AdminRig rig = await rigs.start(limitName);
    final Seated host = await createSeated(rig);
    expect(errorCode(await _suggest(host.wire, 'fuck this')), 'SUGGEST_REFUSED',
        reason: x305Repro(_file, limitName));
    expect(_lines(rig), isEmpty, reason: 'a refused text is not stored');
    rig.clock.advance(const Duration(hours: 1));
    expect((await _suggest(host.wire, 'One'))['t'], 'suggest_quick');
    expect((await _suggest(host.wire, 'Two'))['t'], 'suggest_quick');
    final Map<String, Object?> limited = await _suggest(host.wire, 'Three');
    expect(errorCode(limited), 'SUGGEST_LIMIT');
    expect(d(limited)['retry_ms'], const Duration(hours: 23).inMilliseconds,
        reason: 'the oldest attempt (the filtered one) frees first');
    rig.clock.advance(const Duration(hours: 23));
    expect((await _suggest(host.wire, 'Three'))['t'], 'suggest_quick');
    expect(_lines(rig).map((Map<String, Object?> l) => l['text']),
        <String>['One', 'Two', 'Three']);
  });

  const String crossName = 'the account limit holds across sockets and rooms';
  test(crossName, () async {
    final AdminRig rig = await rigs.start(crossName);
    final String key = await accountKeyFor(rig, 'x305-suggest-two');
    final Seated a = await createSeated(rig, accountKey: key);
    final Seated b = await createSeated(rig, accountKey: key);
    expect((await _suggest(a.wire, 'A1'))['t'], 'suggest_quick');
    expect((await _suggest(a.wire, 'A2'))['t'], 'suggest_quick');
    expect((await _suggest(b.wire, 'B1'))['t'], 'suggest_quick');
    expect(errorCode(await _suggest(b.wire, 'B2')), 'SUGGEST_LIMIT',
        reason: x305Repro(_file, crossName));
    final Seated guest = await createSeated(rig);
    expect((await _suggest(guest.wire, 'G1'))['t'], 'suggest_quick',
        reason: 'another sender has its own budget');
  });

  const String offName = 'with the panel off or typed chat off a suggestion '
      'is SUGGEST_UNAVAILABLE';
  test(offName, () async {
    final AdminRig noPanel = await rigs.start(offName, admin: false);
    final Seated a = await createSeated(noPanel);
    expect(errorCode(await _suggest(a.wire, 'Hello')), 'SUGGEST_UNAVAILABLE',
        reason: x305Repro(_file, offName));

    final AdminRig rig = await rigs.start('$offName (chat off)');
    final Admin admin = await Admin.signIn(rig);
    final Res res =
        await admin.post('/admin/settings', <String, String>{'chat': 'off'});
    expect(res.status, 303, reason: res.shown);
    final Seated b = await createSeated(rig);
    expect(errorCode(await _suggest(b.wire, 'Hello')), 'SUGGEST_UNAVAILABLE');
    expect(_lines(rig), isEmpty);
  });

  const String panelName = 'the panel lists pending suggestions, accept '
      'prefills a new line and marks it, dismiss marks it, both audited and '
      'kept over a restart';
  test(panelName, () async {
    final AdminRig rig = await rigs.start(panelName);
    final Seated host = await createSeated(rig);
    await _suggest(host.wire, 'Nice <move>');
    await _suggest(host.wire, 'دورك يا بطل');
    await _suggest(host.wire, 'Dismiss me');
    final List<String> sids = <String>[
      for (final Map<String, Object?> l in _lines(rig)) l['id']! as String,
    ];
    final Admin admin = await Admin.signIn(rig);
    Res page = await admin.get('/admin/suggestions');
    expect(page.status, 200);
    expect(page.body, contains('Nice &lt;move&gt;'),
        reason: 'escaped. ${x305Repro(_file, panelName)}');
    expect(page.body, isNot(contains('Nice <move>')));
    for (final String sid in sids) {
      expect(page.body, contains('/admin/quick/new?from=$sid'));
    }

    // Accept the Arabic one: the form is prefilled in the Arabic field.
    final Res form = await admin.get('/admin/quick/new?from=${sids[1]}');
    expect(form.status, 200);
    expect(form.body, contains('دورك يا بطل'));
    expect(form.body, contains('value="${sids[1]}"'));
    final Res saved = await admin.post('/admin/quick/new', <String, String>{
      'en': 'Your turn, champ',
      'ar': 'دورك يا بطل',
      'audience': 'all',
      'from': sids[1],
    });
    expect(saved.status, 303, reason: saved.shown);
    final Map<String, Object?> mark = _lines(rig).last;
    expect(mark, <String, Object?>{
      'id': sids[1],
      'at': rig.clock.now.millisecondsSinceEpoch,
      'status': 'accepted',
    });
    final List<Map<String, Object?>> audit = <Map<String, Object?>>[
      for (final String l in rig.dirState().auditLines)
        jsonDecode(l) as Map<String, Object?>,
    ];
    expect(
        audit.where((Map<String, Object?> a) =>
            a['key'] == 'suggestion:${sids[1]}' && a['after'] == 'accepted'),
        hasLength(1));
    expect(
        audit.where((Map<String, Object?> a) =>
            (a['key'] as String? ?? '').startsWith('quick:')),
        hasLength(1),
        reason: 'the new line and the mark are one change');

    // Dismiss one.
    final Res dismissed = await admin
        .post('/admin/suggestions', <String, String>{'dismiss': sids[2]});
    expect(dismissed.status, 303, reason: dismissed.shown);
    expect(dismissed.locationPath, '/admin/suggestions');
    expect(_lines(rig).last['status'], 'dismissed');
    expect(rig.dirState().auditLines.last, contains('"suggestion:${sids[2]}"'));
    final DirState before = rig.dirState();
    for (final String again in <String>[sids[2], sids[1], 's_zzzzzzzzzz']) {
      expect(
          (await admin.post(
                  '/admin/suggestions', <String, String>{'dismiss': again}))
              .status,
          400,
          reason: again);
    }
    expect(rig.dirState(), before);

    page = await admin.get('/admin/suggestions');
    expect(page.body, contains('Nice &lt;move&gt;'));
    expect(page.body, isNot(contains('Dismiss me')));
    expect(page.body, isNot(contains('/admin/quick/new?from=${sids[1]}')));

    final AdminRig again =
        await rigs.start('$panelName (restart)', adminDir: rig.adminDir);
    final QuickSuggestions store = again.registry.suggestions!;
    expect(store.pending.map((QuickSuggestion s) => s.id), <String>[sids[0]]);
    expect(store.byId(sids[1])!.status, 'accepted');
    expect(store.byId(sids[2])!.status, 'dismissed');
  });

  group('the store on its own', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('x305-suggest-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('500 pending fill it: the next is limited with no retry_ms', () {
      final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 21));
      final QuickSuggestions store = QuickSuggestions(
        file: File('${dir.path}/suggestions.jsonl'),
        clock: clock,
        random: Random(5),
      );
      for (int i = 0; i < suggestPendingCap; i++) {
        expect(
            store.admit(connection: Object(), account: null, install: null).ok,
            isTrue);
        store.add('Line $i', null);
      }
      final SuggestAdmit full =
          store.admit(connection: Object(), account: null, install: null);
      expect(full.ok, isFalse);
      expect(full.retryMs, isNull);
      store.mark(store.pending.first.id, 'dismissed');
      expect(store.admit(connection: Object(), account: null, install: null).ok,
          isTrue);
    });

    test(
        'load folds status lines, skips bad lines and rebuilds the account '
        'window', () {
      final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 21, 12));
      final int now = clock.now.millisecondsSinceEpoch;
      const String acct = 'aaaaaaaaaaaa';
      final File file = File('${dir.path}/suggestions.jsonl');
      file.writeAsStringSync(<String>[
        jsonEncode(<String, Object?>{
          'id': 's_aaaaaaaaa1',
          'at': now - 3000,
          'text': 'One',
          'account': acct,
        }),
        jsonEncode(<String, Object?>{
          'id': 's_aaaaaaaaa2',
          'at': now - 2000,
          'text': 'Two',
          'account': acct,
        }),
        jsonEncode(<String, Object?>{
          'id': 's_aaaaaaaaa3',
          'at': now - 1000,
          'text': 'Three',
          'account': acct,
        }),
        jsonEncode(<String, Object?>{
          'id': 's_aaaaaaaaa2',
          'at': now,
          'status': 'dismissed',
        }),
        'not json',
        jsonEncode(<String, Object?>{'id': 'bad', 'at': 1, 'text': 'x'}),
        jsonEncode(<String, Object?>{
          'id': 's_aaaaaaaaa4',
          'at': now,
          'text': 'x',
          'account': 'NOTHEX',
        }),
      ].join('\n'));
      final QuickSuggestions store =
          QuickSuggestions(file: file, clock: clock, random: Random(1))..load();
      expect(store.pending.map((QuickSuggestion s) => s.id),
          <String>['s_aaaaaaaaa3', 's_aaaaaaaaa1']);
      expect(store.byId('s_aaaaaaaaa2')!.status, 'dismissed');
      expect(store.byId('s_aaaaaaaaa4'), isNull);
      final SuggestAdmit again =
          store.admit(connection: Object(), account: acct, install: null);
      expect(again.ok, isFalse,
          reason: 'three in the window, read back from the file');
      expect(again.retryMs, const Duration(hours: 24).inMilliseconds - 3000);
    });
  });
}
