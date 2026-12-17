// Order 777 (X-A11Y-1 part 1b): your_turn and no_move mean one thing each.
// Three new cues carry the events that borrowed them: knock (a guest at the
// door), start_asked (a guest asks the host to start) and chat_refused (my
// typed chat line was blocked, or I am muted).
//
// The new enum values do not exist until the implementation lands, so they are
// looked up by name; every test that needs one fails with the scenario in its
// message, the others still run. Files under android/, lib/ and the repository
// root are read as text. There is no randomness: a scenario is the tree's own
// files plus the frames named in the test. To reproduce, run
//   cd packages/ludo_client && flutter test test/c777_split_cues_test.dart \
//     --plain-name '<test name>'
// on the tree named in the failure message.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/install_id.dart';
import 'package:ludo_client/src/lobby_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/net/transport.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';

const String _file = 'c777_split_cues_test.dart';

/// Contract 1: Dart enum name, wire id.
const List<(String, String)> _newCues = <(String, String)>[
  ('knock', 'knock'),
  ('startAsked', 'start_asked'),
  ('chatRefused', 'chat_refused'),
];

/// Contract 4: id -> (timings, amplitudes), as the Kotlin source spells them.
const Map<String, List<String>> _vibrations = <String, List<String>>{
  'knock': <String>['longArrayOf(0, 24, 70, 24)', 'intArrayOf(0, 170, 0, 170)'],
  'start_asked': <String>[
    'longArrayOf(0, 18, 40, 18, 40, 40)',
    'intArrayOf(0, 90, 0, 90, 0, 180)',
  ],
  'chat_refused': <String>[
    'longArrayOf(0, 70, 40, 70)',
    'intArrayOf(0, 160, 0, 160)',
  ],
};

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

FeedbackCue? _cueByName(String name) {
  for (final FeedbackCue cue in FeedbackCue.values) {
    if (cue.name == name) {
      return cue;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// The host lobby rig for (e).
// ---------------------------------------------------------------------------

const String _code = 'K7M2QP';
int _idSeq = 0;

String _frame(String type, Map<String, Object?> data, {String? re}) {
  _idSeq += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'c777-srv-${_idSeq.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

class _Recording implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];
  @override
  void play(FeedbackCue cue) => played.add(cue);
}

class _Connector {
  _Connector(this.transport);
  final FakeTransport transport;
  bool used = false;
  Future<WireTransport> call(Uri url) async {
    if (used) {
      throw StateError('c777 rig: a second connect was not expected');
    }
    used = true;
    return transport;
  }
}

Map<String, Object?> _roomJson() => <String, Object?>{
  'code': _code,
  'state': 'LOBBY',
  'host_seat': 0,
  'players': 4,
  'rules': <String, Object?>{
    'blocks': true,
    'capture_bonus': true,
    'turn_seconds': 45,
  },
  'chain_commit': 'a' * 64,
  'chain_index': 0,
  'game_id': null,
  'client_seeds': null,
  'seats': <Map<String, Object?>>[
    for (final int s in <int>[0, 1])
      <String, Object?>{
        'seat': s,
        'name': s == 0 ? 'Sam' : 'Bob',
        'connected': true,
        'tokens': const <int>[-1, -1, -1, -1],
        'client_seed': null,
        'seed_origin': null,
        'via': s == 0 ? 'host' : 'link',
      },
  ],
  'turn': null,
  'winner': null,
  'seq': 1,
  'open': false,
};

void main() {
  final Directory root = _packageRoot();
  final File kotlin = File(
    p.join(
      root.path,
      'android/app/src/main/kotlin/app/fayad/ludo/MainActivity.kt',
    ),
  );
  final String kt = _read(kotlin);
  final Map<String, String> timings = _entries(kt, 'hapticTimings');
  final Map<String, String> amplitudes = _entries(kt, 'hapticAmplitudes');
  final Map<String, String> sounds = _entries(kt, 'soundResources');
  final Map<String, String> volumes = _entries(kt, 'soundVolumes');

  group('(a) contract 1: three new cues, appended, distinct ids', () {
    for (final (String name, String id) in _newCues) {
      test('FeedbackCue.$name exists with id $id', () {
        final FeedbackCue? cue = _cueByName(name);
        expect(
          cue,
          isNotNull,
          reason:
              'order 777 contract 1: FeedbackCue.$name is missing; '
              'values are ${FeedbackCue.values.map((c) => c.name).toList()}',
        );
        expect(
          cue!.id,
          id,
          reason: 'order 777 contract 1: FeedbackCue.$name must have id $id',
        );
      });
    }

    test('the three are the last three values, in contract order', () {
      final List<String> tail = FeedbackCue.values
          .skip(
            FeedbackCue.values.length >= 3 ? FeedbackCue.values.length - 3 : 0,
          )
          .map((FeedbackCue c) => c.name)
          .toList();
      expect(
        tail,
        <String>[for (final (String n, String _) in _newCues) n],
        reason:
            'order 777 contract 1: appended at the end of the enum; '
            'last three values are $tail',
      );
    });

    test('every id in the enum is unique and no new id equals an old one', () {
      final List<String> ids = <String>[
        for (final FeedbackCue c in FeedbackCue.values) c.id,
      ];
      expect(
        ids.toSet().length,
        ids.length,
        reason: 'duplicate cue ids in FeedbackCue: $ids',
      );
      for (final (String _, String id) in _newCues) {
        expect(
          ids.where((String s) => s == id).length,
          1,
          reason: 'order 777 contract 1: id $id must appear exactly once: $ids',
        );
      }
    });
  });

  group('(b) contract 4: the three vibrations, read from MainActivity.kt', () {
    for (final MapEntry<String, List<String>> e in _vibrations.entries) {
      test('${e.key} timings and amplitudes are exact', () {
        expect(
          timings[e.key],
          e.value[0],
          reason:
              'order 777 contract 4: hapticTimings["${e.key}"] in ${kotlin.path}',
        );
        expect(
          amplitudes[e.key],
          e.value[1],
          reason:
              'order 777 contract 4: hapticAmplitudes["${e.key}"] in ${kotlin.path}',
        );
      });
    }

    test('chat_refused does not reuse no_move, knock does not reuse '
        'your_turn: no two ids share a (timings, amplitudes) pair', () {
      final Map<String, List<String>> owners = <String, List<String>>{};
      for (final String id in timings.keys) {
        owners
            .putIfAbsent('${timings[id]} / ${amplitudes[id]}', () => <String>[])
            .add(id);
      }
      final List<String> clashes = <String>[
        for (final MapEntry<String, List<String>> e in owners.entries)
          if (e.value.length > 1) '${e.value.join(' = ')} share ${e.key}',
      ];
      expect(clashes, isEmpty, reason: 'identical haptic patterns: $clashes');
      for (final String id in _vibrations.keys) {
        expect(
          timings.containsKey(id) && amplitudes.containsKey(id),
          isTrue,
          reason: 'order 777 contract 4: $id needs both table entries',
        );
      }
    });
  });

  group('(c) contract 5: soundResources', () {
    const Map<String, String> want = <String, String>{
      'knock': 'R.raw.fb_knock',
      'start_asked': 'R.raw.fb_start_asked',
      'chat_refused': 'R.raw.fb_chat_refused',
    };
    for (final MapEntry<String, String> e in want.entries) {
      test('soundResources["${e.key}"] is ${e.value}, no volume entry, clip '
          'file present', () {
        expect(
          sounds[e.key],
          e.value,
          reason: 'order 777 contract 5: soundResources in ${kotlin.path}',
        );
        expect(
          volumes.containsKey(e.key),
          isFalse,
          reason: 'order 777 contract 5: no soundVolumes entry for ${e.key}',
        );
        final File clip = File(
          p.join(root.path, 'android/app/src/main/res/raw/fb_${e.key}.wav'),
        );
        expect(
          clip.existsSync(),
          isTrue,
          reason: 'order 777 contract 5: missing ${clip.path}',
        );
      });
    }
  });

  group(
    '(d) contract 2: yourTurn and noMove are played from game_screen only',
    () {
      test('FeedbackCue.yourTurn and FeedbackCue.noMove occur in lib/ only in '
          'feedback.dart and game_screen.dart', () {
        final Directory lib = Directory(p.join(root.path, 'lib'));
        expect(lib.existsSync(), isTrue, reason: 'no ${lib.path}');
        const Set<String> allowed = <String>{
          'feedback.dart',
          'game_screen.dart',
        };
        final RegExp use = RegExp(r'FeedbackCue\s*\.\s*(yourTurn|noMove)\b');
        final List<String> offenders = <String>[];
        for (final FileSystemEntity f in lib.listSync(recursive: true)) {
          if (f is! File || !f.path.endsWith('.dart')) {
            continue;
          }
          if (allowed.contains(p.basename(f.path))) {
            continue;
          }
          final List<String> lines = f.readAsLinesSync();
          for (int i = 0; i < lines.length; i++) {
            if (use.hasMatch(lines[i])) {
              offenders.add(
                '${p.relative(f.path, from: root.path)}:${i + 1}: '
                '${lines[i].trim()}',
              );
            }
          }
        }
        expect(
          offenders,
          isEmpty,
          reason:
              'order 777 contract 2: these call sites still play a cue that '
              'belongs to game_screen.dart: $offenders',
        );
      });

      test('the three new cues are played from their own call sites', () {
        final Map<String, String> site = <String, String>{
          'lib/src/knock_bar.dart': 'FeedbackCue.knock',
          'lib/src/lobby_screen.dart': 'FeedbackCue.startAsked',
          'lib/src/typed_chat.dart': 'FeedbackCue.chatRefused',
        };
        for (final MapEntry<String, String> e in site.entries) {
          final String text = _read(File(p.join(root.path, e.key)));
          expect(
            text.contains(e.value),
            isTrue,
            reason: 'order 777 contract 2: ${e.key} must play ${e.value}',
          );
        }
        final String chat = _read(
          File(p.join(root.path, 'lib/src/typed_chat.dart')),
        );
        expect(
          RegExp(r'FeedbackCue\.chatRefused').allMatches(chat).length,
          3,
          reason:
              'order 777 contract 2: typed_chat.dart plays chatRefused in the '
              'blocked, muted and no-sheet places (three call sites)',
        );
      });
    },
  );

  group('(e) the host lobby plays exactly startAsked for start_asked', () {
    late String install;
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      install = await installId();
    });
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{
        kInstallIdKey: install,
      });
    });

    testWidgets('start_asked push plays [startAsked] and no other cue', (
      WidgetTester tester,
    ) async {
      const String name =
          'start_asked push plays [startAsked] and no other cue';
      final List<String> pushed = <String>[];
      final FakeTransport transport = FakeTransport();
      final _Connector connector = _Connector(transport);
      final RoomController controller = RoomController(
        serverUrl: Uri.parse('wss://c777.invalid/ws'),
        connect: connector.call,
        autoReconnectDelays: const <Duration>[],
        clock: () => DateTime.utc(2026, 12, 17, 9),
      );
      final _Recording feedback = _Recording();
      String why() =>
          'scenario "$name"; pushed ${pushed.join(' | ')}; played '
          '${feedback.played.map((FeedbackCue c) => c.id).toList()}. '
          "reproduce: cd packages/ludo_client && flutter test test/$_file "
          "--plain-name '$name'";
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(360 * 3, 640 * 3);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            locale: const Locale('en'),
            supportedLocales: appSupportedLocales,
            localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: FeedbackScope(
              settings: FeedbackSettings.forTest(),
              service: feedback,
              child: LobbyScreen(
                controller: controller,
                action: LobbyAction.create,
                code: null,
                playerName: 'Sam',
                players: 4,
                open: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final String reqId =
            (jsonDecode(transport.sentRaw.last) as Map<String, Object?>)['id']!
                as String;
        transport.pushText(
          _frame('seat_assigned', <String, Object?>{
            'seat': 0,
            'seat_token': 'tok-c777-001',
          }),
        );
        transport.pushText(_frame('room', _roomJson(), re: reqId));
        pushed.add('seat_assigned + room(host, 2 of 4 seated)');
        await tester.pump();
        await tester.pump();
        expect(
          controller.phase,
          RoomPhase.connected,
          reason: 'fixture: expected connected. ${why()}',
        );
        expect(
          feedback.played,
          isEmpty,
          reason: 'fixture: no cue before the push. ${why()}',
        );

        final FeedbackCue? startAsked = _cueByName('startAsked');
        transport.pushText(
          _frame('start_asked', <String, Object?>{'seat': 1, 'name': 'Zaidx'}),
        );
        pushed.add('start_asked(seat 1, Zaidx)');
        await tester.pump();
        await tester.pump();
        expect(
          startAsked,
          isNotNull,
          reason:
              'order 777 contract 1: FeedbackCue.startAsked is missing. '
              '${why()}',
        );
        expect(
          feedback.played,
          <FeedbackCue>[startAsked!],
          reason:
              'order 777 contract 2: the host hears exactly one startAsked '
              'and no yourTurn. ${why()}',
        );
        expect(tester.takeException(), isNull, reason: why());
      } finally {
        controller.dispose();
        await tester.pump(const Duration(seconds: 11));
      }
    });
  });

  group('(f) ACCESSIBILITY.md: one event per sound', () {
    final File doc = File(p.join(root.parent.parent.path, 'ACCESSIBILITY.md'));
    final String text = _read(doc);
    final RegExpMatch? head = RegExp(
      r'^## Sounds and vibration[ \t]*$',
      multiLine: true,
    ).firstMatch(text);

    String section() {
      expect(head, isNotNull, reason: '${doc.path} needs the heading');
      final String rest = text.substring(head!.end);
      final RegExpMatch? next = RegExp(
        r'^## ',
        multiLine: true,
      ).firstMatch(rest);
      return next == null ? rest : rest.substring(0, next.start);
    }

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
        if (cells.isNotEmpty && cells.first.replaceAll('`', '') == id) {
          return cells;
        }
      }
      return null;
    }

    for (final String id in <String>['your_turn', 'no_move']) {
      test('the $id event text mentions no knock, start or chat', () {
        final List<String>? row = rowFor(id);
        expect(row, isNotNull, reason: 'no row for $id in ${doc.path}');
        expect(row!.length, greaterThanOrEqualTo(4), reason: 'row: $row');
        final String event = row[1].toLowerCase();
        for (final String word in <String>['knock', 'start', 'chat', 'also']) {
          expect(
            event.contains(word),
            isFalse,
            reason:
                'order 777 contract 6: the $id event cell still says '
                '"$word": ${row[1]}',
          );
        }
      });
    }

    for (final (String _, String id) in _newCues) {
      test('$id has a complete row: event, sound and vibration in words', () {
        final List<String>? row = rowFor(id);
        expect(
          row,
          isNotNull,
          reason: 'order 777 contract 6: no row for $id in ${doc.path}',
        );
        expect(row!.length, greaterThanOrEqualTo(4), reason: 'row: $row');
        for (int i = 1; i < 4; i++) {
          expect(
            row[i].length,
            greaterThan(3),
            reason:
                'order 777 contract 6: cell $i of the $id row is empty '
                'or too short: $row',
          );
          expect(
            row[i].toLowerCase(),
            isNot('none'),
            reason: '$id has a sound and a vibration: $row',
          );
        }
      });
    }

    test('no row carries an also clause, and '
        'the "two cues still cover" paragraph is gone', () {
      final String lower = section().toLowerCase();
      expect(
        lower.contains('still cover'),
        isFalse,
        reason:
            'order 777 contract 6: the paragraph saying two cues still cover '
            'more than one event must be replaced',
      );
      expect(
        lower.contains('being split'),
        isFalse,
        reason: 'order 777 contract 6: nothing is "being split" any more',
      );
      expect(
        lower.contains('own sound'),
        isTrue,
        reason:
            'order 777 contract 6: the section must say every event has its '
            'own sound and vibration',
      );
      for (final List<String> row in rows()) {
        if (row.length >= 2) {
          expect(
            row[1].toLowerCase().contains('also '),
            isFalse,
            reason: 'a row still carries an "also" clause: $row',
          );
        }
      }
    });
  });
}
