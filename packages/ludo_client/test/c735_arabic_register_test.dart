import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Orders 735t and 747t: keeps every Arabic string in app_ar.arb in the
/// Syrian dialect (Sam, X248, 2026-12-04). Order 735 pinned Modern Standard
/// Arabic; order 747 inverted it, so this guard now bans the MSA tells and
/// requires dialect markers. Extend the lists below to widen the guard.

/// MSA tells that must never appear as a whole token in any Arabic value.
/// Whole-token matching: a longer word that merely contains one of these
/// letters (for example "لنا" against "لن") is not a hit.
const Set<String> msaTells = {
  'ماذا',
  'لماذا',
  'سوف',
  'الآن',
  'الان',
  'أين',
  'اين',
  'لن',
  'لم',
  'هذا',
  'هذه',
  'هذان',
  'هذين',
  'ذلك',
  'تلك',
  'الذي',
  'التي',
  'الذين',
  'إن',
  'ممتلئة',
  'تنتظر',
  'ينتظر',
};

/// Single-token dialect markers (Syrian everyday speech).
const Set<String> dialectMarkers = {
  'عم',
  'رح',
  'شو',
  'ليش',
  'وين',
  'مين',
  'كيف',
  'إيمتى',
  'هلق',
  'هلأ',
  'هيك',
  'هاد',
  'هاي',
  'هدول',
  'كتير',
  'شي',
  'بدك',
  'بدي',
  'منشان',
  'لأنو',
  'مو',
  'لسا',
  'يلا',
  'تبع',
};

/// Two-token dialect phrases, each entry is the tokens in order.
const List<List<String>> dialectPhrases = [
  ['ما', 'في'],
];

/// The least number of values that must carry a dialect marker.
const int minDialectValues = 40;

/// Fairness and wagering wording the doctrine bans in Arabic values.
const List<String> bannedFairnessPhrases = [
  'عشوائية مطلقة',
  'مضمونة العدالة',
  'رهان',
  'مراهنة',
  'احتمالات',
];

final RegExp _selectorHeader = RegExp(r'\{\s*\w+\s*,\s*(plural|select)\s*,');
final RegExp _branchOpener = RegExp(r'(=\d+|zero|one|two|few|many|other)\s*\{');
final RegExp _simplePlaceholder = RegExp(r'\{\s*\w+\s*\}');
final RegExp _tatweelAndDiacritics = RegExp('[ـً-ْ]');
final RegExp _separators = RegExp(
  r'[\s.,،!؟?:;«»"'
  "'"
  r'()…]+',
);

/// Reduces an ICU message to its plain text, then to normalised tokens.
List<String> tokenise(String value) {
  var text = value
      .replaceAll(_selectorHeader, ' ')
      .replaceAll(_branchOpener, ' ')
      .replaceAll(_simplePlaceholder, ' ')
      .replaceAll(RegExp(r'[{}]'), ' ')
      .replaceAll(_tatweelAndDiacritics, '');
  text = text.trim();
  return text.split(_separators).where((t) => t.isNotEmpty).toList();
}

/// Returns one description per MSA tell found in [value]; empty when clean.
List<String> registerOffences(String value) {
  final offences = <String>[];
  for (final t in tokenise(value)) {
    if (msaTells.contains(t)) offences.add('MSA tell "$t"');
  }
  return offences;
}

/// True when [value] holds at least one dialect marker as a whole token.
bool hasDialectMarker(String value) {
  final tokens = tokenise(value);
  if (tokens.any(dialectMarkers.contains)) return true;
  for (final phrase in dialectPhrases) {
    for (var i = 0; i + phrase.length <= tokens.length; i++) {
      var match = true;
      for (var j = 0; j < phrase.length; j++) {
        if (tokens[i + j] != phrase[j]) {
          match = false;
          break;
        }
      }
      if (match) return true;
    }
  }
  return false;
}

/// One failure line per register offence in [messages]. No key is exempt.
List<String> registerFailures(Map<String, String> messages) {
  final failures = <String>[];
  for (final e in messages.entries) {
    for (final offence in registerOffences(e.value)) {
      failures.add('${e.key}: $offence in value "${e.value}"');
    }
  }
  return failures;
}

Directory _findPackageRoot() {
  bool isLudoClient(Directory dir) {
    final pubspec = File(p.join(dir.path, 'pubspec.yaml'));
    return pubspec.existsSync() &&
        pubspec
            .readAsStringSync()
            .split('\n')
            .any((line) => line.trim() == 'name: ludo_client');
  }

  final cwd = Directory.current;
  if (isLudoClient(cwd)) return cwd;
  final nested = Directory(p.join(cwd.path, 'packages', 'ludo_client'));
  if (isLudoClient(nested)) return nested;
  var walker = cwd;
  for (var i = 0; i < 8; i++) {
    final parent = walker.parent;
    if (parent.path == walker.path) break;
    if (isLudoClient(parent)) return parent;
    walker = parent;
  }
  fail('could not locate the ludo_client package root from cwd ${cwd.path}');
}

/// The Arabic ARB under test. Set LUDO_AR_ARB to point a run at another file
/// (used to prove the guard fails against the pre-rewrite copy).
File _arabicFile() {
  final override = Platform.environment['LUDO_AR_ARB'];
  if (override != null && override.isNotEmpty) return File(override);
  return File(p.join(_findPackageRoot().path, 'lib', 'l10n', 'app_ar.arb'));
}

Map<String, String> _messages(File file) {
  expect(file.existsSync(), isTrue, reason: 'expected ${file.path} to exist');
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final out = <String, String>{};
  for (final e in decoded.entries) {
    if (e.key.startsWith('@')) continue;
    expect(
      e.value,
      isA<String>(),
      reason: '${file.path}: key "${e.key}" is not a string',
    );
    out[e.key] = e.value as String;
  }
  return out;
}

void main() {
  test('case 1: no MSA tell in any Arabic value', () {
    final file = _arabicFile();
    final ar = _messages(file);
    final failures = registerFailures(ar);
    expect(
      failures,
      isEmpty,
      reason:
          'scenario: register check of ${file.path} (${ar.length} keys); '
          'expected Syrian dialect with no MSA tell, found '
          '${failures.length} offence(s):\n${failures.join('\n')}',
    );
  });

  test('case 1a: at least $minDialectValues values carry a dialect marker', () {
    final file = _arabicFile();
    final ar = _messages(file);
    final withMarker = ar.entries.where((e) => hasDialectMarker(e.value));
    expect(
      withMarker.length,
      greaterThanOrEqualTo(minDialectValues),
      reason:
          'scenario: dialect count of ${file.path} (${ar.length} keys); '
          'expected at least $minDialectValues values with a dialect marker, '
          'found ${withMarker.length}',
    );
  });

  test('case 2: the checker flags known bad and passes known good values', () {
    const bad = <String>[
      'ماذا تريد أن تفعل؟',
      'لماذا غادر اللاعب',
      'سوف تبدأ اللعبة',
      'الآن دورك',
      'أين الغرفة؟',
      'لن تبدأ اللعبة',
      'لم يصل أحد',
      'هذا دورك',
      'هذه غرفتك',
      'اللاعب الذي غادر',
      'الغرفة التي فتحتها',
      'الغرفة ممتلئة',
      'تنتظر أصدقاءك',
      'إنّ الغرفة مغلقة',
    ];
    const good = <String>[
      'شو بدك تعمل؟',
      'عم نستنى أصحابك',
      'رح تبدأ اللعبة هلق',
      'الغرفة ملانة',
      'ما في مكان',
      'لنا غرفة',
      'كل رمية بتنفحص',
    ];
    for (final v in bad) {
      expect(
        registerOffences(v),
        isNotEmpty,
        reason: 'scenario: self-test; expected "$v" to be flagged, was not',
      );
    }
    for (final v in good) {
      expect(
        registerOffences(v),
        isEmpty,
        reason:
            'scenario: self-test; expected "$v" to pass, got '
            '${registerOffences(v)}',
      );
    }
    // ICU syntax must be stripped, with the message text still checked.
    expect(
      registerOffences('{count, plural, =1{ماذا واحد} other{{count} لاعبين}}'),
      isNotEmpty,
      reason: 'scenario: self-test; MSA word inside a plural branch',
    );
    expect(
      registerOffences('{count, plural, =1{لاعب} other{{count} لاعبين}}'),
      isEmpty,
      reason: 'scenario: self-test; clean plural must pass',
    );
  });

  test('case 2b: no key is exempt and dialect markers are counted', () {
    // The old five-key exemption is gone: any key carrying a tell fails.
    for (final k in <String>[
      'chatRaceMe',
      'chatSparrow',
      'chatSakhnoo',
      'chatQalo',
      'chatWhoseAreYou',
      'someOtherKey',
    ]) {
      expect(
        registerFailures(<String, String>{k: 'ماذا'}),
        isNotEmpty,
        reason: 'scenario: synthetic map; expected key "$k" to be checked',
      );
    }
    for (final v in <String>['شو هاد', 'ما في مكان', 'عم يلعب']) {
      expect(
        hasDialectMarker(v),
        isTrue,
        reason: 'scenario: self-test; expected a dialect marker in "$v"',
      );
    }
    for (final v in <String>['إنشاء غرفة', 'ما', 'في الغرفة', 'عمان']) {
      expect(
        hasDialectMarker(v),
        isFalse,
        reason: 'scenario: self-test; expected no dialect marker in "$v"',
      );
    }
  });

  // Case 3 (key parity) is skipped on purpose: arb_placeholder_parity_test.dart
  // already asserts that app_ar.arb and app_en.arb hold exactly the same
  // non-@ keys (enOnly and arOnly both empty), plus placeholder parity.

  test('case 4: no banned fairness or wagering wording in Arabic values', () {
    final file = _arabicFile();
    final ar = _messages(file);
    final failures = <String>[];
    for (final e in ar.entries) {
      for (final phrase in bannedFairnessPhrases) {
        if (e.value.contains(phrase)) {
          failures.add('${e.key}: banned "$phrase" in value "${e.value}"');
        }
      }
    }
    expect(
      failures,
      isEmpty,
      reason:
          'scenario: banned wording check of ${file.path}; expected none, '
          'found:\n${failures.join('\n')}',
    );
  });
}
