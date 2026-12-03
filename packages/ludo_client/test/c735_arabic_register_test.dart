import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Order 735t: keeps every Arabic string in app_ar.arb in one register
/// (Modern Standard Arabic). Extend the lists below to widen the guard.

/// Colloquial tokens that must never appear as a whole token.
const Set<String> colloquialTokens = {
  'عم',
  'رح',
  'بدك',
  'شو',
  'هلق',
  'هلأ',
  'هيك',
  'مين',
  'وين',
  'ليش',
  'كتير',
  'حدا',
  'اللي',
  'يللي',
  'بس',
  'مش',
  'مو',
  'فيك',
  'يلا',
  'خلي',
  'خلص',
  'لسا',
  'هون',
  'هنيك',
  'منشان',
  'مشان',
  'تبع',
  'هاد',
  'هاي',
  'هيدا',
  'لأنو',
  'تانية',
  'شي',
  'يفوتوا',
};

/// A token starting with any of these prefixes is flagged.
///
/// Known false positive: "هالة" (a real MSA given name and word) starts with
/// هال and is flagged. None of the shipped strings use it; if one ever needs
/// it, narrow this list rather than weakening the guard elsewhere.
const List<String> colloquialPrefixes = ['هال', 'عهال'];

/// Colloquial imperfect forms with the dialectal `ب` prefix.
const Set<String> colloquialImperfects = {
  'بيقدر',
  'بتقدر',
  'بتكتب',
  'بيكتب',
  'بيستنى',
  'بتستنى',
  'بيضل',
  'بتضل',
  'بيبعتلك',
  'بنمسح',
};

/// Two-token colloquial phrases, each entry is the tokens in order.
const List<List<String>> colloquialPhrases = [
  ['ما', 'في'],
];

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

/// Returns one description per offence found in [value]; empty when clean.
List<String> registerOffences(String value) {
  final tokens = tokenise(value);
  final offences = <String>[];
  for (final t in tokens) {
    if (colloquialTokens.contains(t)) {
      offences.add('colloquial token "$t"');
    } else if (colloquialImperfects.contains(t)) {
      offences.add('colloquial imperfect form "$t"');
    } else if (colloquialPrefixes.any(t.startsWith)) {
      offences.add('colloquial prefix in token "$t"');
    }
  }
  for (final phrase in colloquialPhrases) {
    for (var i = 0; i + phrase.length <= tokens.length; i++) {
      var match = true;
      for (var j = 0; j < phrase.length; j++) {
        if (tokens[i + j] != phrase[j]) {
          match = false;
          break;
        }
      }
      if (match) offences.add('colloquial phrase "${phrase.join(' ')}"');
    }
  }
  return offences;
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
  test('case 1: no colloquial token in any Arabic value', () {
    final file = _arabicFile();
    final ar = _messages(file);
    final failures = <String>[];
    for (final e in ar.entries) {
      for (final offence in registerOffences(e.value)) {
        failures.add('${e.key}: $offence in value "${e.value}"');
      }
    }
    expect(
      failures,
      isEmpty,
      reason:
          'scenario: register check of ${file.path} (${ar.length} keys); '
          'expected only Modern Standard Arabic, found '
          '${failures.length} offence(s):\n${failures.join('\n')}',
    );
  });

  test('case 2: the checker flags known bad and passes known good values', () {
    const bad = <String>[
      'عم نستنى أصحابك يفوتوا',
      'رح تطلع من هاللعبة',
      'تسجيل الدخول مو متاح هلق',
      'ما في مكان',
    ];
    const good = <String>[
      'ننتظر انضمام أصدقائك',
      'إنشاء غرفة',
      'كل رمية قابلة للتحقق',
      'ليس هذه المرة!',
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
      registerOffences('{count, plural, =1{مش واحد} other{{count} لاعبين}}'),
      isNotEmpty,
      reason: 'scenario: self-test; colloquial word inside a plural branch',
    );
    expect(
      registerOffences('{count, plural, =1{لاعب} other{{count} لاعبين}}'),
      isEmpty,
      reason: 'scenario: self-test; clean plural must pass',
    );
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
