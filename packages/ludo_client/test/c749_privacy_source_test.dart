// Source scan for order 749 (X249) item 5: nothing typed or received is ever
// written to disk, a log line or an error string. Written from the order text
// alone. The scan looks at the shape of the code, not at what it does; the run
// time half (preferences, debugPrint) is in c749_sheet_test.dart.
//
// The scan reads lib/src/typed_chat.dart in full and, in the other files the
// order names, only the lines that mention typed chat, so existing code is not
// judged. It does not compile-depend on anything: a missing typed_chat.dart is
// a plain failure that says so.
//
// Every failure names the file, the line number and the line, so it replays.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const String _typed = 'lib/src/typed_chat.dart';

const List<String> _touched = <String>[
  'lib/src/typed_chat.dart',
  'lib/src/quick_chat.dart',
  'lib/src/game_screen.dart',
  'lib/src/net/connection.dart',
  'lib/src/net/room_controller.dart',
];

final RegExp _logCall = RegExp(
  r'(^|[^A-Za-z0-9_])(print|debugPrint|log|debugPrintStack|developer\.log|stderr\.write(ln)?|stdout\.write(ln)?)\s*\(',
);

final RegExp _typedWord = RegExp(
  r'(typed|\bsay\b|sendSay|normalizeSay|SayOutcome|draft)',
  caseSensitive: false,
);

List<String> _lines(String path) {
  final File f = File(path);
  expect(
    f.existsSync(),
    isTrue,
    reason:
        'expected $path to exist (order 749 file list); the scan cannot run '
        'without it',
  );
  return f.readAsLinesSync();
}

bool _isComment(String line) {
  final String t = line.trimLeft();
  return t.startsWith('//') || t.startsWith('*') || t.startsWith('/*');
}

void main() {
  test('typed_chat.dart exists', () {
    expect(
      File(_typed).existsSync(),
      isTrue,
      reason: 'order 749 puts the pure helpers in $_typed',
    );
  });

  test('typed_chat.dart has no print, debugPrint, log or stream write', () {
    final List<String> lines = _lines(_typed);
    for (int i = 0; i < lines.length; i++) {
      if (_isComment(lines[i])) {
        continue;
      }
      expect(
        _logCall.hasMatch(lines[i]),
        isFalse,
        reason: '$_typed:${i + 1} calls a logging function: ${lines[i].trim()}',
      );
    }
  });

  test('typed_chat.dart imports no logging, io or storage library', () {
    final List<String> lines = _lines(_typed);
    for (int i = 0; i < lines.length; i++) {
      final String l = lines[i].trim();
      if (!l.startsWith('import ') && !l.startsWith('export ')) {
        continue;
      }
      for (final String banned in <String>[
        'dart:developer',
        'dart:io',
        'package:logging',
        'package:shared_preferences',
        'package:flutter/foundation.dart',
        'package:path_provider',
      ]) {
        // foundation only for debugPrint matters; a bare `show` of something
        // else is allowed.
        if (l.contains(banned) &&
            !(banned == 'package:flutter/foundation.dart' &&
                l.contains(' show ') &&
                !l.contains('debugPrint'))) {
          fail('$_typed:${i + 1} imports $banned, a way to log or store: $l');
        }
      }
    }
  });

  test('typed_chat.dart holds no preference or file write', () {
    final List<String> lines = _lines(_typed);
    final RegExp store = RegExp(
      r'(SharedPreferences|\.setString|\.setStringList|\.setInt|\.setBool|writeAsString|writeAsBytes|openWrite|File\()',
    );
    for (int i = 0; i < lines.length; i++) {
      if (_isComment(lines[i])) {
        continue;
      }
      expect(
        store.hasMatch(lines[i]),
        isFalse,
        reason: '$_typed:${i + 1} stores something: ${lines[i].trim()}',
      );
    }
  });

  test('typed_chat.dart builds no error or exception from a text variable', () {
    final List<String> lines = _lines(_typed);
    final RegExp raising = RegExp(
      r'(throw\b|Exception\(|StateError\(|ArgumentError(\.value)?\(|FormatException\(|assert\()',
    );
    for (int i = 0; i < lines.length; i++) {
      final String l = lines[i];
      if (_isComment(l) || !raising.hasMatch(l)) {
        continue;
      }
      expect(
        l.contains(r'$') || l.contains('.value('),
        isFalse,
        reason:
            '$_typed:${i + 1} builds an error that can carry the text: '
            '${l.trim()}',
      );
    }
  });

  for (final String path in _touched) {
    test('$path: no log call on a line that mentions typed chat', () {
      final List<String> lines = _lines(path);
      for (int i = 0; i < lines.length; i++) {
        final String l = lines[i];
        if (_isComment(l)) {
          continue;
        }
        if (_logCall.hasMatch(l) && _typedWord.hasMatch(l)) {
          fail(
            '$path:${i + 1} logs on a typed chat line (the text must never '
            'reach a log): ${l.trim()}',
          );
        }
      }
    });

    test('$path: no error built from typed chat text', () {
      final List<String> lines = _lines(path);
      final RegExp raising = RegExp(
        r'(throw\b|Exception\(|StateError\(|ArgumentError\(|FormatException\()',
      );
      final RegExp textVar = RegExp(
        r'\$\{?(text|raw|line|draft|typed|say)\b',
        caseSensitive: false,
      );
      for (int i = 0; i < lines.length; i++) {
        final String l = lines[i];
        if (_isComment(l)) {
          continue;
        }
        if (raising.hasMatch(l) && textVar.hasMatch(l)) {
          fail(
            '$path:${i + 1} puts a text variable into an error: ${l.trim()}',
          );
        }
      }
    });

    test('$path: no preference or file write on a typed chat line', () {
      final List<String> lines = _lines(path);
      final RegExp store = RegExp(
        r'(\.setString|\.setStringList|\.setInt|\.setBool|writeAsString|writeAsBytes|openWrite)',
      );
      for (int i = 0; i < lines.length; i++) {
        final String l = lines[i];
        if (_isComment(l)) {
          continue;
        }
        if (store.hasMatch(l) && _typedWord.hasMatch(l)) {
          fail('$path:${i + 1} stores on a typed chat line: ${l.trim()}');
        }
      }
    });
  }

  test('no source file keys a preference by typed chat', () {
    final List<String> hits = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib/src',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) {
        continue;
      }
      final List<String> lines = e.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String l = lines[i];
        if (_isComment(l)) {
          continue;
        }
        if (RegExp(
              r'''['"](typed_?chat|typed[_-]?draft|chat[_-]?draft|say[_-]?draft|last[_-]?typed|typed[_-]?line)''',
              caseSensitive: false,
            ).hasMatch(l) &&
            RegExp(r'(prefs|preferences|SharedPreferences)').hasMatch(l)) {
          hits.add('${e.path}:${i + 1}: ${l.trim()}');
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason: 'a preference key for typed chat text was found: $hits',
    );
  });

  test('the mailto report is the only place a received line leaves memory', () {
    // A received line may go to the user's own mail action and nowhere else:
    // no lib file may pass the typed text to a persistence or telemetry call.
    final List<String> hits = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib/src',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) {
        continue;
      }
      final List<String> lines = e.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        final String l = lines[i];
        if (_isComment(l)) {
          continue;
        }
        if (RegExp(
              r'(analytics|telemetry|Crashlytics|recordError|reportError|Sentry)',
              caseSensitive: false,
            ).hasMatch(l) &&
            _typedWord.hasMatch(l)) {
          hits.add('${e.path}:${i + 1}: ${l.trim()}');
        }
      }
    }
    expect(hits, isEmpty, reason: 'typed text near telemetry: $hits');
  });
}
