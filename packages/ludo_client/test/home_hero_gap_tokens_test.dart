// Home screen hero-to-form gaps (afterBrand, afterDie) must assign named
// kSpace* tokens (kSpace1=4 .. kSpace7=32) instead of bare 12/14/16/28/32.
// Off-scale 14 maps to kSpace3 or kSpace4; off-scale 28 maps to kSpace6
// or kSpace7.
//
// C-278 replaces the sectionGap SizedBox between Create and the code
// field with home-join-divider. Those two cases no longer measure that
// gap as a kSpace token. afterBrand and afterDie are unchanged.
//
// Order 701 removes the divider and the code field from home: those two
// cases now pin that both are gone and Join sits under Create.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/die_mark.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/theme.dart';
import 'package:path/path.dart' as p;

const List<String> _gapVars = <String>['afterBrand', 'afterDie'];

final RegExp _kSpaceToken = RegExp(r'^kSpace[1-7]$');

Directory _findPackageRoot() {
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

  fail('could not locate the ludo_client package root from cwd ${cwd.path}');
}

String _homeScreenSource() {
  final File file = File(
    p.join(_findPackageRoot().path, 'lib', 'src', 'home_screen.dart'),
  );
  expect(file.existsSync(), isTrue, reason: 'home_screen.dart must exist');
  return file.readAsStringSync();
}

String _stripComments(String src) {
  final String withoutBlock = src.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), ' ');
  return withoutBlock.replaceAll(RegExp(r'//[^\n]*'), '');
}

int _lineOf(String src, int offset) =>
    '\n'.allMatches(src.substring(0, offset)).length + 1;

String? _rhsUntilSemicolon(String src, int equalsAt) {
  int depth = 0;
  for (int i = equalsAt + 1; i < src.length; i++) {
    final String ch = src[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
    } else if (ch == ';' && depth == 0) {
      return src.substring(equalsAt + 1, i);
    }
  }
  return null;
}

class _GapAssign {
  const _GapAssign({required this.name, required this.rhs, required this.line});

  final String name;
  final String rhs;
  final int line;

  String get preview {
    final String compact = rhs.replaceAll(RegExp(r'\s+'), ' ').trim();
    final String clipped = compact.length > 80
        ? '${compact.substring(0, 80)}…'
        : compact;
    return 'home_screen.dart:$line $name = $clipped';
  }
}

List<_GapAssign> _gapAssignments(String src) {
  final String stripped = _stripComments(src);
  final List<_GapAssign> out = <_GapAssign>[];
  for (final String name in _gapVars) {
    final RegExp assign = RegExp('\\b$name\\s*=(?!=)');
    for (final Match match in assign.allMatches(stripped)) {
      final int eq = stripped.indexOf('=', match.start);
      final String? rhs = _rhsUntilSemicolon(stripped, eq);
      if (rhs == null) {
        continue;
      }
      out.add(
        _GapAssign(name: name, rhs: rhs, line: _lineOf(stripped, match.start)),
      );
    }
  }
  return out;
}

String _normalizedRhs(String rhs) {
  return rhs.replaceAll(RegExp(r'[\s()]'), '');
}

bool _isAllowedCompactTernary(
  String normalized, {
  required Set<String> compactTokens,
  required Set<String> tallTokens,
}) {
  final List<String> parts = normalized.split('?');
  if (parts.length != 2 || parts[0] != 'compact') {
    return false;
  }
  final List<String> branches = parts[1].split(':');
  if (branches.length != 2) {
    return false;
  }
  return compactTokens.contains(branches[0]) &&
      _kSpaceToken.hasMatch(branches[0]) &&
      tallTokens.contains(branches[1]) &&
      _kSpaceToken.hasMatch(branches[1]);
}

Widget _homeApp() {
  return MaterialApp(
    theme: buildAppTheme(),
    supportedLocales: appSupportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (BuildContext context) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: HomeScreen(
            onToggleLocale: () {},
            controllerFactory: () {
              return RoomController(
                serverUrl: Uri.parse('wss://home-hero-gap-test.invalid/ws'),
                connect: (Uri url) async {
                  throw StateError(
                    'home_hero_gap_tokens_test: connector must not open '
                    'a transport',
                  );
                },
              );
            },
          ),
        );
      },
    ),
  );
}

Future<void> _pumpHome(WidgetTester tester, {required Size size}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_homeApp());
  await tester.pump();
}

void _expectGapIn(double gap, Set<double> allowed, String label) {
  expect(
    allowed.contains(gap),
    isTrue,
    reason: '$label must be one of ${allowed.join(' | ')}, found $gap',
  );
}

/// Order 701: home-join-divider and room-code-field are gone from home, and
/// home-friends-button is stacked under home-random-button.
void _expectNoJoinDivider(WidgetTester tester, String label) {
  expect(
    find.byKey(const Key('home-join-divider'), skipOffstage: false),
    findsNothing,
    reason: '$label: home-join-divider must be gone from home (order 701)',
  );
  expect(
    find.byKey(const Key('room-code-field'), skipOffstage: false),
    findsNothing,
    reason: '$label: room-code-field must be gone from home (order 701)',
  );
  final Rect create = tester.getRect(
    find.byKey(const Key('home-random-button')),
  );
  final Rect join = tester.getRect(
    find.byKey(const Key('home-friends-button')),
  );
  expect(
    join.top,
    greaterThanOrEqualTo(create.bottom),
    reason:
        '$label: home-friends-button must be stacked under Random game; '
        'friends top ${join.top}, random bottom ${create.bottom}',
  );
}

double _heroBottom(WidgetTester tester, AppLocalizations loc) {
  final double dieBottom = tester.getRect(find.byType(DieMark)).bottom;
  final double titleBottom = tester.getRect(find.text(loc.appTitle)).bottom;
  final double taglineBottom = tester
      .getRect(find.text(loc.homeTagline))
      .bottom;
  return math.max(dieBottom, math.max(titleBottom, taglineBottom));
}

void main() {
  test('home afterBrand/afterDie assignments use kSpace* with no '
      'bare 12/14/16/28/32', () {
    expect(kSpace1, 4);
    expect(kSpace2, 8);
    expect(kSpace3, 12);
    expect(kSpace4, 16);
    expect(kSpace5, 20);
    expect(kSpace6, 24);
    expect(kSpace7, 32);

    final String src = _homeScreenSource();
    final List<_GapAssign> assigns = _gapAssignments(src);
    expect(
      assigns.map((_GapAssign a) => a.name).toSet(),
      _gapVars.toSet(),
      reason:
          'home_screen.dart must still assign afterBrand and afterDie '
          'so those hero gaps stay named',
    );

    final List<String> problems = <String>[];
    final Map<String, Set<String>> compactTokens = <String, Set<String>>{
      'afterBrand': <String>{'kSpace3'},
      'afterDie': <String>{'kSpace4'},
    };
    final Map<String, Set<String>> tallTokens = <String, Set<String>>{
      'afterBrand': <String>{'kSpace6', 'kSpace7'},
      'afterDie': <String>{'kSpace7'},
    };

    for (final _GapAssign assign in assigns) {
      final String normalized = _normalizedRhs(assign.rhs);
      if (!_isAllowedCompactTernary(
        normalized,
        compactTokens: compactTokens[assign.name]!,
        tallTokens: tallTokens[assign.name]!,
      )) {
        problems.add(
          '${assign.preview} must be compact ? '
          '${compactTokens[assign.name]!.join('|')} : '
          '${tallTokens[assign.name]!.join('|')} with no bare '
          '12/14/16/28/32; normalized "$normalized"',
        );
      }
    }

    for (final String name in _gapVars) {
      final RegExp used = RegExp(
        'SizedBox\\s*\\(\\s*height:\\s*$name\\s*,?\\s*\\)',
      );
      if (!used.hasMatch(src)) {
        problems.add(
          'home_screen.dart must still pass $name into '
          'SizedBox(height: $name)',
        );
      }
    }

    expect(
      problems,
      isEmpty,
      reason:
          'afterBrand/afterDie must use only kSpace* '
          '(14→kSpace3|kSpace4, 28→kSpace6|kSpace7); '
          'found ${problems.length}: ${problems.join('; ')}',
    );
  });

  testWidgets(
    'tall home tagline-to-die gap is kSpace6 or kSpace7, die-to-first-play-button '
    'is kSpace7, and the join divider is gone with the code field (order 701)',
    (WidgetTester tester) async {
      await _pumpHome(tester, size: const Size(390, 844));

      final AppLocalizations loc = AppLocalizations.of(
        tester.element(find.byType(HomeScreen)),
      );
      final Rect tagline = tester.getRect(find.text(loc.homeTagline));
      final Rect die = tester.getRect(find.byType(DieMark));
      // The name lives on the chip in the top row now; the first play
      // button opens the form column under the hero.
      final Rect name = tester.getRect(
        find.byKey(const Key('home-random-button')),
      );

      _expectGapIn(die.top - tagline.bottom, <double>{
        kSpace6,
        kSpace7,
      }, 'tall HomeScreen tagline-to-die gap (afterBrand)');
      _expectGapIn(name.top - _heroBottom(tester, loc), <double>{
        kSpace7,
      }, 'tall HomeScreen die-to-first-play-button gap (afterDie)');
      _expectNoJoinDivider(tester, 'tall HomeScreen');
    },
  );

  testWidgets('compact home hero-to-first-play-button gap is kSpace4 and the join divider is gone '
      'with the code field (order 701)', (WidgetTester tester) async {
    await _pumpHome(tester, size: const Size(390, 600));

    final AppLocalizations loc = AppLocalizations.of(
      tester.element(find.byType(HomeScreen)),
    );
    // The name lives on the chip in the top row now; the first play
    // button opens the form column under the hero.
    final Rect name = tester.getRect(
      find.byKey(const Key('home-random-button')),
    );

    _expectGapIn(name.top - _heroBottom(tester, loc), <double>{
      kSpace4,
    }, 'compact HomeScreen hero-to-first-play-button gap (afterDie)');
    _expectNoJoinDivider(tester, 'compact HomeScreen');
  });
}
