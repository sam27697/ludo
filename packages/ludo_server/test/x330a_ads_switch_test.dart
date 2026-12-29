// Proof for docs/PROTOCOL.md section 55 (X330a): the ads switch of the admin
// panel and the `ads` value of `GET /app-notice`.
//
// Each case runs a real WireServer on a loopback port through the section 48
// rig (FakeClock, server Random seeded with 266). The switch is off by
// default; on, `/app-notice` carries the four limits of 55.2; off or with the
// panel off it carries null, so an app that reads it shows no ad.

import 'dart:convert';
import 'dart:io';

import 'package:ludo_server/ludo_server.dart' show adsLimitsJson;
import 'package:test/test.dart';

import 'support/x266a2_harness.dart';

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
    String? settingsJson,
  }) async {
    final AdminRig rig = await AdminRig.start(
      scenario,
      admin: admin,
      settingsJson: settingsJson,
    );
    rigs.add(rig);
    return rig;
  }

  test('55.2 the limits are the four whole numbers the spec names', () {
    expect(adsLimitsJson, <String, int>{
      'grace_games': 2,
      'every_games': 3,
      'gap_seconds': 300,
      'daily': 6,
    });
  });

  const String name1 = '55.1 off by default: ads is null, the live row says '
      'off and the settings page has the control';
  test(name1, () async {
    final AdminRig rig = await start(name1);
    final Map<String, Object?> notice = await rig.notice();
    expect(notice.containsKey('ads'), isTrue,
        reason: rig.why2('/app-notice must carry the ads key'));
    expect(notice['ads'], isNull,
        reason: rig.why2('ads must be null while the switch is off'));

    final Panel panel = await rig.openPanel();
    final Res live = await rig.get('/admin', session: panel.session);
    expect(live.body, contains('<dt>Ads</dt><dd>off</dd>'),
        reason: rig.why2('the live page must show Ads off; got ${live.shown}'));
    final Res settings =
        await rig.get('/admin/settings', session: panel.session);
    expect(settings.body, contains('name="ads"'),
        reason: rig.why2('the settings page must carry an ads control'));
  });

  const String name2 = '55.1 on from the panel: limits published, audit line '
      'written, off again gives null';
  test(name2, () async {
    final AdminRig rig = await start(name2);
    final Panel panel = await rig.openPanel();
    final int auditBefore = rig.dirState().auditLines.length;

    await panel.accept(<String, String>{'ads': 'on'}, 'ads on');
    expect((await rig.notice())['ads'], adsLimitsJson,
        reason: rig.why2('ads on must publish the 55.2 limits'));
    final Res live = await rig.get('/admin', session: panel.session);
    expect(live.body, contains('<dt>Ads</dt><dd>on</dd>'),
        reason: rig.why2('the live page must show Ads on'));

    final DirState state = rig.dirState();
    expect(state.auditLines.length, auditBefore + 1,
        reason: rig.why2('one audit line for one changed key'));
    final Map<String, Object?> line = state.auditLine(auditBefore);
    expect(<Object?>[
      line['key'],
      line['before'],
      line['after']
    ], <Object?>[
      'ads',
      'off',
      'on'
    ], reason: rig.why2('the audit line must name ads off to on; got $line'));
    final Map<String, Object?> doc =
        jsonDecode(state.settingsText!) as Map<String, Object?>;
    expect(doc['ads'], 'on',
        reason: rig.why2('settings.json must hold "ads": "on"'));

    await panel.accept(<String, String>{'ads': 'off'}, 'ads off');
    expect((await rig.notice())['ads'], isNull,
        reason: rig.why2('ads off must publish null'));
  });

  const String name3 = '55.1 a value other than on or off is refused and '
      'changes nothing';
  test(name3, () async {
    final AdminRig rig = await start(name3);
    final Panel panel = await rig.openPanel();
    for (final String bad in <String>['yes', 'ON', 'true', '']) {
      await panel.refuse(<String, String>{'ads': bad}, 'ads "$bad"');
    }
    expect((await rig.notice())['ads'], isNull,
        reason: rig.why2('refused forms must leave ads off'));
  });

  const String name4 = '55.1 the settings file: "on" is read at start, a bad '
      'value is set aside and the server starts with ads off';
  test(name4, () async {
    final AdminRig good = await start(
      '$name4 (good)',
      settingsJson: jsonEncode(<String, Object?>{'ads': 'on'}),
    );
    expect((await good.notice())['ads'], adsLimitsJson,
        reason: good.why2('a file with "ads": "on" must turn ads on'));

    final AdminRig bad = await start(
      '$name4 (bad)',
      settingsJson: '{"ads":true}',
    );
    expect((await bad.notice())['ads'], isNull,
        reason: bad.why2('a bad file must leave ads off'));
    expect(
      bad.adminDir.listSync().whereType<File>().where(
          (File f) => f.uri.pathSegments.last.startsWith('settings.json.bad-')),
      hasLength(1),
      reason: bad.why2('the bad file must be set aside'),
    );
  });

  const String name5 = '55.1 with the panel off ads is null';
  test(name5, () async {
    final AdminRig rig = await start(name5, admin: false);
    expect((await rig.notice())['ads'], isNull,
        reason: rig.why2('no panel means no way to turn ads on'));
  });
}
