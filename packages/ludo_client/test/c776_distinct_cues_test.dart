// Order 776 (X-A11Y-1 part 1), contract items 2 to 4: one sound and one
// vibration per game event, checked over the whole tables in MainActivity.kt,
// every fb_*.wav in res/raw, and the event map in ACCESSIBILITY.md. Nothing
// here is a copied list of ids except where the contract itself names them;
// the ids come from FeedbackCue.values and from the Kotlin tables.
//
// To reproduce a failure: run `flutter test test/c776_distinct_cues_test.dart`
// from packages/ludo_client on the tree named in the failure message. There
// is no randomness; the scenario is the tree's own files.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:path/path.dart' as p;

Directory _packageRoot() {
  bool isLudoClient(Directory dir) {
    final File pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    return pubspec.existsSync() &&
        pubspec
            .readAsStringSync()
            .split('\n')
            .any((String line) => line.trim() == 'name: ludo_client');
  }

  final Directory cwd = Directory.current;
  if (isLudoClient(cwd)) {
    return cwd;
  }
  final Directory nested = Directory(
    p.join(cwd.path, 'packages', 'ludo_client'),
  );
  if (isLudoClient(nested)) {
    return nested;
  }
  Directory walker = cwd;
  for (int i = 0; i < 8; i++) {
    final Directory parent = walker.parent;
    if (parent.path == walker.path) {
      break;
    }
    if (isLudoClient(parent)) {
      return parent;
    }
    walker = parent;
  }
  throw StateError('could not locate ludo_client from cwd ${cwd.path}');
}

String _read(File file) {
  if (!file.existsSync()) {
    throw StateError('missing file ${file.path}');
  }
  return file.readAsStringSync();
}

/// The body of the flat `mapOf(` block declared under [name].
String _mapBody(String source, String name) {
  final RegExpMatch? m = RegExp(
    '$name\\s*:[^=]*=\\s*mapOf\\(\\n([\\s\\S]*?)\\n {4}\\)',
  ).firstMatch(source);
  if (m == null) {
    throw StateError('MainActivity.kt has no flat mapOf block for $name');
  }
  return m.group(1)!;
}

/// id -> the text after `to` for one entry, whitespace normalised.
Map<String, String> _entries(String source, String name) {
  final Map<String, String> out = <String, String>{};
  for (final RegExpMatch m in RegExp(
    r'"([a-z_]+)"\s+to\s+([^\n]+?),?\s*(?:\n|$)',
  ).allMatches(_mapBody(source, name))) {
    out[m.group(1)!] = m.group(2)!.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
  return out;
}

void main() {
  final Directory root = _packageRoot();
  final File kotlin = File(
    p.join(
      root.path,
      'android/app/src/main/kotlin/app/fayad/ludo/MainActivity.kt',
    ),
  );
  final String source = _read(kotlin);
  final Map<String, String> timings = _entries(source, 'hapticTimings');
  final Map<String, String> amplitudes = _entries(source, 'hapticAmplitudes');
  final Map<String, String> sounds = _entries(source, 'soundResources');
  final Map<String, String> volumes = _entries(source, 'soundVolumes');

  const List<String> voiceFour = <String>[
    'voice_ask',
    'voice_accepted',
    'voice_on',
    'voice_off',
  ];

  group('contract 4 (a): no two haptic patterns are the same', () {
    test('hapticTimings and hapticAmplitudes carry the same ids', () {
      expect(
        amplitudes.keys.toSet(),
        timings.keys.toSet(),
        reason: 'each id needs both a timings and an amplitudes entry',
      );
      expect(timings, isNotEmpty, reason: 'parsed no hapticTimings entries');
    });

    test('every (timings, amplitudes) pair belongs to exactly one id', () {
      final Map<String, List<String>> owners = <String, List<String>>{};
      for (final String id in timings.keys) {
        final String key = '${timings[id]} / ${amplitudes[id]}';
        owners.putIfAbsent(key, () => <String>[]).add(id);
      }
      final List<String> clashes = <String>[
        for (final MapEntry<String, List<String>> e in owners.entries)
          if (e.value.length > 1) '${e.value.join(' = ')} share ${e.key}',
      ];
      expect(
        clashes,
        isEmpty,
        reason:
            'order 776 4(a): every id needs a haptic pattern no other id has; '
            'in ${kotlin.path} these ids are identical: $clashes',
      );
    });
  });

  group('contract 4 (b): every sound is the cue\'s own clip', () {
    test('soundResources has entries to check', () {
      expect(sounds, isNotEmpty);
    });

    // Quick-chat bites keep their qc_ file names (X251); every cue id is
    // fb_<id>.
    String clipFor(String key) => key.startsWith('qc_') ? key : 'fb_$key';

    test('each value is R.raw.fb_<its own key> (qc_ bites: R.raw.<key>)', () {
      final List<String> wrong = <String>[
        for (final MapEntry<String, String> e in sounds.entries)
          if (e.value != 'R.raw.${clipFor(e.key)}')
            '${e.key} -> ${e.value} (wanted R.raw.${clipFor(e.key)})',
      ];
      expect(
        wrong,
        isEmpty,
        reason:
            'order 776 4(b): soundResources entries not on their own clip '
            'in ${kotlin.path}: $wrong',
      );
    });

    test('each R.raw clip a value names exists as a file', () {
      final Directory raw = Directory(
        p.join(root.path, 'android/app/src/main/res/raw'),
      );
      final List<String> missing = <String>[
        for (final String id in sounds.keys)
          if (!File(p.join(raw.path, '${clipFor(id)}.wav')).existsSync())
            '${clipFor(id)}.wav',
      ];
      expect(
        missing,
        isEmpty,
        reason: 'soundResources names clips that are not in ${raw.path}',
      );
    });
  });

  group('contract 2: the four voice sounds', () {
    test('voice_ask, voice_accepted, voice_on, voice_off map to their own '
        'clips and have no volume entry', () {
      for (final String id in voiceFour) {
        expect(
          sounds[id],
          'R.raw.fb_$id',
          reason: 'order 776 contract 2: soundResources["$id"]',
        );
        expect(
          volumes.containsKey(id),
          isFalse,
          reason: 'order 776 contract 2: no soundVolumes entry for $id',
        );
      }
    });

    test('voice_declined is absent from soundResources and soundVolumes', () {
      expect(
        sounds.containsKey('voice_declined'),
        isFalse,
        reason: '766 ruling kept by 776: a decline is never heard',
      );
      expect(volumes.containsKey('voice_declined'), isFalse);
    });
  });

  group('contract 3: the five voice vibrations, exact', () {
    const Map<String, List<String>> want = <String, List<String>>{
      'voice_ask': <String>[
        'longArrayOf(0, 30, 50, 30, 50, 30)',
        'intArrayOf(0, 140, 0, 140, 0, 140)',
      ],
      'voice_accepted': <String>[
        'longArrayOf(0, 20, 40, 60)',
        'intArrayOf(0, 100, 0, 200)',
      ],
      'voice_declined': <String>[
        'longArrayOf(0, 60, 50, 20)',
        'intArrayOf(0, 120, 0, 60)',
      ],
      'voice_on': <String>['longArrayOf(0, 26)', 'intArrayOf(0, 130)'],
      'voice_off': <String>[
        'longArrayOf(0, 12, 30, 12)',
        'intArrayOf(0, 60, 0, 40)',
      ],
    };
    for (final MapEntry<String, List<String>> e in want.entries) {
      test('${e.key} timings and amplitudes', () {
        expect(
          timings[e.key],
          e.value[0],
          reason: 'order 776 contract 3: hapticTimings["${e.key}"]',
        );
        expect(
          amplitudes[e.key],
          e.value[1],
          reason: 'order 776 contract 3: hapticAmplitudes["${e.key}"]',
        );
      });
    }
  });

  group('contract 4 (c): no two fb_ clips are byte-identical', () {
    test('every fb_*.wav is distinct', () {
      final Directory raw = Directory(
        p.join(root.path, 'android/app/src/main/res/raw'),
      );
      final List<File> files = raw.listSync().whereType<File>().where((File f) {
        final String n = p.basename(f.path);
        return n.startsWith('fb_') && n.endsWith('.wav');
      }).toList()..sort((File a, File b) => a.path.compareTo(b.path));
      expect(files, isNotEmpty, reason: 'no fb_*.wav in ${raw.path}');
      final Map<String, List<String>> byContent = <String, List<String>>{};
      for (final File f in files) {
        final String key = f.readAsBytesSync().join(',');
        byContent.putIfAbsent(key, () => <String>[]).add(p.basename(f.path));
      }
      final List<String> clashes = <String>[
        for (final List<String> names in byContent.values)
          if (names.length > 1) names.join(' = '),
      ];
      expect(
        clashes,
        isEmpty,
        reason:
            'order 776 4(c): byte-identical clips in ${raw.path}: '
            '$clashes',
      );
    });
  });

  group('contract 4 (d): ACCESSIBILITY.md carries the event map', () {
    final File doc = File(p.join(root.parent.parent.path, 'ACCESSIBILITY.md'));
    final String text = _read(doc);
    final RegExpMatch? head = RegExp(
      r'^## Sounds and vibration[ \t]*$',
      multiLine: true,
    ).firstMatch(text);

    String section() {
      expect(
        head,
        isNotNull,
        reason:
            'order 776 4(d): ${doc.path} needs a "## Sounds and '
            'vibration" heading',
      );
      final String rest = text.substring(head!.end);
      final RegExpMatch? next = RegExp(
        r'^## ',
        multiLine: true,
      ).firstMatch(rest);
      return next == null ? rest : rest.substring(0, next.start);
    }

    /// Table rows of the section, each as its trimmed cells.
    List<List<String>> rows() => <List<String>>[
      for (final String line in section().split('\n'))
        if (line.trimLeft().startsWith('|'))
          line
              .trim()
              .replaceAll(RegExp(r'^\||\|$'), '')
              .split('|')
              .map((String c) => c.trim())
              .toList(),
    ];

    List<String>? rowFor(String id) {
      for (final List<String> cells in rows()) {
        if (cells.any((String c) => c.replaceAll('`', '') == id)) {
          return cells;
        }
      }
      return null;
    }

    test('the section has a table with a header and separator', () {
      final List<List<String>> r = rows();
      expect(
        r.length,
        greaterThanOrEqualTo(3),
        reason: 'the section needs a markdown table; rows found: $r',
      );
    });

    test('every FeedbackCue id has a row, with every cell filled', () {
      final List<String> missing = <String>[];
      final List<String> empty = <String>[];
      for (final FeedbackCue cue in FeedbackCue.values) {
        final List<String>? row = rowFor(cue.id);
        if (row == null) {
          missing.add(cue.id);
        } else if (row.length < 4 || row.any((String c) => c.isEmpty)) {
          empty.add('${cue.id}: $row');
        }
      }
      expect(
        missing,
        isEmpty,
        reason:
            'order 776 4(d): no row under "## Sounds and vibration" in '
            '${doc.path} for ids $missing',
      );
      expect(
        empty,
        isEmpty,
        reason: 'rows need id, event, sound and vibration cells: $empty',
      );
    });

    test(
      'invalid_tap, tap and voice_declined say none in the sound column',
      () {
        for (final String id in <String>[
          'invalid_tap',
          'tap',
          'voice_declined',
        ]) {
          final List<String>? row = rowFor(id);
          expect(row, isNotNull, reason: 'no row for $id in ${doc.path}');
          expect(
            row!.length,
            greaterThanOrEqualTo(4),
            reason: '$id row has too few cells: $row',
          );
          expect(
            row[2].toLowerCase(),
            'none',
            reason:
                'order 776 4(d): sound cell of $id (third cell: id, event, '
                'sound, vibration) must be "none"; row is $row',
          );
        }
      },
    );

    test('every other id describes its sound in words, not none', () {
      const Set<String> silent = <String>{
        'invalid_tap',
        'tap',
        'voice_declined',
      };
      for (final FeedbackCue cue in FeedbackCue.values) {
        if (silent.contains(cue.id)) {
          continue;
        }
        final List<String>? row = rowFor(cue.id);
        if (row == null || row.length < 4) {
          fail('no complete row for ${cue.id} in ${doc.path}: $row');
        }
        expect(
          row[2].toLowerCase(),
          isNot('none'),
          reason: '${cue.id} has a clip, its sound cell cannot be none',
        );
        expect(
          row[2].length,
          greaterThan(3),
          reason: '${cue.id} sound cell must describe the sound: $row',
        );
      }
    });

    test('the doc says sound and vibration each have an in-app switch', () {
      final String lower = text.toLowerCase();
      expect(
        RegExp(r'switch').hasMatch(lower) &&
            lower.contains('sound') &&
            lower.contains('vibration'),
        isTrue,
        reason:
            'order 776 contract 5: ${doc.path} needs a line saying sound '
            'and vibration each have an in-app switch',
      );
    });
  });
}
