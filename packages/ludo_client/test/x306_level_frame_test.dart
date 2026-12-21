// X306: the level frame around an avatar (lib/src/level_frame.dart). Tier per
// level, the badge and what TalkBack reads in English and Arabic, the badge
// corner in right-to-left, reduced motion, and the frame on the profile
// screen's avatar and friend rows. Widget assertions only, no goldens.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/level_frame.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

Widget _app(
  Widget child, {
  Locale locale = const Locale('en'),
  bool reduceMotion = false,
}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

Widget _frame(int level, {bool excludeSemantics = false}) => LevelAvatarFrame(
  key: const Key('frame'),
  level: level,
  avatarSize: 64,
  excludeSemantics: excludeSemantics,
  child: const ColoredBox(color: Colors.white),
);

LevelFramePainter _painter(WidgetTester tester, [Finder? within]) {
  final Finder ring = find.descendant(
    of: within ?? find.byKey(const Key('frame')),
    matching: find.byKey(const Key('level-frame-ring')),
  );
  return tester.widget<CustomPaint>(ring).painter! as LevelFramePainter;
}

String _badgeText(WidgetTester tester, [Finder? within]) {
  final Finder text = find.descendant(
    of: find.descendant(
      of: within ?? find.byKey(const Key('frame')),
      matching: find.byKey(const Key('level-frame-badge')),
    ),
    matching: find.byType(Text),
  );
  return tester.widget<Text>(text).data ?? '';
}

void main() {
  group('tier per level', () {
    test('levels map to escalating tiers', () {
      const Map<int, LevelFrameTier> expected = <int, LevelFrameTier>{
        0: LevelFrameTier.plain,
        1: LevelFrameTier.plain,
        2: LevelFrameTier.plain,
        3: LevelFrameTier.bronze,
        4: LevelFrameTier.bronze,
        5: LevelFrameTier.silver,
        6: LevelFrameTier.silver,
        7: LevelFrameTier.gold,
        9: LevelFrameTier.gold,
        10: LevelFrameTier.jewelled,
        42: LevelFrameTier.jewelled,
      };
      expected.forEach((int level, LevelFrameTier tier) {
        expect(LevelFrameTier.forLevel(level), tier, reason: 'level $level');
      });
    });

    test('each tier is at least as rich as the one below', () {
      const List<LevelFrameTier> tiers = LevelFrameTier.values;
      for (int i = 1; i < tiers.length; i++) {
        expect(
          tiers[i].strokeShare,
          greaterThanOrEqualTo(tiers[i - 1].strokeShare),
        );
      }
      expect(LevelFrameTier.gold.rimmed, isTrue);
      expect(LevelFrameTier.silver.rimmed, isFalse);
      expect(LevelFrameTier.jewelled.stones, greaterThan(0));
      expect(LevelFrameTier.gold.stones, 0);
    });

    testWidgets('the painted ring follows the level', (
      WidgetTester tester,
    ) async {
      for (final int level in <int>[1, 4, 6, 8]) {
        await tester.pumpWidget(_app(_frame(level)));
        expect(_painter(tester).tier, LevelFrameTier.forLevel(level));
        expect(_badgeText(tester), '$level');
      }
    });
  });

  group('badge and semantics', () {
    testWidgets('English reads "Level 5" as one image node', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(_frame(5)));
      expect(_badgeText(tester), '5');
      final SemanticsNode node = tester.getSemantics(
        find.byKey(const Key('level-frame')),
      );
      expect(node.label, 'Level 5');
      expect(node.flagsCollection.isImage, isTrue);
      expect(find.bySemanticsLabel('5'), findsNothing);
      handle.dispose();
    });

    testWidgets('Arabic reads the Arabic level line', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(_frame(5), locale: const Locale('ar')));
      expect(_badgeText(tester), '5');
      expect(
        tester.getSemantics(find.byKey(const Key('level-frame'))).label,
        'المستوى 5',
      );
      handle.dispose();
    });

    testWidgets('excludeSemantics keeps the frame quiet', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(_frame(5, excludeSemantics: true)));
      expect(find.byKey(const Key('level-frame')), findsNothing);
      expect(find.bySemanticsLabel('Level 5'), findsNothing);
      handle.dispose();
    });

    testWidgets('the badge keeps its size under large text', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: _app(_frame(12)),
        ),
      );
      final Size frame = tester.getSize(find.byKey(const Key('frame')));
      final Size badge = tester.getSize(
        find.byKey(const Key('level-frame-badge')),
      );
      expect(badge.width, lessThan(frame.width / 2));
      expect(tester.takeException(), isNull);
    });
  });

  group('direction', () {
    testWidgets('the badge sits at the bottom end corner', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(_frame(3)));
      Rect frame = tester.getRect(find.byKey(const Key('frame')));
      Rect badge = tester.getRect(find.byKey(const Key('level-frame-badge')));
      expect(badge.center.dx, greaterThan(frame.center.dx));
      expect(badge.center.dy, greaterThan(frame.center.dy));

      await tester.pumpWidget(_app(_frame(3), locale: const Locale('ar')));
      frame = tester.getRect(find.byKey(const Key('frame')));
      badge = tester.getRect(find.byKey(const Key('level-frame-badge')));
      expect(badge.center.dx, lessThan(frame.center.dx));
      expect(badge.center.dy, greaterThan(frame.center.dy));
    });
  });

  group('motion', () {
    testWidgets('a jewelled frame sweeps its sheen once, then rests', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(_frame(10)));
      expect(tester.hasRunningAnimations, isTrue);
      await tester.pump(kLevelFrameSheen ~/ 2);
      expect(_painter(tester).sheen, greaterThan(0));
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      expect(_painter(tester).sheen, 0);
    });

    testWidgets('reduced motion shows the jewelled frame still', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_app(_frame(10), reduceMotion: true));
      expect(tester.hasRunningAnimations, isFalse);
      expect(_painter(tester).tier, LevelFrameTier.jewelled);
      expect(_painter(tester).sheen, 0);
    });

    testWidgets('lower tiers never animate', (WidgetTester tester) async {
      await tester.pumpWidget(_app(_frame(9)));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });

  group('profile screen', () {
    testWidgets('frames the avatar and each friend by level', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final C721Parts p = C721Parts();
      p.http.setRoute(
        '/auth/google',
        200,
        jsonEncode(<String, Object?>{
          'name': 'Layla',
          'account_key': 'KEY-x306-level-frame-0123456789abcdefghij',
        }),
      );
      await tester.runAsync(() async {
        await p.service.load();
        await p.service.signIn();
      });
      p.http.setRoute(
        '/account/profile',
        200,
        jsonEncode(<String, Object?>{
          'name': 'Layla',
          'friend_code': 'K7M2Q9XA',
          'level': 7,
          'points': 1900,
          'next_level_points': 2450,
          'wins': 1,
          'losses': 0,
          'games': 1,
          'history': <Object?>[],
        }),
      );
      p.http.setRoute(
        '/account/friends',
        200,
        jsonEncode(<String, Object?>{
          'friends': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'aaaaaaaaaaaaaaaa',
              'name': 'Karim',
              'level': 3,
            },
          ],
        }),
      );
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(ProfileScreen(account: p.service)));
      await tester.pumpAndSettle();

      final Finder avatar = find.byKey(const Key('profile-avatar'));
      expect(_painter(tester, avatar).tier, LevelFrameTier.gold);
      expect(_badgeText(tester, avatar), '7');

      final Finder friend = find.byKey(
        const Key('profile-friend-frame-aaaaaaaaaaaaaaaa'),
      );
      expect(_painter(tester, friend).tier, LevelFrameTier.bronze);
      expect(_badgeText(tester, friend), '3');

      // The level is spoken once, by the existing level line and the
      // friend row's words, not again by the frames.
      expect(find.byKey(const Key('level-frame')), findsNothing);
      expect(find.text('Level 3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  });
}
