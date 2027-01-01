// Order 803 ruling 1 (X317): mute all gives back the mix the player had.
//
// The store is the SharedPreferences mock. "Restart" means a second
// FeedbackSettings.load() over the same store, after the first instance's
// writes have landed.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String kBefore = 'feedback.beforeMute';

const List<String> kNames = <String>['haptics', 'sound', 'music'];

/// (haptics, sound, music).
typedef Mix = (bool, bool, bool);

const Mix kAllOn = (true, true, true);
const Mix kAllOff = (false, false, false);

const List<Mix> kPartialMixes = <Mix>[
  (true, true, false),
  (true, false, true),
  (false, true, true),
  (true, false, false),
  (false, true, false),
  (false, false, true),
];

Mix mixOf(FeedbackSettings s) => (s.haptics, s.sound, s.music);

String show(Mix m) => 'haptics=${m.$1} sound=${m.$2} music=${m.$3}';

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/c803_mute_memory_test.dart '
    '(pass the failing test name to --plain-name)';

void expectMix(FeedbackSettings s, Mix want, String scenario) {
  expect(
    mixOf(s),
    want,
    reason: repro(
      '$scenario: expected ${show(want)}, got ${show(mixOf(s))}, '
      'muted=${s.muted}',
    ),
  );
}

void setMix(FeedbackSettings s, Mix m) {
  s.haptics = m.$1;
  s.sound = m.$2;
  s.music = m.$3;
}

void touch(FeedbackSettings s, String channel, bool value) {
  switch (channel) {
    case 'haptics':
      s.haptics = value;
    case 'sound':
      s.sound = value;
    case 'music':
      s.music = value;
  }
}

/// A loaded, writing instance over an empty store.
Future<FeedbackSettings> fresh([
  Map<String, Object> store = const <String, Object>{},
]) async {
  SharedPreferences.setMockInitialValues(store);
  return FeedbackSettings.load();
}

Future<FeedbackSettings> restart() async {
  await pumpEventQueue();
  return FeedbackSettings.load();
}

Future<List<String>?> remembered() async {
  await pumpEventQueue();
  return (await SharedPreferences.getInstance()).getStringList(kBefore);
}

Future<void> expectNoMemory(String scenario) async {
  await pumpEventQueue();
  final SharedPreferences prefs = await SharedPreferences.getInstance();
  expect(
    prefs.containsKey(kBefore),
    isFalse,
    reason: repro(
      '$scenario: expected $kBefore removed, got ${prefs.get(kBefore)}',
    ),
  );
}

List<String> namesOf(Mix m) => <String>[
  if (m.$1) 'haptics',
  if (m.$2) 'sound',
  if (m.$3) 'music',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('unmute turns on exactly what mute turned off', () {
    for (final Mix mix in kPartialMixes) {
      test('from ${show(mix)}', () async {
        final FeedbackSettings s = await fresh();
        setMix(s, mix);
        s.muted = true;
        expectMix(s, kAllOff, 'from ${show(mix)}, muted = true');
        s.muted = false;
        expectMix(s, mix, 'from ${show(mix)}, mute all then unmute all');
      });

      test('from ${show(mix)} with a restart while muted', () async {
        final FeedbackSettings s = await fresh();
        setMix(s, mix);
        s.muted = true;
        final FeedbackSettings again = await restart();
        expectMix(again, kAllOff, '${show(mix)}, mute, restart');
        expect(again.muted, isTrue, reason: repro('muted after restart'));
        again.muted = false;
        expectMix(again, mix, '${show(mix)}, mute, restart, unmute');
        expectMix(await restart(), mix, '${show(mix)}, unmuted, restart');
      });
    }

    test('all on stays all on', () async {
      final FeedbackSettings s = await fresh();
      s.muted = true;
      s.muted = false;
      expectMix(s, kAllOn, 'all on, mute, unmute');
    });

    test('forTest starts with music off and keeps it off', () {
      final FeedbackSettings s = FeedbackSettings.forTest();
      s.muted = true;
      s.muted = false;
      expectMix(s, (true, true, false), 'forTest(), mute, unmute');
    });

    test('a second mute does not overwrite the memory', () async {
      const Mix mix = (true, false, false);
      final FeedbackSettings s = await fresh();
      setMix(s, mix);
      s.muted = true;
      s.muted = true;
      s.muted = true;
      s.muted = false;
      expectMix(s, mix, '${show(mix)}, muted = true three times, unmute');
    });

    test('a second mute after a restart does not overwrite either', () async {
      const Mix mix = (false, true, false);
      final FeedbackSettings s = await fresh();
      setMix(s, mix);
      s.muted = true;
      final FeedbackSettings again = await restart();
      again.muted = true;
      again.muted = false;
      expectMix(again, mix, '${show(mix)}, mute, restart, mute, unmute');
    });

    test('a replayed unmute keeps the mix only once: then all on', () async {
      // The first unmute spends the memory. A second one finds nothing
      // remembered, and the ruling says all go on.
      final FeedbackSettings s = await fresh();
      setMix(s, (true, false, false));
      s.muted = true;
      s.muted = false;
      expectMix(s, (true, false, false), 'first unmute');
      await expectNoMemory('memory after the first unmute');
      s.muted = false;
      expectMix(s, kAllOn, 'second unmute in a row');
    });
  });

  group('the memory in the store', () {
    for (final Mix mix in <Mix>[kAllOn, ...kPartialMixes]) {
      test('mute from ${show(mix)} writes the channel names', () async {
        final FeedbackSettings s = await fresh();
        setMix(s, mix);
        s.muted = true;
        final List<String>? got = await remembered();
        expect(
          got,
          unorderedEquals(namesOf(mix)),
          reason: repro('$kBefore after mute from ${show(mix)}: got $got'),
        );
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        for (final String key in kNames) {
          expect(
            prefs.getBool('feedback.$key'),
            isFalse,
            reason: repro('feedback.$key stored while muted'),
          );
        }
        expect(
          prefs.getBool('feedback.split'),
          isTrue,
          reason: repro('feedback.split stored'),
        );
        s.muted = false;
        await expectNoMemory('after unmute from ${show(mix)}');
        for (final (int i, String key) in kNames.indexed) {
          expect(
            prefs.getBool('feedback.$key'),
            <bool>[mix.$1, mix.$2, mix.$3][i],
            reason: repro('feedback.$key stored after unmute, ${show(mix)}'),
          );
        }
      });
    }

    test('forTest writes nothing', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final FeedbackSettings s = FeedbackSettings.forTest(sound: false);
      s.muted = true;
      s.muted = false;
      s.muted = true;
      await pumpEventQueue();
      final Set<String> keys = (await SharedPreferences.getInstance())
          .getKeys();
      expect(
        keys.where((String k) => k.startsWith('feedback.')),
        isEmpty,
        reason: repro('forTest wrote $keys'),
      );
    });
  });

  group('nothing remembered means all on', () {
    const List<List<String>> orders = <List<String>>[
      <String>['haptics', 'sound', 'music'],
      <String>['haptics', 'music', 'sound'],
      <String>['sound', 'haptics', 'music'],
      <String>['sound', 'music', 'haptics'],
      <String>['music', 'haptics', 'sound'],
      <String>['music', 'sound', 'haptics'],
    ];
    for (final List<String> order in orders) {
      test('switched off one by one: $order', () async {
        final FeedbackSettings s = await fresh();
        for (final String channel in order) {
          touch(s, channel, false);
        }
        await expectNoMemory('off one by one $order');
        s.muted = false;
        expectMix(s, kAllOn, 'off one by one $order, unmute');
      });
    }

    test('off one by one, then mute all while already muted', () async {
      final FeedbackSettings s = await fresh();
      setMix(s, kAllOff);
      s.muted = true;
      s.muted = false;
      expectMix(s, kAllOn, 'off one by one, muted = true, unmute');
    });

    test('an old store that starts muted', () async {
      final FeedbackSettings s = await fresh(<String, Object>{
        'feedback.haptics': false,
        'feedback.sound': false,
      });
      expect(s.muted, isTrue, reason: repro('old store starts muted'));
      s.muted = false;
      expectMix(s, kAllOn, 'old store, unmute');
    });

    for (final (String what, List<String> stored) in <(String, List<String>)>[
      ('an empty list', <String>[]),
      ('only an unknown name', <String>['video']),
    ]) {
      test('a muted store holding $what', () async {
        final FeedbackSettings s = await fresh(<String, Object>{
          'feedback.split': true,
          'feedback.haptics': false,
          'feedback.sound': false,
          'feedback.music': false,
          kBefore: stored,
        });
        s.muted = false;
        expectMix(s, kAllOn, 'stored $kBefore=$stored, unmute');
      });
    }

    for (final List<String> stored in const <List<String>>[
      <String>['sound'],
      <String>['haptics', 'music'],
    ]) {
      test('a muted store remembering $stored gives back those', () async {
        final FeedbackSettings s = await fresh(<String, Object>{
          'feedback.split': true,
          'feedback.haptics': false,
          'feedback.sound': false,
          'feedback.music': false,
          kBefore: stored,
        });
        s.muted = false;
        expectMix(s, (
          stored.contains('haptics'),
          stored.contains('sound'),
          stored.contains('music'),
        ), 'stored $kBefore=$stored, unmute');
      });
    }
  });

  group('touching a single switch forgets the memory', () {
    for (final String channel in kNames) {
      test('$channel on then off again while muted', () async {
        final FeedbackSettings s = await fresh();
        setMix(s, (true, true, false));
        s.muted = true;
        touch(s, channel, true);
        await expectNoMemory('$channel switched on while muted');
        touch(s, channel, false);
        await expectNoMemory('$channel switched off again');
        s.muted = false;
        expectMix(s, kAllOn, 'mute, $channel on, $channel off, unmute');
      });

      test('$channel written off while already off', () async {
        final FeedbackSettings s = await fresh();
        setMix(s, (true, false, false));
        s.muted = true;
        touch(s, channel, false);
        await expectNoMemory('$channel = false while muted');
        final FeedbackSettings again = await restart();
        again.muted = false;
        expectMix(again, kAllOn, 'mute, $channel = false, restart, unmute');
      });
    }

    test('a switch on while muted, then mute again, remembers it', () async {
      final FeedbackSettings s = await fresh();
      setMix(s, (true, true, false));
      s.muted = true;
      s.music = true;
      s.muted = true;
      s.muted = false;
      expectMix(s, (false, false, true), 'mute, music on, mute, unmute');
    });
  });

  group('a build without music', () {
    FeedbackSettings noMusic(Mix m) => FeedbackSettings.forTest(
      haptics: m.$1,
      sound: m.$2,
      music: m.$3,
      musicAvailable: false,
    );

    test('only the music switch on: unmute turns all on', () {
      final FeedbackSettings s = noMusic((false, false, true));
      expect(s.muted, isTrue, reason: repro('nothing audible'));
      s.muted = true;
      s.muted = false;
      expectMix(s, kAllOn, 'no music build, only music stored on');
      expect(s.muted, isFalse, reason: repro('unmute must unmute'));
    });

    for (final Mix mix in const <Mix>[
      (true, false, true),
      (false, true, false),
      (true, false, false),
    ]) {
      test('mute and unmute from ${show(mix)}', () {
        final FeedbackSettings s = noMusic(mix);
        s.muted = true;
        s.muted = false;
        expectMix(s, mix, 'no music build, ${show(mix)}');
        expect(s.muted, isFalse, reason: repro('unmute must unmute'));
      });
    }
  });

  group('one notification per change', () {
    test('mute, unmute and each switch', () async {
      final FeedbackSettings s = await fresh();
      int count = 0;
      s.addListener(() => count += 1);
      final List<(String, void Function())> steps = <(String, void Function())>[
        ('music = false', () => s.music = false),
        ('muted = true', () => s.muted = true),
        ('muted = false', () => s.muted = false),
        ('muted = true again', () => s.muted = true),
        ('haptics = true', () => s.haptics = true),
        ('sound = true', () => s.sound = true),
        ('muted = true', () => s.muted = true),
        ('muted = false', () => s.muted = false),
      ];
      for (final (String what, void Function() run) in steps) {
        final int before = count;
        run();
        await pumpEventQueue();
        expect(
          count - before,
          1,
          reason: repro('$what: one notification, got ${count - before}'),
        );
      }
    });
  });

  // Random walks checked against the ruling written out a second time, by hand.
  group('random walks with restarts', () {
    for (int seed = 0; seed < 40; seed++) {
      test('seed $seed', () async {
        final Random random = Random(seed);
        FeedbackSettings s = await fresh();
        final Map<String, bool> on = <String, bool>{
          for (final String c in kNames) c: true,
        };
        Set<String> memory = <String>{};
        final List<String> steps = <String>[];
        for (int i = 0; i < 30; i++) {
          final int pick = random.nextInt(9);
          if (pick < 3) {
            final String c = kNames[pick];
            final bool v = random.nextBool();
            steps.add('$c=$v');
            touch(s, c, v);
            on[c] = v;
            memory = <String>{};
          } else if (pick < 5) {
            steps.add('mute');
            s.muted = true;
            if (on.containsValue(true)) {
              memory = <String>{
                for (final String c in kNames)
                  if (on[c]!) c,
              };
              on.updateAll((_, _) => false);
            }
          } else if (pick < 8) {
            steps.add('unmute');
            s.muted = false;
            on.updateAll((String c, _) => memory.isEmpty || memory.contains(c));
            memory = <String>{};
          } else {
            steps.add('restart');
            s = await restart();
          }
          final Mix want = (on['haptics']!, on['sound']!, on['music']!);
          expectMix(s, want, 'seed $seed after ${steps.join(', ')}');
        }
      });
    }
  });
}
