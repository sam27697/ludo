// Proof for order 754 (X251 part 1): a sound bite per quick phrase.
// Written from work/ludo/orders/754-x251-phrase-sounds.md alone: the table
// kPhraseSoundPools, pickPhraseSound, PlatformFeedbackService.playPhrase, the
// Kotlin soundResources map and GameScreen's _showChat hook. The
// implementation was being written in another tree and was not read.
//
// Every failure message names the scenario, the id and the seed, so a red
// case replays by running this file alone with --plain-name '<case name>'.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/phrase_sounds.dart';
import 'package:ludo_client/src/quick_chat.dart';
import 'package:path/path.dart' as p;

import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

const MethodChannel _channel = MethodChannel('app.fayad.ludo/feedback');
final RegExp _soundIdShape = RegExp(r'^qc_[a-z0-9_]+$');

Directory _packageRoot() {
  bool isPkg(Directory d) {
    final File f = File(p.join(d.path, 'pubspec.yaml'));
    return f.existsSync() &&
        f
            .readAsStringSync()
            .split('\n')
            .any((l) => l.trim() == 'name: ludo_client');
  }

  final Directory cwd = Directory.current;
  if (isPkg(cwd)) {
    return cwd;
  }
  final Directory nested = Directory(
    p.join(cwd.path, 'packages', 'ludo_client'),
  );
  if (isPkg(nested)) {
    return nested;
  }
  fail('cannot find the ludo_client package root from ${cwd.path}');
}

Set<String> _allSoundIds() => <String>{
  for (final List<String> pool in kPhraseSoundPools.values) ...pool,
};

List<MethodCall> _record() {
  final List<MethodCall> calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (MethodCall call) async {
        calls.add(call);
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
  return calls;
}

class _FakeService implements FeedbackService, PhraseSoundPlayer {
  final List<String> phrases = <String>[];
  final List<FeedbackCue> cues = <FeedbackCue>[];

  @override
  void play(FeedbackCue cue) => cues.add(cue);

  @override
  void playPhrase(String soundId) => phrases.add(soundId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('table', () {
    test('every id in kQuickChatIds has a non-empty pool', () {
      for (final String id in kQuickChatIds) {
        final List<String>? pool = kPhraseSoundPools[id];
        expect(
          pool,
          isNotNull,
          reason: 'quick chat id "$id" has no row in kPhraseSoundPools',
        );
        expect(
          pool,
          isNotEmpty,
          reason:
              'quick chat id "$id" has an empty pool; expected >= 1 sound id',
        );
      }
    });

    test('no row for an id the server does not know', () {
      for (final String id in kPhraseSoundPools.keys) {
        expect(
          kQuickChatIds,
          contains(id),
          reason:
              'table row "$id" is not in kQuickChatIds, so it can never play',
        );
      }
    });

    test('no pool lists the same sound id twice', () {
      kPhraseSoundPools.forEach((String id, List<String> pool) {
        expect(
          pool.toSet().length,
          pool.length,
          reason: 'pool of "$id" has a duplicate: $pool',
        );
      });
    });

    test('no clip id appears under two chat ids', () {
      final Map<String, String> owner = <String, String>{};
      kPhraseSoundPools.forEach((String chatId, List<String> pool) {
        for (final String soundId in pool) {
          expect(
            owner.containsKey(soundId),
            isFalse,
            reason:
                'clip "$soundId" is shared by chat ids "${owner[soundId]}" '
                'and "$chatId"; every chat id must own its own clip(s)',
          );
          owner[soundId] = chatId;
        }
      });
    });

    test('every sound id matches ^qc_[a-z0-9_]+\$', () {
      for (final String sound in _allSoundIds()) {
        expect(
          _soundIdShape.hasMatch(sound),
          isTrue,
          reason: 'sound id "$sound" does not match ${_soundIdShape.pattern}',
        );
      }
    });

    test('every sound id has android res/raw/<id>.wav on disk, non-empty', () {
      final Directory root = _packageRoot();
      for (final String sound in _allSoundIds()) {
        final File wav = File(
          p.join(
            root.path,
            'android',
            'app',
            'src',
            'main',
            'res',
            'raw',
            '$sound.wav',
          ),
        );
        expect(
          wav.existsSync(),
          isTrue,
          reason: 'sound id "$sound" has no clip at ${wav.path}',
        );
        if (wav.existsSync()) {
          expect(
            wav.lengthSync(),
            greaterThan(44),
            reason: '${wav.path} is not longer than a bare WAV header',
          );
          final List<int> head = wav.openSync().readSync(12);
          expect(
            String.fromCharCodes(head.sublist(0, 4)),
            'RIFF',
            reason: '${wav.path} does not start with RIFF',
          );
          expect(
            String.fromCharCodes(head.sublist(8, 12)),
            'WAVE',
            reason: '${wav.path} is not a WAVE file',
          );
        }
      }
    });

    test('no stray qc_ clip on disk that no pool names', () {
      final Directory raw = Directory(
        p.join(
          _packageRoot().path,
          'android',
          'app',
          'src',
          'main',
          'res',
          'raw',
        ),
      );
      final Set<String> known = _allSoundIds();
      for (final FileSystemEntity e in raw.listSync()) {
        final String name = p.basenameWithoutExtension(e.path);
        if (name.startsWith('qc_')) {
          expect(
            known,
            contains(name),
            reason: '${e.path} is shipped but no pool references "$name"',
          );
        }
      }
    });
  });

  group('pickPhraseSound', () {
    test('returns a member of the pool of that id', () {
      for (final String id in kQuickChatIds) {
        final math.Random random = math.Random(754);
        for (int i = 0; i < 50; i++) {
          final String? picked = pickPhraseSound(id, random);
          expect(
            kPhraseSoundPools[id],
            contains(picked),
            reason: 'id "$id" seed 754 draw $i gave $picked, not in its pool',
          );
        }
      }
    });

    test('null for an unknown id, an empty id and a wrong-case id', () {
      for (final String id in <String>[
        '',
        'nope',
        'HI',
        ' hi',
        'hi ',
        'qc_hi',
      ]) {
        expect(
          pickPhraseSound(id, math.Random(1)),
          isNull,
          reason: 'unknown id "$id" must give null',
        );
      }
    });

    test('a single-clip pool always gives its one clip', () {
      kPhraseSoundPools.forEach((String id, List<String> pool) {
        if (pool.length != 1) {
          return;
        }
        final math.Random random = math.Random(3);
        for (int i = 0; i < 20; i++) {
          expect(
            pickPhraseSound(id, random),
            pool.single,
            reason: 'id "$id" has one clip but draw $i (seed 3) differed',
          );
        }
      });
    });

    test('seeded draws reach every member of every multi-clip pool', () {
      kPhraseSoundPools.forEach((String id, List<String> pool) {
        if (pool.length < 2) {
          return;
        }
        for (final int seed in <int>[1, 754, 251]) {
          final math.Random random = math.Random(seed);
          final Set<String> seen = <String>{};
          for (int i = 0; i < 600; i++) {
            seen.add(pickPhraseSound(id, random)!);
          }
          expect(
            seen,
            equals(pool.toSet()),
            reason:
                'id "$id" seed $seed after 600 draws reached $seen, '
                'expected every member of $pool',
          );
        }
      });
    });

    test('the same seed gives the same sequence', () {
      for (final String id in kQuickChatIds) {
        final math.Random a = math.Random(99);
        final math.Random b = math.Random(99);
        for (int i = 0; i < 30; i++) {
          expect(
            pickPhraseSound(id, a),
            pickPhraseSound(id, b),
            reason: 'id "$id" seed 99 draw $i differs between two runs',
          );
        }
      }
    });
  });

  group('PlatformFeedbackService.playPhrase', () {
    test('sound on: one sound call with {id: soundId}, nothing else', () async {
      final List<MethodCall> calls = _record();
      final PlatformFeedbackService service = PlatformFeedbackService(
        FeedbackSettings.forTest(),
        _channel,
      );
      for (final String sound in _allSoundIds()) {
        calls.clear();
        (service as PhraseSoundPlayer).playPhrase(sound);
        await pumpEventQueue();
        expect(
          calls.map((MethodCall c) => '${c.method}:${c.arguments}').toList(),
          <String>['sound:{id: $sound}'],
          reason:
              'playPhrase($sound) with sound on: expected exactly '
              'sound {id: $sound}; got ${calls.map((c) => '${c.method}:${c.arguments}')}',
        );
      }
    });

    test('sound on, haptics off: still one sound call', () async {
      final List<MethodCall> calls = _record();
      final PlatformFeedbackService service = PlatformFeedbackService(
        FeedbackSettings.forTest(haptics: false, sound: true),
        _channel,
      );
      (service as PhraseSoundPlayer).playPhrase('qc_probe');
      await pumpEventQueue();
      expect(calls.map((c) => c.method).toList(), <String>[
        'sound',
      ], reason: 'haptics off, sound on: expected one sound call; got $calls');
      expect((calls.single.arguments as Map)['id'], 'qc_probe');
    });

    for (final bool haptics in <bool>[true, false]) {
      test('sound off (haptics $haptics): nothing is invoked', () async {
        final List<MethodCall> calls = _record();
        final PlatformFeedbackService service = PlatformFeedbackService(
          FeedbackSettings.forTest(haptics: haptics, sound: false),
          _channel,
        );
        (service as PhraseSoundPlayer).playPhrase('qc_probe');
        await pumpEventQueue();
        expect(
          calls,
          isEmpty,
          reason: 'sound switch off must silence playPhrase; got $calls',
        );
      });
    }

    test('the switch is read at call time: off then on', () async {
      final List<MethodCall> calls = _record();
      final FeedbackSettings settings = FeedbackSettings.forTest();
      final PlatformFeedbackService service = PlatformFeedbackService(
        settings,
        _channel,
      );
      settings.sound = false;
      (service as PhraseSoundPlayer).playPhrase('qc_probe');
      await pumpEventQueue();
      expect(calls, isEmpty, reason: 'played while sound was off: $calls');
      settings.sound = true;
      service.playPhrase('qc_probe');
      await pumpEventQueue();
      expect(
        calls,
        hasLength(1),
        reason: 'did not play after sound on: $calls',
      );
    });

    test('a platform error does not escape', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (MethodCall call) async {
            throw PlatformException(code: 'boom');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_channel, null),
      );
      final PlatformFeedbackService service = PlatformFeedbackService(
        FeedbackSettings.forTest(),
        _channel,
      );
      (service as PhraseSoundPlayer).playPhrase('qc_probe');
      await pumpEventQueue();
    });
  });

  group('MainActivity.kt', () {
    String kotlin() => File(
      p.join(
        _packageRoot().path,
        'android',
        'app',
        'src',
        'main',
        'kotlin',
        'app',
        'fayad',
        'ludo',
        'MainActivity.kt',
      ),
    ).readAsStringSync();

    String block(String src) {
      final int start = src.indexOf('soundResources');
      expect(
        start,
        isNonNegative,
        reason: 'no soundResources in MainActivity.kt',
      );
      final int open = src.indexOf('mapOf(', start);
      final int close = src.indexOf('\n    )', open);
      expect(open, isNonNegative);
      expect(
        close,
        greaterThan(open),
        reason: 'soundResources map is not closed',
      );
      return src.substring(open, close);
    }

    test('every qc_ sound id maps to R.raw.<same id> in soundResources', () {
      final String map = block(kotlin());
      for (final String sound in _allSoundIds()) {
        expect(
          RegExp('"$sound"\\s+to\\s+R\\.raw\\.$sound\\s*,').hasMatch(map),
          isTrue,
          reason: 'soundResources has no "$sound" to R.raw.$sound entry',
        );
      }
    });

    test('every qc_ key in Kotlin is in the table and maps to itself', () {
      final String map = block(kotlin());
      final Set<String> known = _allSoundIds();
      for (final RegExpMatch m in RegExp(
        r'"(qc_[A-Za-z0-9_]*)"\s+to\s+R\.raw\.(\w+)',
      ).allMatches(map)) {
        expect(
          known,
          contains(m.group(1)),
          reason: 'Kotlin maps "${m.group(1)}" but no pool names it',
        );
        expect(
          m.group(2),
          m.group(1),
          reason: 'Kotlin maps "${m.group(1)}" to R.raw.${m.group(2)}',
        );
      }
    });

    test('the existing fb_ ids are still mapped', () {
      final String map = block(kotlin());
      for (final String id in FeedbackCue.values.map((c) => c.id)) {
        // X250 (order 766): voice_declined is haptic only, like tap.
        if (id == 'tap' || id == 'invalid_tap' || id == 'voice_declined') {
          continue;
        }
        expect(
          map,
          contains('"$id"'),
          reason: 'soundResources lost the cue id "$id"',
        );
      }
    });

    test('no two FeedbackCue values share a sound file in soundResources', () {
      final String map = block(kotlin());
      final Map<String, String> cueToResource = <String, String>{};
      for (final RegExpMatch m in RegExp(
        r'"([a-z0-9_]+)"\s+to\s+R\.raw\.(\w+)',
      ).allMatches(map)) {
        cueToResource[m.group(1)!] = m.group(2)!;
      }
      final Map<String, FeedbackCue> resourceOwner = <String, FeedbackCue>{};
      for (final FeedbackCue cue in FeedbackCue.values) {
        if (cue == FeedbackCue.tap || cue == FeedbackCue.invalidTap) {
          continue;
        }
        // X250: the voice cues reuse game clips by design (DESIGN-X250
        // section 8), and voiceDeclined is haptic only. They ship behind
        // the voice flag; giving them clips of their own is open work.
        if (cue.name.startsWith('voice')) {
          continue;
        }
        final String? resource = cueToResource[cue.id];
        expect(
          resource,
          isNotNull,
          reason:
              'soundResources has no R.raw entry for FeedbackCue.${cue.name} ("${cue.id}")',
        );
        if (resource != null) {
          expect(
            resourceOwner.containsKey(resource),
            isFalse,
            reason:
                'FeedbackCue.${cue.name} and '
                'FeedbackCue.${resourceOwner[resource]?.name} share sound '
                'file R.raw.$resource (X-A11Y-1 requires one sound per event)',
          );
          resourceOwner[resource] = cue;
        }
      }
    });

    test('no pizzicato, bell, or casino chip file is used in QC_CLIPS', () {
      final String builder = File(
        p.join(_packageRoot().path, 'tool', 'build_feedback_sounds.py'),
      ).readAsStringSync();
      final int qcStart = builder.indexOf('QC_CLIPS = [');
      expect(qcStart, isNonNegative, reason: 'QC_CLIPS missing in builder');
      final int qcEnd = builder.indexOf('\n]', qcStart);
      expect(qcEnd, greaterThan(qcStart), reason: 'QC_CLIPS not closed');
      final String qcBlock = builder.substring(qcStart, qcEnd).toLowerCase();
      for (final String forbidden in <String>[
        'pizzi',
        'bell',
        'chips-',
        'casino',
      ]) {
        expect(
          qcBlock,
          isNot(contains(forbidden)),
          reason: 'QC_CLIPS must not reference "$forbidden": $qcBlock',
        );
      }
    });
  });

  group('race_me voice line (order 761 part A)', () {
    const String clip = 'qc_race_me';

    File wavFile() => File(
      p.join(
        _packageRoot().path,
        'android',
        'app',
        'src',
        'main',
        'res',
        'raw',
        '$clip.wav',
      ),
    );

    // Walks the RIFF chunks; returns null (after a failed expect) when the
    // clip is missing or is not a RIFF/WAVE file, so the caller stops there.
    ({int channels, int rate, int bits, int format, Int16List samples})?
    readWav() {
      final File f = wavFile();
      expect(f.existsSync(), isTrue, reason: 'clip missing: ${f.path}');
      if (!f.existsSync()) {
        return null;
      }
      final Uint8List bytes = f.readAsBytesSync();
      final bool riff =
          bytes.length >= 12 &&
          String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
          String.fromCharCodes(bytes.sublist(8, 12)) == 'WAVE';
      expect(riff, isTrue, reason: '${f.path} is not a RIFF/WAVE file');
      if (!riff) {
        return null;
      }
      final ByteData view = ByteData.sublistView(bytes);
      int? channels, rate, bits, format;
      Int16List? samples;
      int pos = 12;
      while (pos + 8 <= bytes.length) {
        final String id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
        final int size = view.getUint32(pos + 4, Endian.little);
        final int body = pos + 8;
        if (id == 'fmt ' && body + 16 <= bytes.length) {
          format = view.getUint16(body, Endian.little);
          channels = view.getUint16(body + 2, Endian.little);
          rate = view.getUint32(body + 4, Endian.little);
          bits = view.getUint16(body + 14, Endian.little);
        } else if (id == 'data') {
          final int end = math.min(body + size, bytes.length);
          final int count = (end - body) ~/ 2;
          samples = Int16List(count);
          for (int i = 0; i < count; i++) {
            samples[i] = view.getInt16(body + i * 2, Endian.little);
          }
        }
        pos = body + size + (size.isOdd ? 1 : 0);
      }
      expect(
        format != null && samples != null,
        isTrue,
        reason: '${f.path} lacks a fmt or data chunk',
      );
      if (format == null || samples == null) {
        return null;
      }
      return (
        channels: channels!,
        rate: rate!,
        bits: bits!,
        format: format,
        samples: samples,
      );
    }

    test('race_me pool is exactly [qc_race_me]', () {
      expect(
        kPhraseSoundPools['race_me'],
        <String>[clip],
        reason:
            'kPhraseSoundPools["race_me"] must be exactly [$clip]; '
            'got ${kPhraseSoundPools['race_me']}',
      );
    });

    test('no other row uses qc_race_me', () {
      kPhraseSoundPools.forEach((String id, List<String> pool) {
        if (id == 'race_me') {
          return;
        }
        expect(
          pool,
          isNot(contains(clip)),
          reason: 'row "$id" lists $clip, which belongs to race_me only: $pool',
        );
      });
    });

    test('the clip is mono s16 44.1 kHz PCM', () {
      final w = readWav();
      if (w == null) {
        return;
      }
      expect(w.format, 1, reason: '$clip: format tag ${w.format}, want 1 PCM');
      expect(w.channels, 1, reason: '$clip: ${w.channels} channels, want 1');
      expect(w.rate, 44100, reason: '$clip: rate ${w.rate} Hz, want 44100');
      expect(w.bits, 16, reason: '$clip: ${w.bits} bits, want 16');
    });

    test('the clip lasts 1.0 to 3.5 seconds', () {
      final w = readWav();
      if (w == null) {
        return;
      }
      final double seconds = w.samples.length / 44100;
      expect(
        seconds,
        inInclusiveRange(1.0, 3.5),
        reason: '$clip lasts $seconds s over ${w.samples.length} samples',
      );
    });

    test('the clip is not silent: peak above 0.1 of full scale', () {
      final w = readWav();
      if (w == null) {
        return;
      }
      int peak = 0;
      for (final int s in w.samples) {
        peak = math.max(peak, s == -32768 ? 32768 : s.abs());
      }
      expect(
        peak / 32768,
        greaterThan(0.1),
        reason: '$clip peak is ${peak / 32768} of full scale, want > 0.1',
      );
    });

    test('the clip is not clipped flat: under 1% of samples at full scale', () {
      final w = readWav();
      if (w == null) {
        return;
      }
      final int full = w.samples
          .where((int s) => s >= 32767 || s <= -32768)
          .length;
      expect(
        w.samples,
        isNotEmpty,
        reason: '$clip has no samples to measure clipping on',
      );
      expect(
        full / math.max(1, w.samples.length),
        lessThan(0.01),
        reason:
            '$clip has $full of ${w.samples.length} samples at full scale, '
            'want under 1%',
      );
    });

    test('MainActivity.kt maps "qc_race_me" to R.raw.qc_race_me', () {
      final String src = File(
        p.join(
          _packageRoot().path,
          'android',
          'app',
          'src',
          'main',
          'kotlin',
          'app',
          'fayad',
          'ludo',
          'MainActivity.kt',
        ),
      ).readAsStringSync();
      expect(
        RegExp('"$clip"\\s+to\\s+R\\.raw\\.$clip\\b').hasMatch(src),
        isTrue,
        reason: 'MainActivity.kt has no "$clip" to R.raw.$clip entry',
      );
    });

    test('SOURCES.md mentions qc_race_me and does not claim CC0 for it', () {
      final File f = File(
        p.join(_packageRoot().path, 'tool', 'sounds', 'SOURCES.md'),
      );
      expect(f.existsSync(), isTrue, reason: 'missing ${f.path}');
      if (!f.existsSync()) {
        return;
      }
      final List<String> lines = f.readAsLinesSync();
      final List<int> hits = <int>[
        for (int i = 0; i < lines.length; i++)
          if (lines[i].contains(clip)) i,
      ];
      expect(
        hits,
        isNotEmpty,
        reason: 'SOURCES.md does not mention $clip anywhere',
      );
      for (final int i in hits) {
        // A table row is judged alone; prose is judged as its paragraph.
        final StringBuffer text = StringBuffer(lines[i]);
        if (!lines[i].trimLeft().startsWith('|')) {
          for (int j = i - 1; j >= 0 && lines[j].trim().isNotEmpty; j--) {
            text.write(' ${lines[j]}');
          }
          for (
            int j = i + 1;
            j < lines.length && lines[j].trim().isNotEmpty;
            j++
          ) {
            text.write(' ${lines[j]}');
          }
        }
        // "NOT CC0" is the required denial; any other CC0 is a claim.
        final String claim = text.toString().replaceAll(
          RegExp(
            r'\b(not|never|no)\b[\s:,-]*(under\s+)?CC0',
            caseSensitive: false,
          ),
          '',
        );
        expect(
          claim.toUpperCase(),
          isNot(contains('CC0')),
          reason: 'SOURCES.md line ${i + 1} claims CC0 for $clip: $text',
        );
      }
    });
  });

  group('GameScreen plays one bite when a line is shown', () {
    Future<(RollTrayDrive, _FakeService)> mount(
      WidgetTester tester, {
      int seed = 754,
    }) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await connectPlaying(
        tester,
        turn: awaitRollTurn(2),
        seats: quadSeats(mySeat: 0),
        mySeat: 0,
        players: 4,
      );
      final _FakeService service = _FakeService();
      await tester.pumpWidget(
        rollTrayHarness(
          FeedbackScope(
            settings: FeedbackSettings.forTest(),
            service: service,
            child: GameScreen(
              controller: drive.controller,
              phraseRandom: math.Random(seed),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return (drive, service);
    }

    testWidgets('a known id from a seat plays once, a member of its pool', (
      tester,
    ) async {
      for (final String id in kQuickChatIds) {
        final (RollTrayDrive drive, _FakeService service) = await mount(tester);
        final Scn s = Scn('shown $id seed 754', tester, drive);
        await s.pushEmote(1, id);
        await s.pump(const Duration(milliseconds: 100));
        expect(
          service.phrases,
          hasLength(1),
          reason: s.why(
            'exactly one playPhrase for "$id"; got ${service.phrases}',
          ),
        );
        expect(
          kPhraseSoundPools[id],
          contains(service.phrases.single),
          reason: s.why(
            'sound for "$id" is in its pool; got ${service.phrases}',
          ),
        );
        await releaseGame(tester, drive);
      }
    });

    testWidgets('my own line plays too', (tester) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('own line', tester, drive);
      await s.pushEmote(0, 'nice');
      await s.pump(const Duration(milliseconds: 100));
      expect(
        service.phrases,
        hasLength(1),
        reason: s.why('one bite for my own line'),
      );
      expect(kPhraseSoundPools['nice'], contains(service.phrases.single));
      await releaseGame(tester, drive);
    });

    testWidgets('same seed, same id: same bite on a second run', (
      tester,
    ) async {
      final List<String> runs = <String>[];
      for (int run = 0; run < 2; run++) {
        final (RollTrayDrive drive, _FakeService service) = await mount(
          tester,
          seed: 251,
        );
        final Scn s = Scn('seeded run $run', tester, drive);
        await s.pushEmote(1, 'hi');
        await s.pump(const Duration(milliseconds: 100));
        runs.add(service.phrases.join(','));
        await releaseGame(tester, drive);
      }
      expect(runs[0], runs[1], reason: 'seed 251 gave $runs for id "hi"');
      expect(runs[0], isNotEmpty);
    });

    testWidgets('an unknown id plays nothing', (tester) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('unknown id', tester, drive);
      for (final String id in <String>['not_a_phrase', '', 'HI', 'qc_hi']) {
        await s.pushEmote(1, id);
        await s.pump(const Duration(milliseconds: 100));
      }
      expect(
        service.phrases,
        isEmpty,
        reason: s.why('no playPhrase for unknown ids; got ${service.phrases}'),
      );
      await releaseGame(tester, drive);
    });

    testWidgets('an unknown seat plays nothing', (tester) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('unknown seat', tester, drive);
      await s.pushEmote(9, 'hi');
      await s.pump(const Duration(milliseconds: 100));
      expect(
        service.phrases,
        isEmpty,
        reason: s.why('no playPhrase for seat 9; got ${service.phrases}'),
      );
      await releaseGame(tester, drive);
    });

    testWidgets('a malformed frame (no id, string seat) plays nothing', (
      tester,
    ) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('malformed', tester, drive);
      await s.pushEmote(1, null);
      await s.pushEmote('1', 'hi');
      await s.pump(const Duration(milliseconds: 100));
      expect(
        service.phrases,
        isEmpty,
        reason: s.why('no playPhrase; got ${service.phrases}'),
      );
      await releaseGame(tester, drive);
    });

    testWidgets('a muted chat plays nothing for another seat', (tester) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('muted chat', tester, drive);
      await tester.tap(find.byKey(const Key('game-chat-button')));
      await tester.pump();
      await s.pump(const Duration(milliseconds: 400));
      final Finder keyed = find.byKey(const Key('quick-chat-mute'));
      final Finder sw = tester.widget(keyed) is Switch
          ? keyed
          : find.descendant(of: keyed, matching: find.byType(Switch));
      await tester.tap(sw);
      await tester.pump();
      await s.pump(const Duration(milliseconds: 300));
      await tester.tapAt(const Offset(180, 20));
      await tester.pump();
      await s.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('quick-chat-sheet')), findsNothing);
      await s.pushEmote(1, 'hi');
      await s.pump(const Duration(milliseconds: 2500));
      expect(
        service.phrases,
        isEmpty,
        reason: s.why(
          'muted: no playPhrase for seat 1; got ${service.phrases}',
        ),
      );
      await releaseGame(tester, drive);
    });

    testWidgets('a queued line plays nothing until it is shown, then once', (
      tester,
    ) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('queued then shown', tester, drive);
      await s.pushEmote(1, 'hi');
      await s.pump(const Duration(milliseconds: 50));
      expect(service.phrases, hasLength(1), reason: s.why('first line plays'));
      await s.pushEmote(2, 'nice');
      await s.pump(const Duration(milliseconds: 50));
      expect(
        service.phrases,
        hasLength(1),
        reason: s.why(
          'second line is queued inside the dwell: still 1 bite; '
          'got ${service.phrases}',
        ),
      );
      await s.pump(const Duration(milliseconds: 4000));
      expect(
        service.phrases,
        hasLength(2),
        reason: s.why(
          'queued line shown later: exactly 2 bites; '
          'got ${service.phrases}',
        ),
      );
      expect(kPhraseSoundPools['nice'], contains(service.phrases[1]));
      await releaseGame(tester, drive);
    });

    testWidgets('a typed say line plays no phrase bite', (tester) async {
      final (RollTrayDrive drive, _FakeService service) = await mount(tester);
      final Scn s = Scn('say line', tester, drive);
      await s.push('say', <String, Object?>{'seat': 1, 'text': 'hello there'});
      await s.pump(const Duration(milliseconds: 200));
      expect(
        service.phrases,
        isEmpty,
        reason: s.why('say lines have no sound; got ${service.phrases}'),
      );
      await releaseGame(tester, drive);
    });

    testWidgets('a service that is not a PhraseSoundPlayer is left alone', (
      tester,
    ) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await connectPlaying(
        tester,
        turn: awaitRollTurn(2),
        seats: quadSeats(mySeat: 0),
        mySeat: 0,
        players: 4,
      );
      await tester.pumpWidget(
        rollTrayHarness(
          FeedbackScope(
            settings: FeedbackSettings.forTest(),
            service: drive.feedback,
            child: GameScreen(
              controller: drive.controller,
              phraseRandom: math.Random(1),
            ),
          ),
        ),
      );
      await tester.pump();
      final Scn s = Scn('plain service', tester, drive);
      await s.pushEmote(1, 'hi');
      await s.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      await releaseGame(tester, drive);
    });
  });
}
