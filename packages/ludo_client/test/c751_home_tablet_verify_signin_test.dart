// Acceptance for order 751: the home fills a tablet, the last game's verify
// link sits beside the tagline, and Google sign-in is a round icon in the top
// row. Written from the order's Acceptance section, not from the home's code.
//
// A real HomeScreen on the project's fake transport (support/c701_harness.dart)
// with the fake account service of support/c721_fakes.dart. The url_launcher
// plugin is spied on its method channels. Every wait is on a condition in
// fixed 50 ms steps. Nothing here is random: a failure names the variant (locale,
// surface size, text scale), the row and the command that reruns it.
//
// The two new strings are read by literal value on purpose (the generated
// getters may not exist on the tree this file is first run on):
//   homeVerifyRecentShort  en "Verify"                 ar "تحقق"
//   homeVerifyRecentLabel  en "Verify your last game"  ar "تحقق من جولتك الأخيرة"

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/home_logo_panel.dart';
import 'package:ludo_client/src/home_style.dart' show HomeGoldFrame;
import 'package:ludo_client/src/session_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c701_harness.dart';
import 'support/c721_fakes.dart';
import 'support/home_flow.dart';

const String _file = 'c751_home_tablet_verify_signin_test.dart';

const Key _signInKey = Key('home-google-sign-in');
const Key _soundKey = Key('home-sound-toggle');
const Key _localeKey = Key('locale-toggle-button');
const Key _taglineKey = Key('home-tagline');
const Key _verifyKey = Key('home-verify-recent');
const Key _oldLastGameKey = Key('home-last-game');
const Key _oldLastGameCheckKey = Key('home-last-game-check');
const Key _chipKey = Key('home-account-chip');

const String _verifyUrl = 'https://provefair.app/v/g-c751';

const Map<String, String> _verifyShort = <String, String>{
  'en': 'Verify',
  'ar': 'تحقق',
};
const Map<String, String> _verifyLabel = <String, String>{
  'en': 'Verify your last game',
  'ar': 'تحقق من جولتك الأخيرة',
};

const double _kSpace6 = 24;

const List<Locale> _locales = <Locale>[Locale('en'), Locale('ar')];

const List<Size> _tablets = <Size>[
  Size(924, 1480),
  Size(1480, 924),
  Size(800, 1280),
];

final DateTime _now = DateTime.utc(2026, 12, 6, 12);

// ---- url_launcher spy -----------------------------------------------------

const List<String> _launcherChannels = <String>[
  'plugins.flutter.io/url_launcher',
  'plugins.flutter.io/url_launcher_macos',
  'plugins.flutter.io/url_launcher_linux',
  'plugins.flutter.io/url_launcher_windows',
  'plugins.flutter.io/url_launcher_web',
  'plugins.flutter.io/url_launcher_android',
  'plugins.flutter.io/url_launcher_ios',
];

/// Every url the plugin was asked to open, in call order. [answer] is what
/// the platform side says (false makes the launch fail).
List<String> _spyLauncher(WidgetTester tester, {bool answer = true}) {
  final List<String> urls = <String>[];
  Future<Object?> handler(MethodCall call) async {
    final Object? args = call.arguments;
    if (args is Map && args['url'] is String) {
      urls.add(args['url'] as String);
    } else if (args is String) {
      urls.add(args);
    }
    return answer;
  }

  for (final String name in _launcherChannels) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel(name),
      handler,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(name),
        null,
      ),
    );
  }
  return urls;
}

// ---- the rig --------------------------------------------------------------

class _Env {
  _Env(this.rig, this.parts);

  final C701Rig rig;
  final C721Parts parts;

  WidgetTester get t => rig.tester;
  String get repro => rig.repro;
}

/// Mounts the home for [v] and runs [body]. [signedIn] seeds the device
/// record, [lastGameAge] seeds a stored last game that old, [clientId] is the
/// fake config answer (null: sign-in not offered).
void _row(
  String name,
  List<C701Variant> variants,
  Future<void> Function(_Env e) body, {
  bool signedIn = false,
  Duration? lastGameAge,
  String? clientId = kC721ClientId,
}) {
  for (final C701Variant v in variants) {
    final String full = '${v.id}: $name';
    testWidgets(full, (WidgetTester tester) async {
      final C701Rig rig = C701Rig(tester, v, file: _file, row: full);
      final C721Parts parts = C721Parts(clientId: clientId);
      debugAccountServiceOverride = parts.service;
      addTearDown(() {
        debugAccountServiceOverride = null;
        debugGoogleSignedInOverride = null;
      });
      SharedPreferences.setMockInitialValues(<String, Object>{
        if (signedIn) 'account.signed_in': true,
        if (signedIn) 'account.name': 'Layla Google',
      });
      if (lastGameAge != null) {
        await tester.runAsync(() async {
          await SessionMemory.recordLastGame(
            LastGame(
              gameId: 'g-c751',
              verifyUrl: _verifyUrl,
              finishedAt: _now.subtract(lastGameAge),
              won: true,
            ),
          );
        });
      }
      await tester.runAsync(parts.service.load);
      try {
        await rig.mount(keepPrefs: true, clock: () => _now);
        await body(_Env(rig, parts));
      } finally {
        await rig.finish();
      }
    });
  }
}

List<C701Variant> _variantsFor(Iterable<Size> sizes, {double scale = 1.0}) =>
    <C701Variant>[
      for (final Size s in sizes)
        for (final Locale l in _locales) C701Variant(l, s, scale: scale),
    ];

// ---- measuring ------------------------------------------------------------

Rect _rect(_Env e, Key key, String what) {
  final Finder f = find.byKey(key);
  expect(
    f,
    findsOneWidget,
    reason:
        'expected exactly one $what ($key) on home, found '
        '${f.evaluate().length}. ${e.repro}',
  );
  return e.t.getRect(f);
}

void _noThrow(_Env e, String where) {
  final Object? error = e.t.takeException();
  expect(
    error,
    isNull,
    reason:
        'expected no overflow or layout exception at $where, got: '
        '$error. ${e.repro}',
  );
}

/// The first Row that holds both [a] and [b] and neither the Random game
/// button nor the tagline: the top icon row.
Element? _topRow(_Env e, Key a, Key b) {
  Set<Element> rowsOf(Key k) => find
      .ancestor(of: find.byKey(k), matching: find.byType(Row))
      .evaluate()
      .toSet();
  final Set<Element> rowsB = rowsOf(b);
  final Set<Element> content = <Element>{
    ...rowsOf(homeRandomButtonKey),
    ...rowsOf(_taglineKey),
  };
  for (final Element r in rowsOf(a)) {
    if (rowsB.contains(r) && !content.contains(r)) return r;
  }
  return null;
}

/// Text, icons, buttons and frames whose top is at or below the bottom of
/// the computer button: what the content column carries after the three play
/// buttons. Must be empty.
List<String> _belowJoin(_Env e) {
  final double joinBottom = _rect(
    e,
    homeComputerButtonKey,
    'computer button',
  ).bottom;
  final List<String> found = <String>[];
  void scan(Finder f, String label) {
    for (final Element el in f.evaluate()) {
      final RenderObject? ro = el.renderObject;
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
      final Rect r = ro.localToGlobal(Offset.zero) & ro.size;
      if (r.top >= joinBottom - 0.5 && r.height > 0) {
        found.add('$label at $r');
      }
    }
  }

  scan(find.byType(Text), 'Text');
  scan(find.byType(Icon), 'Icon');
  scan(find.byType(ButtonStyleButton), 'button');
  scan(find.byType(InkWell), 'InkWell');
  return found;
}

Future<void> _openCreateSheet(_Env e) async {
  await e.rig.typeName();
  await e.rig.openCreateSheet();
  expect(
    find.byKey(createRoomSheetKey),
    findsOneWidget,
    reason: 'create-room-button did not open the create sheet. ${e.repro}',
  );
}

Future<void> _openJoinSheet(_Env e) async {
  await e.rig.typeName();
  await e.rig.openJoinSheet();
  expect(
    find.byKey(joinSheetKey),
    findsOneWidget,
    reason: 'join-game-button did not open the join sheet. ${e.repro}',
  );
}

String _lang(_Env e) => e.rig.variant.lang;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ---------------------------------------------------------------------
  // Item 1: tablet fill
  // ---------------------------------------------------------------------
  group('tablet fill', () {
    _row(
      'buttons and logo span fill the surface, no overflow',
      _variantsFor(_tablets),
      (_Env e) async {
        final Size s = e.rig.variant.size;
        final bool portrait = s.height > s.width;
        final Rect create = _rect(e, homeRandomButtonKey, 'create button');
        final Rect join = _rect(e, homeFriendsButtonKey, 'join button');
        _noThrow(e, 'first frame at ${s.width}x${s.height}');

        final double minShare = portrait ? 0.50 : 0.30;
        expect(
          create.width >= s.width * minShare - 0.5,
          isTrue,
          reason:
              'expected create-room-button at least '
              '${(minShare * 100).round()}% of the ${s.width} dp surface '
              '(${(s.width * minShare).toStringAsFixed(1)} dp), measured '
              '${create.width.toStringAsFixed(1)} dp '
              '(${(create.width / s.width * 100).toStringAsFixed(1)}%). '
              '${e.repro}',
        );
        expect(
          create.left >= -0.5 && create.right <= s.width + 0.5,
          isTrue,
          reason:
              'create-room-button spans ${create.left}..${create.right}, '
              'outside the 0..${s.width} surface. ${e.repro}',
        );
        expect(
          join.left >= -0.5 && join.right <= s.width + 0.5,
          isTrue,
          reason:
              'join-game-button spans ${join.left}..${join.right}, '
              'outside the 0..${s.width} surface. ${e.repro}',
        );

        if (portrait) {
          final Rect logo = e.t.getRect(find.byType(HomeLogoPanel).first);
          final Rect last = _rect(e, homeComputerButtonKey, 'computer button');
          final double span = last.bottom - logo.top;
          expect(
            span >= s.height * 0.55 - 0.5,
            isTrue,
            reason:
                'expected the span from the top of HomeLogoPanel '
                '(${logo.top.toStringAsFixed(1)}) to the bottom of '
                'home-computer-button (${last.bottom.toStringAsFixed(1)}) to be at '
                'least 55% of the ${s.height} dp surface '
                '(${(s.height * 0.55).toStringAsFixed(1)} dp), measured '
                '${span.toStringAsFixed(1)} dp '
                '(${(span / s.height * 100).toStringAsFixed(1)}%). ${e.repro}',
          );
        }
        e.rig.expectNoOverflow(
          'tablet ${s.width}x${s.height}',
          keys: const <Key>[
            homeRandomButtonKey,
            homeFriendsButtonKey,
            homeComputerButtonKey,
          ],
        );
      },
    );

    _row('create opens the create sheet', _variantsFor(_tablets), (
      _Env e,
    ) async {
      await _openCreateSheet(e);
      _noThrow(e, 'after the create tap');
    });

    _row('join opens the join sheet', _variantsFor(_tablets), (_Env e) async {
      await _openJoinSheet(e);
      _noThrow(e, 'after the join tap');
    });

    // The threshold is a shortest side of 600: 600 is a tablet, 599 is not.
    _row(
      'shortest side 600 counts as a tablet (portrait)',
      _variantsFor(const <Size>[Size(600, 960)]),
      (_Env e) async {
        final Rect create = _rect(e, homeRandomButtonKey, 'create button');
        expect(
          create.width >= 600 * 0.50 - 0.5,
          isTrue,
          reason:
              'at 600x960 (shortest side exactly 600) expected '
              'create-room-button at least 300 dp wide, measured '
              '${create.width.toStringAsFixed(1)}. ${e.repro}',
        );
        _noThrow(e, 'at 600x960');
      },
    );

    _row(
      'shortest side 599 is still a phone (width unchanged)',
      _variantsFor(const <Size>[Size(599, 960), Size(599, 1280)]),
      (_Env e) async {
        final Size s = e.rig.variant.size;
        final double expected = (s.width < 400 ? s.width : 400) - 2 * _kSpace6;
        final Rect create = _rect(e, homeRandomButtonKey, 'create button');
        expect(
          (create.width - expected).abs() < 0.5,
          isTrue,
          reason:
              'at ${s.width}x${s.height} (shortest side 599) expected '
              'create-room-button $expected dp wide as on origin/main, '
              'measured ${create.width.toStringAsFixed(1)}. ${e.repro}',
        );
      },
    );

    _row(
      'the keyboard opening still lets join be scrolled into view',
      _variantsFor(const <Size>[Size(800, 1280)]),
      (_Env e) async {
        const double keyboard = 600;
        e.t.view.viewInsets = const FakeViewPadding(bottom: keyboard);
        await e.rig.typeName();
        for (int i = 0; i < 6; i++) {
          await e.t.pump(const Duration(milliseconds: 50));
        }
        await e.t.ensureVisible(find.byKey(homeFriendsButtonKey));
        await e.t.pump();
        final Rect join = _rect(e, homeFriendsButtonKey, 'join button');
        expect(
          join.bottom <= 1280 - keyboard + 0.5,
          isTrue,
          reason:
              'with a $keyboard dp keyboard open, ensureVisible left '
              'join-game-button at $join, under the keyboard (visible area '
              'ends at ${1280 - keyboard}). ${e.repro}',
        );
        _noThrow(e, 'with the keyboard open');
      },
    );
  });

  group('phones are unchanged', () {
    _row(
      'create-room-button is min(width, 400) minus 2 * kSpace6 wide',
      _variantsFor(const <Size>[Size(360, 640), Size(411, 891)]),
      (_Env e) async {
        final Size s = e.rig.variant.size;
        final double expected = (s.width < 400 ? s.width : 400) - 2 * _kSpace6;
        final Rect create = _rect(e, homeRandomButtonKey, 'create button');
        expect(
          (create.width - expected).abs() < 0.5,
          isTrue,
          reason:
              'at ${s.width}x${s.height} expected create-room-button '
              '$expected dp wide (min(width, 400) - 2 * 24, as on '
              'origin/main), measured ${create.width.toStringAsFixed(1)}. '
              '${e.repro}',
        );
        final Rect join = _rect(e, homeFriendsButtonKey, 'join button');
        expect(
          (join.width - expected).abs() < 0.5,
          isTrue,
          reason:
              'at ${s.width}x${s.height} expected join-game-button '
              '$expected dp wide, measured ${join.width.toStringAsFixed(1)}. '
              '${e.repro}',
        );
        _noThrow(e, 'phone first frame');
      },
    );
  });

  // ---------------------------------------------------------------------
  // Item 2: verify beside the tagline, nothing under the play buttons
  // ---------------------------------------------------------------------
  group('verify pill beside the tagline', () {
    final List<C701Variant> surfaces = _variantsFor(const <Size>[
      Size(360, 640),
      Size(411, 891),
      Size(924, 1480),
      Size(1480, 924),
    ]);

    _row(
      'signed in with a last game: pill is inside the tagline, retired '
      'keys are gone',
      surfaces,
      (_Env e) async {
        final Rect pill = _rect(e, _verifyKey, 'verify pill');
        final Finder inTagline = find.descendant(
          of: find.byKey(_taglineKey),
          matching: find.byKey(_verifyKey),
        );
        expect(
          inTagline,
          findsOneWidget,
          reason:
              'home-verify-recent must be a descendant of home-tagline. '
              '${e.repro}',
        );
        expect(
          pill.width >= 47.5 && pill.height >= 47.5,
          isTrue,
          reason:
              'home-verify-recent is ${pill.width.toStringAsFixed(1)} x '
              '${pill.height.toStringAsFixed(1)} dp, expected at least 48 x 48. '
              '${e.repro}',
        );
        final Rect tagline = _rect(e, _taglineKey, 'tagline frame');
        expect(
          pill.left >= tagline.left - 0.5 &&
              pill.right <= tagline.right + 0.5 &&
              pill.top >= tagline.top - 0.5 &&
              pill.bottom <= tagline.bottom + 0.5,
          isTrue,
          reason:
              'the pill $pill must lie inside the tagline frame $tagline. '
              '${e.repro}',
        );
        final Size s = e.rig.variant.size;
        expect(
          pill.left >= -0.5 && pill.right <= s.width + 0.5,
          isTrue,
          reason:
              'the pill spans ${pill.left}..${pill.right}, outside the '
              '0..${s.width} surface. ${e.repro}',
        );
        for (final Key gone in <Key>[_oldLastGameKey, _oldLastGameCheckKey]) {
          expect(
            find.byKey(gone, skipOffstage: false),
            findsNothing,
            reason: '$gone is retired and must not be on home. ${e.repro}',
          );
        }
        expect(
          find.descendant(
            of: find.byKey(_verifyKey),
            matching: find.byIcon(Icons.verified_rounded),
          ),
          findsOneWidget,
          reason: 'the pill must carry Icons.verified_rounded. ${e.repro}',
        );
        expect(
          find.descendant(
            of: find.byKey(_verifyKey),
            matching: find.text(_verifyShort[_lang(e)]!),
          ),
          findsOneWidget,
          reason:
              'the pill must show the short label '
              '"${_verifyShort[_lang(e)]}". ${e.repro}',
        );
        _noThrow(e, 'home with the pill');
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'the pill has the screen-reader label and the tooltip',
      surfaces.where((C701Variant v) => v.size.width < 500).toList(),
      (_Env e) async {
        final SemanticsHandle handle = e.t.ensureSemantics();
        try {
          await e.t.pump();
          final String label = _verifyLabel[_lang(e)]!;
          expect(
            find.byTooltip(label),
            findsOneWidget,
            reason: 'expected one tooltip "$label" on the pill. ${e.repro}',
          );
          final SemanticsNode node = e.t.getSemantics(find.byKey(_verifyKey));
          expect(
            node.label.contains(label),
            isTrue,
            reason:
                'expected the pill semantics label to contain "$label", '
                'got "${node.label}". ${e.repro}',
          );
        } finally {
          handle.dispose();
        }
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'tapping the pill opens the verify url once, outside the app',
      surfaces,
      (_Env e) async {
        final List<String> launches = _spyLauncher(e.t);
        await e.rig.tap(find.byKey(_verifyKey), what: 'home-verify-recent');
        for (int i = 0; i < 6; i++) {
          await e.t.pump(const Duration(milliseconds: 50));
        }
        expect(
          launches,
          hasLength(1),
          reason:
              'expected exactly one url_launcher call after tapping '
              'home-verify-recent, got $launches. ${e.repro}',
        );
        final Uri got = Uri.parse(launches.single);
        final Uri want = Uri.parse(_verifyUrl);
        expect(
          got.host == want.host && got.path == want.path,
          isTrue,
          reason:
              'expected the launched url to be $_verifyUrl (host and path), '
              'got ${launches.single}. ${e.repro}',
        );
        expect(
          e.rig.transports,
          isEmpty,
          reason:
              'the pill must never open a room connection; '
              '${e.rig.transports.length} transport(s) opened. ${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'a failed launch shows the existing failure snack',
      _variantsFor(const <Size>[Size(360, 640)]),
      (_Env e) async {
        _spyLauncher(e.t, answer: false);
        await e.rig.tap(find.byKey(_verifyKey), what: 'home-verify-recent');
        for (int i = 0; i < 6; i++) {
          await e.t.pump(const Duration(milliseconds: 50));
        }
        expect(
          find.byType(SnackBar),
          findsOneWidget,
          reason:
              'a launch the platform refuses must show the snack bar. '
              '${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'nothing is found below home-computer-button',
      surfaces,
      (_Env e) async {
        final List<String> below = _belowJoin(e);
        expect(
          below,
          isEmpty,
          reason:
              'expected nothing after home-computer-button in the content '
              'column, found ${below.join('; ')}. ${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'nothing below home-computer-button when signed out with sign-in '
      'offered',
      surfaces,
      (_Env e) async {
        final List<String> below = _belowJoin(e);
        expect(
          below,
          isEmpty,
          reason:
              'expected nothing after home-computer-button (no sign-in '
              'control under the play buttons either), found '
              '${below.join('; ')}. ${e.repro}',
        );
      },
    );

    // Absent in every state that is not "signed in with a last game".
    _row(
      'signed out with a stored last game: no pill',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        expect(
          find.byKey(_verifyKey, skipOffstage: false),
          findsNothing,
          reason:
              'a player who is not signed in must not get '
              'home-verify-recent. ${e.repro}',
        );
        expect(find.byKey(_oldLastGameKey, skipOffstage: false), findsNothing);
      },
      lastGameAge: const Duration(days: 1),
    );

    _row(
      'signed in with no last game: no pill',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        expect(
          find.byKey(_verifyKey, skipOffstage: false),
          findsNothing,
          reason:
              'no stored game: home-verify-recent must be absent. '
              '${e.repro}',
        );
      },
      signedIn: true,
    );

    _row(
      'signed in, last game 91 days old (past the window): no pill',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        expect(
          find.byKey(_verifyKey, skipOffstage: false),
          findsNothing,
          reason:
              'a game finished 91 days ago is past the 90-day window: '
              'home-verify-recent must be absent. ${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 91),
    );

    _row(
      'signed in, last game 89 days old (inside the window): pill shows',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        expect(
          find.byKey(_verifyKey),
          findsOneWidget,
          reason:
              'a game finished 89 days ago is inside the window: '
              'home-verify-recent must show. ${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 89),
    );

    // Hard case: narrow phone, large text, pill showing.
    _row(
      'narrow phone at text scale 1.3: no overflow, pill still 48 x 48 and '
      'on screen',
      <C701Variant>[
        for (final Locale l in _locales)
          C701Variant(l, const Size(320, 640), scale: 1.3),
      ],
      (_Env e) async {
        _noThrow(e, 'home with the pill at 320x640 scale 1.3');
        final Rect pill = _rect(e, _verifyKey, 'verify pill');
        expect(
          pill.width >= 47.5 && pill.height >= 47.5,
          isTrue,
          reason:
              'pill is ${pill.width} x ${pill.height}, expected 48 x 48 '
              'at least. ${e.repro}',
        );
        expect(
          pill.left >= -0.5 && pill.right <= 320.5,
          isTrue,
          reason:
              'pill spans ${pill.left}..${pill.right}, outside the '
              '0..320 surface. ${e.repro}',
        );
      },
      signedIn: true,
      lastGameAge: const Duration(days: 1),
    );
  });

  // Defect 2 of RETURN 1: the line that sells the product must show whole
  // beside the pill, at every width and text scale, in both languages.
  group('tagline is shown whole beside the pill', () {
    const Map<String, String> fullTagline = <String, String>{
      'en':
          'Every roll can be checked: independent random rolls, open source '
          'code.',
      'ar': 'كل رمية قابلة للتحقق: رميات عشوائية مستقلة وكود مفتوح المصدر.',
    };
    for (final double scale in <double>[1.0, 1.3]) {
      _row(
        'text scale $scale: the tagline text is complete and not clipped',
        _variantsFor(const <Size>[
          Size(320, 640),
          Size(360, 640),
          Size(411, 891),
        ], scale: scale),
        (_Env e) async {
          final String want = fullTagline[_lang(e)]!;
          final Finder texts = find.descendant(
            of: find.byKey(_taglineKey),
            matching: find.text(want),
          );
          expect(
            texts,
            findsOneWidget,
            reason:
                'expected one Text inside home-tagline with the full string '
                '"$want"; found ${texts.evaluate().length}. ${e.repro}',
          );
          final Finder paragraph = find.descendant(
            of: texts,
            matching: find.byType(RichText),
          );
          expect(paragraph, findsOneWidget, reason: 'no paragraph. ${e.repro}');
          final RenderParagraph rp = e.t.renderObject<RenderParagraph>(
            paragraph,
          );
          expect(
            rp.didExceedMaxLines,
            isFalse,
            reason:
                'expected the tagline "$want" to show whole '
                '(didExceedMaxLines false); it is clipped at maxLines '
                '${rp.maxLines} with overflow ${rp.overflow}. ${e.repro}',
          );
          _noThrow(e, 'home tagline with the pill');
        },
        signedIn: true,
        lastGameAge: const Duration(days: 1),
      );
    }
  });

  // Mirrored sides: the pill's side flips between en and ar, and the top
  // icon's side flips with it.
  testWidgets('en vs ar: the pill sits on mirrored sides of the tagline text', (
    WidgetTester tester,
  ) async {
    const Size size = Size(411, 891);
    final Map<String, double> offset = <String, double>{};
    for (final Locale l in _locales) {
      final String full = '${l.languageCode} 411x891: pill side (mirror)';
      final C701Rig rig = C701Rig(
        tester,
        C701Variant(l, size),
        file: _file,
        row: 'en vs ar: the pill sits on mirrored sides of the tagline text',
      );
      final C721Parts parts = C721Parts();
      debugAccountServiceOverride = parts.service;
      addTearDown(() {
        debugAccountServiceOverride = null;
      });
      SharedPreferences.setMockInitialValues(<String, Object>{
        'account.signed_in': true,
        'account.name': 'Layla Google',
      });
      await tester.runAsync(() async {
        await SessionMemory.recordLastGame(
          LastGame(
            gameId: 'g-c751',
            verifyUrl: _verifyUrl,
            finishedAt: _now.subtract(const Duration(days: 1)),
            won: true,
          ),
        );
      });
      await tester.runAsync(parts.service.load);
      await rig.mount(keepPrefs: true, clock: () => _now);
      final Rect pill = tester.getRect(find.byKey(_verifyKey));
      final Finder text = find.descendant(
        of: find.byKey(_taglineKey),
        matching: find.text(rig.loc.homeTagline),
      );
      expect(
        text,
        findsOneWidget,
        reason:
            '$full: the tagline text must still be inside home-tagline. '
            '${rig.repro}',
      );
      final Rect words = tester.getRect(text);
      expect(
        pill.overlaps(words) && pill.intersect(words).width > 0.5,
        isFalse,
        reason:
            '$full: the pill $pill overlaps the tagline text $words. '
            '${rig.repro}',
      );
      offset[l.languageCode] = pill.center.dx - words.center.dx;
      await rig.finish();
    }
    final double en = offset['en']!;
    final double ar = offset['ar']!;
    expect(
      en != 0 && ar != 0 && (en < 0) != (ar < 0),
      isTrue,
      reason:
          'expected the pill on opposite sides of the tagline text in en '
          'and ar (start/end follow the text direction); the pill centre '
          'minus the text centre was en=${en.toStringAsFixed(1)} dp, '
          'ar=${ar.toStringAsFixed(1)} dp. Scenario: signed in, last game '
          '1 day old, 411x891, dpr 1, text scale 1.0. No random seed.',
    );
  });

  // ---------------------------------------------------------------------
  // Item 3: Google sign-in as a top icon
  // ---------------------------------------------------------------------
  group('google sign-in in the top row', () {
    final List<C701Variant> surfaces = _variantsFor(const <Size>[
      Size(360, 640),
      Size(411, 891),
      Size(924, 1480),
    ]);

    _row(
      'shares the top row with the sound toggle, not the content '
      'column',
      surfaces,
      (_Env e) async {
        expect(
          find.byKey(_signInKey),
          findsOneWidget,
          reason:
              'sign-in is available and the player is signed out: '
              'home-google-sign-in must show. ${e.repro}',
        );
        final Element? row = _topRow(e, _signInKey, _soundKey);
        expect(
          row,
          isNotNull,
          reason:
              'home-google-sign-in and home-sound-toggle must share one '
              'ancestor Row that is neither the content column nor the '
              'tagline. ${e.repro}',
        );
        expect(
          find.descendant(
            of: find.byWidget(row!.widget),
            matching: find.byKey(_localeKey),
          ),
          findsOneWidget,
          reason: 'the top row must also hold the locale toggle. ${e.repro}',
        );
        final Rect signIn = _rect(e, _signInKey, 'sign-in icon');
        final Rect logo = e.t.getRect(find.byType(HomeLogoPanel).first);
        expect(
          signIn.bottom <= logo.top + 0.5,
          isTrue,
          reason:
              'the sign-in icon $signIn must sit above the logo panel '
              '$logo (top row), not under the play buttons. ${e.repro}',
        );
        final Rect random = _rect(e, homeRandomButtonKey, 'random button');
        expect(
          signIn.bottom <= random.top + 0.5,
          isTrue,
          reason:
              'the sign-in icon $signIn must not be under the play buttons '
              '$random. ${e.repro}',
        );
        _noThrow(e, 'home with the sign-in icon');
      },
    );

    _row(
      'sits immediately on the start side of the sound toggle, same '
      'size',
      surfaces,
      (_Env e) async {
        final Rect signIn = _rect(e, _signInKey, 'sign-in icon');
        final Rect sound = _rect(e, _soundKey, 'sound toggle');
        expect(
          (signIn.width - sound.width).abs() < 0.5 &&
              (signIn.height - sound.height).abs() < 0.5,
          isTrue,
          reason:
              'expected the sign-in icon to be the sound toggle\'s size '
              '${sound.size}, measured ${signIn.size}. ${e.repro}',
        );
        expect(
          (signIn.top - sound.top).abs() < 0.5,
          isTrue,
          reason:
              'the sign-in icon $signIn and the sound toggle $sound must '
              'sit on one line. ${e.repro}',
        );
        final Rect signFrame = e.t.getRect(
          find
              .ancestor(
                of: find.byKey(_signInKey),
                matching: find.byType(HomeGoldFrame),
              )
              .first,
        );
        final Rect soundFrame = e.t.getRect(
          find
              .ancestor(
                of: find.byKey(_soundKey),
                matching: find.byType(HomeGoldFrame),
              )
              .first,
        );
        expect(
          (signFrame.size.width - soundFrame.size.width).abs() < 0.5 &&
              (signFrame.size.height - soundFrame.size.height).abs() < 0.5,
          isTrue,
          reason:
              'expected the sign-in HomeGoldFrame to match the sound '
              'toggle frame ${soundFrame.size}, measured ${signFrame.size}. '
              '${e.repro}',
        );
        final bool rtl = _lang(e) == 'ar';
        // The gap is measured between the frames: the start side of the sound
        // toggle is the left in en and the right in ar.
        final double gap = rtl
            ? signFrame.left - soundFrame.right
            : soundFrame.left - signFrame.right;
        expect(
          gap >= -0.5 && gap <= 24.5,
          isTrue,
          reason:
              'expected the sign-in frame immediately on the '
              '${rtl ? 'right' : 'left'} of the sound toggle frame (gap 0..24 '
              'dp); sign-in frame $signFrame, sound frame $soundFrame, '
              'gap $gap. ${e.repro}',
        );
        expect(
          find.descendant(
            of: find.byKey(_signInKey),
            matching: find.byType(CustomPaint),
          ),
          findsWidgets,
          reason:
              'the glyph must be drawn in code (a CustomPaint inside '
              'home-google-sign-in). ${e.repro}',
        );
      },
    );

    _row(
      'has the accountSignInButton label for screen readers and a tooltip',
      _variantsFor(const <Size>[Size(360, 640)]),
      (_Env e) async {
        final SemanticsHandle handle = e.t.ensureSemantics();
        try {
          await e.t.pump();
          final String label = e.rig.loc.accountSignInButton;
          final SemanticsNode node = e.t.getSemantics(find.byKey(_signInKey));
          expect(
            node.label.contains(label),
            isTrue,
            reason:
                'expected the semantics label to contain '
                '"$label" (accountSignInButton), got "${node.label}". '
                '${e.repro}',
          );
          expect(
            find.byTooltip(label),
            findsOneWidget,
            reason:
                'expected one tooltip "$label" on the sign-in icon. '
                '${e.repro}',
          );
        } finally {
          handle.dispose();
        }
      },
    );

    _row('is at least 48 x 48 dp', surfaces, (_Env e) async {
      final Rect r = _rect(e, _signInKey, 'sign-in icon');
      expect(
        r.width >= 47.5 && r.height >= 47.5,
        isTrue,
        reason:
            'sign-in icon is ${r.width.toStringAsFixed(1)} x '
            '${r.height.toStringAsFixed(1)} dp, expected at least 48 x 48. '
            '${e.repro}',
      );
    });

    _row('a tap calls sign-in and the signed-in chip replaces it', surfaces, (
      _Env e,
    ) async {
      await e.rig.tap(find.byKey(_signInKey), what: 'home-google-sign-in');
      await pumpUntilFound(
        e.t,
        find.byKey(_chipKey),
        what: 'home-account-chip after the sign-in tap. ${e.repro}',
      );
      expect(
        e.parts.google.clientIds,
        <String>[kC721ClientId],
        reason:
            'expected one Google token request with the configured '
            'client id after one tap, got ${e.parts.google.clientIds}. '
            '${e.repro}',
      );
      expect(
        e.parts.http.to('/auth/google'),
        hasLength(1),
        reason:
            'expected one POST /auth/google, calls were '
            '${e.parts.http.describe()}. ${e.repro}',
      );
      expect(
        find.byKey(_signInKey),
        findsNothing,
        reason: 'once signed in the icon must go. ${e.repro}',
      );
    });

    _row(
      'while busy: a spinner shows and a second tap does nothing',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        final Completer<void> gate = Completer<void>();
        e.parts.google.gate = gate;
        await e.rig.tap(find.byKey(_signInKey), what: 'home-google-sign-in');
        await pumpUntilFound(
          e.t,
          find.descendant(
            of: find.byKey(_signInKey),
            matching: find.byType(CircularProgressIndicator),
          ),
          what:
              'a progress indicator inside home-google-sign-in while the '
              'sign-in is in flight. ${e.repro}',
        );
        final int before = e.parts.google.clientIds.length;
        await e.t.tap(find.byKey(_signInKey), warnIfMissed: false);
        for (int i = 0; i < 6; i++) {
          await e.t.pump(const Duration(milliseconds: 50));
        }
        expect(
          e.parts.google.clientIds.length,
          before,
          reason:
              'a tap while busy must not start a second sign-in; '
              'token requests went from $before to '
              '${e.parts.google.clientIds.length}. ${e.repro}',
        );
        expect(
          find.byKey(_signInKey),
          findsOneWidget,
          reason: 'the icon must stay (disabled) while busy. ${e.repro}',
        );
        final Rect r = _rect(e, _signInKey, 'busy sign-in icon');
        expect(
          r.width >= 47.5 && r.height >= 47.5,
          isTrue,
          reason:
              'the busy icon is ${r.size}, expected 48 x 48 at least. '
              '${e.repro}',
        );
        gate.complete();
        await pumpUntilFound(
          e.t,
          find.byKey(_chipKey),
          what:
              'the account chip once the held sign-in completes. '
              '${e.repro}',
        );
      },
    );

    _row(
      'a cancelled sign-in leaves the icon, spinner gone',
      _variantsFor(const <Size>[Size(360, 640)]),
      (_Env e) async {
        e.parts.google.cancel = true;
        await e.rig.tap(find.byKey(_signInKey), what: 'home-google-sign-in');
        for (int i = 0; i < 20; i++) {
          await e.t.pump(const Duration(milliseconds: 50));
        }
        expect(
          find.byKey(_signInKey),
          findsOneWidget,
          reason: 'backing out of Google must leave the icon. ${e.repro}',
        );
        expect(
          find.descendant(
            of: find.byKey(_signInKey),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
          reason:
              'the spinner must be gone after the sign-in ended. '
              '${e.repro}',
        );
      },
    );

    _row('signed in: no icon, the chip stays', surfaces, (_Env e) async {
      expect(
        find.byKey(_signInKey, skipOffstage: false),
        findsNothing,
        reason:
            'a signed-in player must not see home-google-sign-in. '
            '${e.repro}',
      );
      expect(
        find.byKey(_chipKey),
        findsOneWidget,
        reason: 'the signed-in account chip must stay. ${e.repro}',
      );
    }, signedIn: true);

    _row(
      'sign-in not offered by the server: no icon',
      _variantsFor(const <Size>[Size(360, 640), Size(924, 1480)]),
      (_Env e) async {
        expect(
          find.byKey(_signInKey, skipOffstage: false),
          findsNothing,
          reason:
              'the server gave no google_client_id: '
              'home-google-sign-in must be absent. ${e.repro}',
        );
      },
      clientId: null,
    );
  });
}
