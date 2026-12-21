// X91 leg C: the profile screen and the end card's account strip
// (docs/PROTOCOL.md section 44.7), over the record routes of 44.2 to 44.5
// answered by a fake HTTP client.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/account_record.dart';
import 'package:ludo_client/src/end_card_account.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

const String kKey = 'KEY-x91c-profile-0123456789abcdefghijklmnop';
const String kVerify = 'https://ludo.example.invalid/verify/g-77';

Map<String, Object?> profileBody({
  int level = 3,
  int points = 230,
  int wins = 4,
  int losses = 2,
  List<Map<String, Object?>>? history,
}) => <String, Object?>{
  'name': 'Layla',
  'friend_code': 'K7M2Q9XA',
  'level': level,
  'points': points,
  'next_level_points': 50 * level * level,
  'wins': wins,
  'losses': losses,
  'games': wins + losses,
  'history':
      history ??
      <Map<String, Object?>>[
        <String, Object?>{
          'at_ms': DateTime(2026, 12, 10, 18, 30).millisecondsSinceEpoch,
          'seats': 4,
          'won': true,
          'place_points': 30,
          'verify_url': kVerify,
          'opponents': <Map<String, Object?>>[
            <String, Object?>{'name': 'Karim', 'friend': true},
            <String, Object?>{'name': 'Zozo', 'friend': false},
          ],
        },
        <String, Object?>{
          'at_ms': DateTime(2026, 12, 9, 12).millisecondsSinceEpoch,
          'seats': 2,
          'won': false,
          'place_points': 0,
          'verify_url': '',
          'opponents': <Map<String, Object?>>[
            <String, Object?>{'name': 'Rami', 'friend': false},
          ],
        },
      ],
};

Map<String, Object?> friendsBody([List<Map<String, Object?>>? list]) =>
    <String, Object?>{
      'friends':
          list ??
          <Map<String, Object?>>[
            <String, Object?>{
              'id': '0123456789abcdef',
              'name': 'Karim',
              'level': 5,
            },
          ],
    };

Future<C721Parts> signedIn(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final C721Parts p = C721Parts();
  p.http.setRoute(
    '/auth/google',
    200,
    jsonEncode(<String, Object?>{'name': 'Layla', 'account_key': kKey}),
  );
  await tester.runAsync(() async {
    await p.service.load();
    await p.service.signIn();
  });
  return p;
}

Widget app(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

Future<void> pumpProfile(
  WidgetTester tester,
  C721Parts p, {
  Locale locale = const Locale('en'),
  List<String>? shared,
  List<Uri>? opened,
}) async {
  tester.view.physicalSize = const Size(400, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    app(
      ProfileScreen(
        account: p.service,
        shareText: (String t) async => shared?.add(t),
        openUrl: (Uri u) async {
          opened?.add(u);
          return true;
        },
      ),
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

String textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data ?? '';

void main() {
  group('profile screen', () {
    testWidgets('renders counters, level progress and history in English', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      final List<Uri> opened = <Uri>[];
      await pumpProfile(tester, p, opened: opened);

      expect(p.http.to('/account/profile').single.bearer, kKey);
      expect(textOf(tester, const Key('profile-name')), 'Layla');
      expect(textOf(tester, const Key('profile-level-label')), 'Level 3');
      expect(textOf(tester, const Key('profile-points')), '230 points');
      // Level 3 runs from 200 to 450 points.
      expect(
        textOf(tester, const Key('profile-to-next')),
        '220 more points to level 4',
      );
      expect(textOf(tester, const Key('profile-wins')), '4');
      expect(textOf(tester, const Key('profile-losses')), '2');
      expect(textOf(tester, const Key('profile-games')), '6');
      expect(find.text('Won · 4 players'), findsOneWidget);
      expect(find.text('Lost · 2 players'), findsOneWidget);
      expect(find.text('with Karim, Zozo'), findsOneWidget);
      expect(find.text('+30'), findsOneWidget);
      // The gold number has a spoken form; the row merges it into one node.
      expect(
        find.byWidgetPredicate(
          (Widget w) =>
              w is Semantics && w.properties.label == '30 points gained',
        ),
        findsOneWidget,
      );
      // Only the game with a verify_url has the link.
      expect(find.byKey(const Key('profile-check-game')), findsOneWidget);
      await tester.tap(find.byKey(const Key('profile-check-game')));
      await tester.pumpAndSettle();
      expect(opened.single.path, contains('/verify/g-77'));
      expect(textOf(tester, const Key('profile-friend-code')), 'K7M2Q9XA');
      expect(find.text('Karim'), findsWidgets);
      expect(
        tester.getSize(find.byKey(const Key('profile-check-game'))).height,
        greaterThanOrEqualTo(48),
      );
      expect(
        tester
            .getSize(find.byKey(const Key('profile-remove-0123456789abcdef')))
            .height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('renders in Arabic, right to left', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      await pumpProfile(tester, p, locale: const Locale('ar'));

      expect(
        Directionality.of(
          tester.element(find.byKey(const Key('profile-name'))),
        ),
        TextDirection.rtl,
      );
      expect(textOf(tester, const Key('profile-level-label')), 'المستوى 3');
      expect(textOf(tester, const Key('profile-points')), '230 نقطة');
      expect(find.text('سجلّك'), findsOneWidget);
      expect(find.text('ألعابك'), findsOneWidget);
      expect(find.text('مع Karim، Zozo'), findsOneWidget);
      expect(find.text('تحقق من هاللعبة'), findsOneWidget);
      expect(find.text('فوز'), findsOneWidget);
      expect(find.text('خسارة'), findsOneWidget);
    });

    testWidgets('a new account shows the empty state', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute(
        '/account/profile',
        200,
        jsonEncode(
          profileBody(
            level: 1,
            points: 0,
            wins: 0,
            losses: 0,
            history: <Map<String, Object?>>[],
          ),
        ),
      );
      p.http.setRoute(
        '/account/friends',
        200,
        jsonEncode(friendsBody(<Map<String, Object?>>[])),
      );
      await pumpProfile(tester, p);
      expect(find.byKey(const Key('profile-empty')), findsOneWidget);
      expect(find.text('No games yet'), findsOneWidget);
      expect(find.byKey(const Key('profile-friends-empty')), findsOneWidget);
      expect(
        textOf(tester, const Key('profile-to-next')),
        '50 more points to level 2',
      );
    });

    testWidgets('a 401 asks to sign in again and forgets the key', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.errorAnswer('/account/profile', 401, 'NO_ACCOUNT');
      p.http.errorAnswer('/account/friends', 401, 'NO_ACCOUNT');
      await pumpProfile(tester, p);
      expect(
        find.byKey(const Key('profile-problem-signInAgain')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('profile-sign-in-again')), findsOneWidget);
      expect(p.service.accountKey, isNull);
      expect(p.keys.value, isNull);

      // Signing in again brings a key and loads the record.
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      await tester.tap(find.byKey(const Key('profile-sign-in-again')));
      await tester.pumpAndSettle();
      expect(p.service.accountKey, kKey);
      expect(find.byKey(const Key('profile-summary')), findsOneWidget);
    });

    testWidgets('switched off, rate limited and offline each say so', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      p.http.errorAnswer('/account/profile', 503, 'SIGN_IN_OFF');
      await pumpProfile(tester, p);
      expect(
        find.byKey(const Key('profile-problem-signInOff')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('profile-retry')), findsNothing);

      p.http.errorAnswer('/account/profile', 429, 'RATE_LIMITED');
      await tester.pumpWidget(const SizedBox());
      await pumpProfile(tester, p);
      expect(
        find.byKey(const Key('profile-problem-rateLimited')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('profile-retry')), findsOneWidget);

      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      await tester.tap(find.byKey(const Key('profile-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('profile-summary')), findsOneWidget);
    });

    testWidgets('pull to refresh loads the record again', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      await pumpProfile(tester, p);
      p.http.setRoute(
        '/account/profile',
        200,
        jsonEncode(profileBody(wins: 5)),
      );
      // Pulled from the player's name: a pull that starts on a button is
      // taken as a press by the test pointer, and the list's centre now
      // falls on one.
      await tester.fling(
        find.byKey(const Key('profile-name')),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();
      expect(p.http.to('/account/profile'), hasLength(2));
      expect(textOf(tester, const Key('profile-wins')), '5');
    });

    testWidgets('add a friend by code, refuse a bad code, remove a friend', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute(
        '/account/friends',
        200,
        jsonEncode(friendsBody(<Map<String, Object?>>[])),
      );
      await pumpProfile(tester, p);

      await tester.enterText(find.byKey(const Key('profile-code-field')), 'ab');
      await tester.tap(find.byKey(const Key('profile-add-friend')));
      await tester.pumpAndSettle();
      expect(p.http.to('/account/friends/add'), isEmpty);
      expect(
        find.text('Check the code: 8 letters and numbers, and not your own.'),
        findsOneWidget,
      );

      p.http.setRoute(
        '/account/friends/add',
        200,
        jsonEncode(<String, Object?>{
          'friend': <String, Object?>{
            'id': 'fedcba9876543210',
            'name': 'Rami',
            'level': 2,
          },
        }),
      );
      await tester.enterText(
        find.byKey(const Key('profile-code-field')),
        'm7k2q9xb',
      );
      await tester.tap(find.byKey(const Key('profile-add-friend')));
      await tester.pumpAndSettle();
      final HttpCall add = p.http.to('/account/friends/add').single;
      expect(add.bearer, kKey);
      expect(jsonDecode(add.jsonBody!), <String, Object?>{'code': 'M7K2Q9XB'});
      expect(find.text('Rami is now your friend'), findsOneWidget);
      expect(
        find.byKey(const Key('profile-friend-fedcba9876543210')),
        findsOneWidget,
      );

      p.http.setRoute(
        '/account/friends/remove',
        200,
        jsonEncode(<String, Object?>{'removed': true}),
      );
      await tester.tap(
        find.byKey(const Key('profile-remove-fedcba9876543210')),
      );
      await tester.pumpAndSettle();
      expect(
        jsonDecode(p.http.to('/account/friends/remove').single.jsonBody!),
        <String, Object?>{'id': 'fedcba9876543210'},
      );
      expect(
        find.byKey(const Key('profile-friend-fedcba9876543210')),
        findsNothing,
      );
    });

    testWidgets('an unknown code says no player has it', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      p.http.errorAnswer('/account/friends/add', 404, 'NO_SUCH_FRIEND');
      await pumpProfile(tester, p);
      await tester.enterText(
        find.byKey(const Key('profile-code-field')),
        'M7K2Q9XB',
      );
      await tester.tap(find.byKey(const Key('profile-add-friend')));
      await tester.pumpAndSettle();
      expect(find.text('No player has that code.'), findsOneWidget);
    });

    testWidgets('share sends the friend code', (WidgetTester tester) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute('/account/friends', 200, jsonEncode(friendsBody()));
      final List<String> shared = <String>[];
      await pumpProfile(tester, p, shared: shared);
      await tester.tap(find.byKey(const Key('profile-share-code')));
      await tester.pumpAndSettle();
      expect(shared.single, contains('K7M2Q9XA'));
    });
  });

  group('end card account strip', () {
    Future<void> pumpStrip(
      WidgetTester tester,
      C721Parts p, {
      List<EndCardFriendOffer> offers = const <EndCardFriendOffer>[],
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: endCardAccountStripFor(
                  account: p.service,
                  gameId: 'g-77',
                  verifyUrl: kVerify,
                  offers: offers,
                ),
              ),
            ),
          ),
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
    }

    const EndCardFriendOffer karim = EndCardFriendOffer(
      seat: 2,
      name: 'Karim',
      ref: 'ref-abc',
      color: Colors.green,
    );

    testWidgets('a win shows the points this game added', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      await pumpStrip(tester, p);
      expect(textOf(tester, const Key('end-card-points-text')), '+30 points');
    });

    testWidgets('a loss shows a warm saved line, in Arabic too', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      final Map<String, Object?> body = profileBody();
      final List<Map<String, Object?>> history =
          (body['history']! as List<Map<String, Object?>>);
      history[0]['won'] = false;
      history[0]['place_points'] = 0;
      p.http.setRoute('/account/profile', 200, jsonEncode(body));
      await pumpStrip(tester, p, locale: const Locale('ar'));
      expect(
        textOf(tester, const Key('end-card-points-text')),
        'انحفظت بسجلّك',
      );
    });

    testWidgets('a record without this game shows no line', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute(
        '/account/profile',
        200,
        jsonEncode(profileBody(history: <Map<String, Object?>>[])),
      );
      await pumpStrip(tester, p);
      expect(find.byKey(const Key('end-card-points')), findsNothing);
      await tester.pump(kEndCardRecordRetry);
      await tester.pumpAndSettle();
      expect(p.http.to('/account/profile'), hasLength(2));
      expect(find.byKey(const Key('end-card-points')), findsNothing);
    });

    testWidgets('add a friend by ref from the end card', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.setRoute(
        '/account/friends/add',
        200,
        jsonEncode(<String, Object?>{
          'friend': <String, Object?>{
            'id': '0123456789abcdef',
            'name': 'Karim',
            'level': 5,
          },
        }),
      );
      await pumpStrip(tester, p, offers: <EndCardFriendOffer>[karim]);
      final Finder button = find.byKey(const Key('end-card-add-friend-2'));
      expect(find.text('Add Karim as a friend'), findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pumpAndSettle();
      final HttpCall add = p.http.to('/account/friends/add').single;
      expect(add.bearer, kKey);
      expect(jsonDecode(add.jsonBody!), <String, Object?>{'ref': 'ref-abc'});
      expect(find.text('Karim is your friend'), findsOneWidget);
    });

    testWidgets('an expired ref says it is no longer available', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await signedIn(tester);
      p.http.setRoute('/account/profile', 200, jsonEncode(profileBody()));
      p.http.errorAnswer('/account/friends/add', 404, 'NO_SUCH_FRIEND');
      await pumpStrip(tester, p, offers: <EndCardFriendOffer>[karim]);
      await tester.tap(find.byKey(const Key('end-card-add-friend-2')));
      await tester.pumpAndSettle();
      expect(find.text('Adding Karim is no longer available'), findsOneWidget);
    });

    testWidgets('a guest gets no strip and no request', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final C721Parts p = C721Parts();
      await tester.runAsync(p.service.load);
      expect(
        endCardAccountStripFor(
          account: p.service,
          gameId: 'g-77',
          verifyUrl: kVerify,
          offers: const <EndCardFriendOffer>[karim],
        ),
        isNull,
      );
      expect(
        p.http.calls.where((HttpCall c) => c.url.path.startsWith('/account')),
        isEmpty,
      );
    });

    testWidgets('signed in with no key also gets no strip', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final C721Parts p = C721Parts();
      await tester.runAsync(() async {
        await p.service.load();
        await p.service.signIn();
      });
      expect(p.service.signedIn, isTrue);
      expect(
        endCardAccountStripFor(
          account: p.service,
          gameId: 'g-77',
          verifyUrl: kVerify,
          offers: const <EndCardFriendOffer>[],
        ),
        isNull,
      );
    });
  });

  test('level progress reads the level start and next level points', () {
    const AccountProfile profile = AccountProfile(
      name: 'Layla',
      friendCode: 'K7M2Q9XA',
      level: 2,
      points: 125,
      nextLevelPoints: 200,
      wins: 3,
      losses: 1,
      games: 4,
      history: <GameRecordEntry>[],
    );
    expect(profile.levelStartPoints, 50);
    expect(profile.pointsToNextLevel, 75);
    expect(profile.levelProgress, closeTo(0.5, 1e-9));
  });
}
