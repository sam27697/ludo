// X312, client half: the player sheet, Report and Hide (order 793).
//
// Every expected string is written out from the order's table, not read back
// from the generated localizations, so a wrong translation fails here.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/l10n/gen/app_localizations_ar.dart';
import 'package:ludo_client/l10n/gen/app_localizations_en.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/hidden_players.dart';
import 'package:ludo_client/src/league_screen.dart';
import 'package:ludo_client/src/photo_avatar.dart';
import 'package:ludo_client/src/player_sheet.dart';
import 'package:ludo_client/src/profile_photo.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

const String kKey = 'KEY-x312-sheet-0123456789abcdefghijklmnop';
const String kPhoto = '0123456789abcdef0123456789abcdef';
const String kOtherPhoto = 'fedcba9876543210fedcba9876543210';
const String kKarimId = '0123456789abcdef';
const String kZozoId = '1123456789abcdef';
const String kHidden = 'Hidden player';
const String kHint = 'open this player';
const String kKarimSpoken = 'Place 1, Karim, level 4, points this week: 340';
const String kHiddenSpoken =
    'Place 1, Hidden player, level 4, points this week: 340';

/// How to run one test of this file again.
String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/x312_player_sheet_test.dart '
    '(the failing test name is printed above; pass it to --plain-name)';

class Cues implements FeedbackService {
  final List<FeedbackCue> played = <FeedbackCue>[];

  @override
  void play(FeedbackCue cue) => played.add(cue);
}

/// The mail app or browser: records every address, then answers or throws.
class Opener {
  Opener({this.answer = true, this.error, this.gate});

  bool answer;
  Object? error;
  Completer<bool>? gate;
  final List<Uri> opened = <Uri>[];

  Future<bool> call(Uri url) async {
    opened.add(url);
    if (error != null) throw error!;
    if (gate != null) return gate!.future;
    return answer;
  }
}

Widget app(Widget home, {Locale locale = const Locale('en'), Cues? cues}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (BuildContext _, Widget? child) => FeedbackScope(
      settings: FeedbackSettings.forTest(),
      service: cues ?? Cues(),
      child: child!,
    ),
    home: home,
  );
}

Future<C721Parts> signedIn(WidgetTester tester) async {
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

Map<String, Object?> row(
  int rank,
  String name, {
  int level = 3,
  int points = 100,
  String? photo,
  bool me = false,
}) => <String, Object?>{
  'rank': rank,
  'name': name,
  'level': level,
  'points': points,
  'photo': ?photo,
  if (me) 'me': true,
};

List<Map<String, Object?>> defaultRows() => <Map<String, Object?>>[
  row(1, 'Karim', level: 4, points: 340, photo: kPhoto),
  row(2, 'Layla', points: 120, me: true),
  row(3, 'Zozo', level: 2, points: 40),
];

void setLeague(C721Parts p, List<Map<String, Object?>> rows) {
  p.http.setRoute(
    '/account/league',
    200,
    jsonEncode(<String, Object?>{
      'week': '2026-W52',
      'ends_ms': 1798761600000,
      'seconds_left': 3 * 86400,
      'league': 2,
      'players': rows.length,
      'rows': rows,
      'me': <String, Object?>{'rank': 2, 'points': 120},
      'last_week': null,
    }),
  );
}

void tallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<C721Parts> pumpLeague(
  WidgetTester tester, {
  List<Map<String, Object?>>? rows,
  Locale locale = const Locale('en'),
  Opener? opener,
  Cues? cues,
}) async {
  final C721Parts p = await signedIn(tester);
  setLeague(p, rows ?? defaultRows());
  tallView(tester);
  await tester.pumpWidget(
    app(
      LeagueScreen(account: p.service, openUrl: opener?.call),
      locale: locale,
      cues: cues,
    ),
  );
  await tester.pumpAndSettle();
  return p;
}

Future<C721Parts> pumpProfile(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Opener? opener,
  Cues? cues,
}) async {
  final C721Parts p = await signedIn(tester);
  setLeague(p, defaultRows());
  p.http.setRoute(
    '/account/profile',
    200,
    jsonEncode(<String, Object?>{
      'name': 'Layla',
      'friend_code': 'K7M2Q9XA',
      'level': 3,
      'points': 230,
      'next_level_points': 450,
      'wins': 4,
      'losses': 2,
      'games': 6,
      'history': <Object?>[],
    }),
  );
  p.http.setRoute(
    '/account/friends',
    200,
    jsonEncode(<String, Object?>{
      'friends': <Object?>[
        <String, Object?>{
          'id': kKarimId,
          'name': 'Karim',
          'level': 5,
          'photo': kPhoto,
        },
        <String, Object?>{'id': kZozoId, 'name': 'Zozo', 'level': 1},
      ],
    }),
  );
  p.http.setRoute(
    '/account/friends/remove',
    200,
    jsonEncode(<String, Object?>{'removed': true}),
  );
  tester.view.physicalSize = const Size(800, 4800);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final Directory dir = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('x312'),
  ))!;
  addTearDown(() => dir.deleteSync(recursive: true));
  devicePhotoStore = DevicePhotoStore(directory: () async => dir);
  await tester.pumpWidget(
    app(
      ProfileScreen(account: p.service, openUrl: opener?.call),
      locale: locale,
      cues: cues,
    ),
  );
  await tester.pumpAndSettle();
  return p;
}

/// A blank page with one button that opens the sheet through the public call.
Future<void> pumpDirect(
  WidgetTester tester, {
  String name = 'Karim',
  String? photo = kPhoto,
  Locale locale = const Locale('en'),
  Opener? opener,
  Cues? cues,
}) async {
  await tester.pumpWidget(
    app(
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => TextButton(
            key: const Key('x312-open'),
            onPressed: () => showPlayerSheet(
              context,
              name: name,
              level: 4,
              origin: kC721Origin,
              place: PlayerPlace.league,
              photo: photo,
              openUrl: opener?.call,
            ),
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
      cues: cues,
    ),
  );
  await tester.tap(find.byKey(const Key('x312-open')));
  await tester.pumpAndSettle();
}

const Key kSheet = Key('player-sheet');
const Key kName = Key('player-sheet-name');
const Key kReport = Key('player-sheet-report');
const Key kHide = Key('player-sheet-hide');
const Key kShow = Key('player-sheet-show');
const Key kLine = Key('player-sheet-line');

Future<void> tapKey(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

/// The words of the Text widget at [key], or of the one Text below it.
String words(WidgetTester tester, Key key) {
  final Finder text = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Text),
    matchRoot: true,
  );
  expect(text, findsOneWidget, reason: repro('one Text at or under $key'));
  final Text t = tester.widget<Text>(text);
  return t.data ?? t.textSpan!.toPlainText();
}

PhotoAvatar avatarUnder(WidgetTester tester, Key key) =>
    tester.widget<PhotoAvatar>(
      find.descendant(
        of: find.byKey(key),
        matching: find.byType(PhotoAvatar),
        matchRoot: true,
      ),
    );

/// Every string a player can read or hear on the screen now.
List<String> everyString(WidgetTester tester) {
  final List<String> out = <String>[
    for (final Text t in tester.widgetList<Text>(find.byType(Text)))
      t.data ?? t.textSpan?.toPlainText() ?? '',
    for (final Tooltip t in tester.widgetList<Tooltip>(find.byType(Tooltip)))
      t.message ?? '',
  ];
  void visit(SemanticsNode node) {
    final SemanticsData d = node.getSemanticsData();
    out.addAll(<String>[d.label, d.value, d.hint, d.tooltip]);
    node.visitChildren((SemanticsNode child) {
      visit(child);
      return true;
    });
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return out;
}

void expectNoTrace(WidgetTester tester, String name, String scenario) {
  final List<String> found = everyString(tester)
      .where((String s) => s.contains(name))
      .toList();
  expect(
    found,
    isEmpty,
    reason: repro(
      '$scenario: no Text, tooltip or spoken label may hold "$name"',
    ),
  );
}

Future<List<String>> stored() async =>
    (await SharedPreferences.getInstance()).getStringList('hidden_players') ??
    <String>[];

/// Checks one report address against the order's words.
void expectReport(
  Uri uri, {
  required String body,
  required DateTime before,
  required String scenario,
}) {
  expect(uri.scheme, 'mailto', reason: repro('$scenario: scheme of $uri'));
  expect(
    uri.path,
    'support@mohamadfayad.com',
    reason: repro('$scenario: address of $uri'),
  );
  expect(
    uri.queryParameters['subject'],
    'ProveFair Ludo report',
    reason: repro('$scenario: subject of $uri'),
  );
  final String got = uri.queryParameters['body'] ?? '';
  final RegExp time = RegExp(r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z');
  final Match? match = time.firstMatch(got);
  expect(
    match,
    isNotNull,
    reason: repro('$scenario: an ISO UTC time ending in Z in body "$got"'),
  );
  expect(
    got.replaceFirst(match!.group(0)!, '<time>'),
    body,
    reason: repro('$scenario: decoded mail body'),
  );
  final DateTime at = DateTime.parse(match.group(0)!);
  expect(
    at.isAfter(before.subtract(const Duration(minutes: 1))) &&
        at.isBefore(DateTime.now().toUtc().add(const Duration(minutes: 1))),
    isTrue,
    reason: repro('$scenario: time of the report is now, got $at'),
  );
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await hiddenPlayers.load();
  });
  tearDown(() {
    devicePhotoStore = DevicePhotoStore();
  });

  group('HiddenPlayers', () {
    test('the store key and the two entry shapes', () async {
      expect(kHiddenPlayersKey, 'hidden_players', reason: repro('key'));
      await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
      await hiddenPlayers.hide(name: 'Zozo');
      expect(
        await stored(),
        unorderedEquals(<String>['photo:$kPhoto', 'name:Zozo']),
        reason: repro('hide with a photo, then hide without one'),
      );
    });

    test('a photo entry never matches by name', () async {
      await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
      expect(
        hiddenPlayers.isHidden(name: 'Karim', photo: kPhoto),
        isTrue,
        reason: repro('same photo'),
      );
      expect(
        hiddenPlayers.isHidden(name: 'Renamed', photo: kPhoto),
        isTrue,
        reason: repro('same photo under a new name'),
      );
      expect(
        hiddenPlayers.isHidden(name: 'Karim', photo: kOtherPhoto),
        isFalse,
        reason: repro('another player named Karim, another photo'),
      );
      expect(
        hiddenPlayers.isHidden(name: 'Karim'),
        isFalse,
        reason: repro('another player named Karim, no photo'),
      );
    });

    test('a name entry covers only the player without a photo', () async {
      await hiddenPlayers.hide(name: 'Zozo');
      expect(
        hiddenPlayers.isHidden(name: 'Zozo'),
        isTrue,
        reason: repro('same name, no photo'),
      );
      expect(
        hiddenPlayers.isHidden(name: 'Zozo', photo: kPhoto),
        isFalse,
        reason: repro('the same name now has a photo: the key is the photo'),
      );
      expect(
        hiddenPlayers.isHidden(name: 'zozo2'),
        isFalse,
        reason: repro('another name'),
      );
    });

    test('a name shaped like a photo entry hides no photo', () async {
      await hiddenPlayers.hide(name: 'photo:$kPhoto');
      expect(
        hiddenPlayers.isHidden(name: 'Karim', photo: kPhoto),
        isFalse,
        reason: repro('a player named "photo:<id>" was hidden'),
      );
    });

    test('hide twice, show once: visible and nothing left behind', () async {
      await hiddenPlayers.hide(name: 'Zozo');
      await hiddenPlayers.hide(name: 'Zozo');
      await hiddenPlayers.show(name: 'Zozo');
      expect(
        hiddenPlayers.isHidden(name: 'Zozo'),
        isFalse,
        reason: repro('a replayed hide, then one show'),
      );
      expect(await stored(), isEmpty, reason: repro('store after show'));
      await hiddenPlayers.show(name: 'Nobody');
      expect(await stored(), isEmpty, reason: repro('show of a stranger'));
    });

    test('two hides at once are both kept', () async {
      await Future.wait(<Future<void>>[
        hiddenPlayers.hide(name: 'Karim', photo: kPhoto),
        hiddenPlayers.hide(name: 'Zozo'),
      ]);
      expect(
        await stored(),
        unorderedEquals(<String>['photo:$kPhoto', 'name:Zozo']),
        reason: repro('two hides started together'),
      );
    });

    test('a new instance over the same store sees the choice', () async {
      await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
      final HiddenPlayers again = HiddenPlayers();
      await again.load();
      await again.load();
      expect(
        again.isHidden(name: 'Karim', photo: kPhoto),
        isTrue,
        reason: repro('second instance, loaded twice'),
      );
      await again.show(name: 'Karim', photo: kPhoto);
      await hiddenPlayers.load();
      expect(
        hiddenPlayers.isHidden(name: 'Karim', photo: kPhoto),
        isFalse,
        reason: repro('load() again after another instance showed the player'),
      );
    });

    test('hide and show tell the listeners', () async {
      int told = 0;
      void listen() => told += 1;
      hiddenPlayers.addListener(listen);
      addTearDown(() => hiddenPlayers.removeListener(listen));
      await hiddenPlayers.hide(name: 'Zozo');
      expect(told, greaterThan(0), reason: repro('hide notifies'));
      final int afterHide = told;
      await hiddenPlayers.show(name: 'Zozo');
      expect(told, greaterThan(afterHide), reason: repro('show notifies'));
    });

    test('an unreadable store is reported, not thrown', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'hidden_players': 42,
      });
      final List<FlutterErrorDetails> reported = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? previous = FlutterError.onError;
      FlutterError.onError = reported.add;
      try {
        await HiddenPlayers().load();
      } finally {
        FlutterError.onError = previous;
      }
      expect(
        reported,
        hasLength(1),
        reason: repro('store holds the integer 42 under hidden_players'),
      );
    });
  });

  group('the order\'s words', () {
    test('English', () {
      final AppLocalizations l = AppLocalizationsEn();
      expect(
        <String>[
          l.playerOpenHint,
          l.hiddenPlayer,
          l.playerHide,
          l.playerShow,
          l.playerHideNote,
          l.playerReport,
          l.playerReportBody('N', 'P', 'W', 'T'),
          l.playerReportNoPhoto,
          l.playerReportLeague,
          l.playerReportFriends,
        ],
        <String>[
          kHint,
          kHidden,
          'Hide this player',
          'Show again',
          'Only on this phone. If they change their photo, you may see them '
              'again.',
          'Report this player',
          'Player: N\nPhoto: P\nSeen in: W\nTime: T',
          'no photo',
          'weekly league',
          'friends list',
        ],
        reason: repro('English strings of the order'),
      );
    });

    test('Arabic', () {
      final AppLocalizations l = AppLocalizationsAr();
      expect(
        <String>[
          l.playerOpenHint,
          l.hiddenPlayer,
          l.playerHide,
          l.playerShow,
          l.playerHideNote,
          l.playerReport,
          l.playerReportBody('N', 'P', 'W', 'T'),
          l.playerReportNoPhoto,
          l.playerReportLeague,
          l.playerReportFriends,
        ],
        <String>[
          'تفتح هاللاعب',
          'لاعب مخبّى',
          'خبّي هاللاعب',
          'بيّنه من جديد',
          'بس على هالموبايل. إذا غيّر صورته ممكن ترجع تشوفه.',
          'بلّغ عن هاللاعب',
          'اللاعب: N\nالصورة: P\nالمكان: W\nالوقت: T',
          'ما في صورة',
          'الدوري الأسبوعي',
          'قائمة الأصحاب',
        ],
        reason: repro('Arabic strings of the order'),
      );
    });
  });

  group('league rows', () {
    testWidgets('my own row does nothing and is not a button', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpLeague(tester);
      expect(
        tester.getSemantics(find.byKey(const Key('league-row-2'))),
        isSemantics(
          label: 'Place 2, Layla, that is you, level 3, points this week: 120',
          isButton: false,
          hasTapAction: false,
        ),
        reason: repro('own row semantics'),
      );
      await tester.tap(find.byKey(const Key('league-row-2')));
      await tester.longPress(find.byKey(const Key('league-row-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(kSheet), findsNothing, reason: repro('tap own row'));
      semantics.dispose();
    });

    testWidgets('another row keeps its label, is a button and opens', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      final Cues cues = Cues();
      await pumpLeague(tester, cues: cues);
      expect(
        tester.getSemantics(find.byKey(const Key('league-row-1'))),
        isSemantics(
          label: kKarimSpoken,
          isButton: true,
          hasTapAction: true,
          onTapHint: kHint,
        ),
        reason: repro('row of another player'),
      );
      cues.played.clear();
      await tapKey(tester, const Key('league-row-1'));
      expect(find.byKey(kSheet), findsOneWidget, reason: repro('tap row 1'));
      expect(words(tester, kName), 'Karim', reason: repro('sheet name'));
      expect(
        words(tester, const Key('player-sheet-level')),
        contains('4'),
        reason: repro('sheet level'),
      );
      final PhotoAvatar avatar = avatarUnder(
        tester,
        const Key('player-sheet-avatar'),
      );
      expect(avatar.photo, kPhoto, reason: repro('sheet photo'));
      expect(avatar.origin, kC721Origin, reason: repro('sheet photo origin'));
      expect(avatar.size, 96, reason: repro('sheet photo size'));
      expect(find.byKey(kReport), findsOneWidget, reason: repro('Report'));
      expect(find.byKey(kHide), findsOneWidget, reason: repro('Hide'));
      expect(find.byKey(kShow), findsNothing, reason: repro('no Show'));
      expect(
        words(tester, const Key('player-sheet-hide-note')),
        'Only on this phone. If they change their photo, you may see them '
        'again.',
        reason: repro('the note under Hide'),
      );
      expect(find.byKey(kLine), findsNothing, reason: repro('no line yet'));
      semantics.dispose();
    });

    testWidgets('the screen reader tap opens the sheet', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpLeague(tester);
      tester.semantics.tap(find.semantics.byLabel(kKarimSpoken));
      await tester.pumpAndSettle();
      expect(
        find.byKey(kSheet),
        findsOneWidget,
        reason: repro('semantics tap on row 1'),
      );
      semantics.dispose();
    });

    testWidgets('Hide changes the row at once, Show again restores it', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      final Cues cues = Cues();
      await pumpLeague(tester, cues: cues);
      await tapKey(tester, const Key('league-row-1'));
      cues.played.clear();
      await tapKey(tester, kHide);
      expect(cues.played, <FeedbackCue>[
        FeedbackCue.tap,
      ], reason: repro('Hide plays the tap cue'));
      expect(find.byKey(kSheet), findsNothing, reason: repro('Hide closes'));
      const Key karim = Key('league-row-1');
      expect(
        find.descendant(of: find.byKey(karim), matching: find.text(kHidden)),
        findsOneWidget,
        reason: repro('row 1 after Hide'),
      );
      final PhotoAvatar avatar = avatarUnder(tester, karim);
      expect(avatar.name, kHidden, reason: repro('hidden avatar name'));
      expect(avatar.photo, isNull, reason: repro('hidden avatar photo'));
      expect(avatar.bytes, isNull, reason: repro('hidden avatar bytes'));
      expect(
        tester.getSemantics(find.byKey(karim)),
        isSemantics(
          label: kHiddenSpoken,
          isButton: true,
          hasTapAction: true,
          onTapHint: kHint,
        ),
        reason: repro('hidden row semantics'),
      );
      expectNoTrace(tester, 'Karim', 'league after Hide');

      await tapKey(tester, karim);
      expect(words(tester, kName), kHidden, reason: repro('hidden sheet'));
      final PhotoAvatar big = avatarUnder(
        tester,
        const Key('player-sheet-avatar'),
      );
      expect(big.photo, isNull, reason: repro('hidden sheet shows no photo'));
      expect(big.name, kHidden, reason: repro('hidden sheet avatar name'));
      expect(find.byKey(kHide), findsNothing, reason: repro('no second Hide'));
      expect(
        find.byKey(kReport),
        findsOneWidget,
        reason: repro('Report stays'),
      );
      expectNoTrace(tester, 'Karim', 'hidden sheet');

      cues.played.clear();
      await tapKey(tester, kShow);
      expect(cues.played, <FeedbackCue>[
        FeedbackCue.tap,
      ], reason: repro('Show again plays the tap cue'));
      expect(find.byKey(kSheet), findsNothing, reason: repro('Show closes'));
      expect(
        avatarUnder(tester, karim).photo,
        kPhoto,
        reason: repro('photo is back'),
      );
      expect(
        tester.getSemantics(find.byKey(karim)),
        isSemantics(label: kKarimSpoken, isButton: true, onTapHint: kHint),
        reason: repro('label is back'),
      );
      expect(await stored(), isEmpty, reason: repro('store after Show again'));
      semantics.dispose();
    });

    testWidgets('Hide tapped twice closes the sheet, not the screen', (
      WidgetTester tester,
    ) async {
      await pumpLeague(tester);
      await tapKey(tester, const Key('league-row-1'));
      await tester.tap(find.byKey(kHide));
      await tester.tap(find.byKey(kHide), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('league-screen')),
        findsOneWidget,
        reason: repro('two taps on Hide before the next frame'),
      );
      expect(find.byKey(kSheet), findsNothing, reason: repro('sheet closed'));
      expect(await stored(), <String>[
        'photo:$kPhoto',
      ], reason: repro('one entry after two taps'));
    });

    testWidgets('a hidden choice is applied from the first row drawn', (
      WidgetTester tester,
    ) async {
      // Written behind the back of the global: the screen must load it.
      SharedPreferences.setMockInitialValues(<String, Object>{
        'hidden_players': <String>['photo:$kPhoto'],
      });
      final C721Parts p = await signedIn(tester);
      setLeague(p, defaultRows());
      tallView(tester);
      await tester.pumpWidget(app(LeagueScreen(account: p.service)));
      for (int frame = 0; frame < 30; frame++) {
        expect(
          find.text('Karim'),
          findsNothing,
          reason: repro('hidden name visible in frame $frame after opening'),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(
        find.text(kHidden),
        findsOneWidget,
        reason: repro('league opened with photo:$kPhoto in the store'),
      );
    });

    testWidgets('an unreadable store does not stop the league', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'hidden_players': 42,
      });
      final List<Object> reported = <Object>[];
      final FlutterExceptionHandler? previous = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails d) =>
          reported.add(d.exception);
      try {
        await pumpLeague(tester);
      } finally {
        FlutterError.onError = previous;
      }
      expect(
        find.byKey(const Key('league-row-1')),
        findsOneWidget,
        reason: repro('store holds 42 under hidden_players; got $reported'),
      );
      expect(reported, isNotEmpty, reason: repro('the read error is reported'));
    });

    testWidgets('same name: only the hidden photo goes', (
      WidgetTester tester,
    ) async {
      await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
      await pumpLeague(
        tester,
        rows: <Map<String, Object?>>[
          row(1, 'Karim', photo: kPhoto),
          row(2, 'Karim', photo: kOtherPhoto),
          row(3, 'Karim'),
        ],
      );
      expect(find.text(kHidden), findsOneWidget, reason: repro('one hidden'));
      expect(find.text('Karim'), findsNWidgets(2), reason: repro('two shown'));
      expect(
        avatarUnder(tester, const Key('league-row-2')).photo,
        kOtherPhoto,
        reason: repro('the other Karim keeps the photo'),
      );
    });

    testWidgets('a player without a photo is hidden by name, a photo shows '
        'them again', (WidgetTester tester) async {
      await pumpLeague(tester);
      await tapKey(tester, const Key('league-row-3'));
      await tapKey(tester, kHide);
      expect(await stored(), <String>[
        'name:Zozo',
      ], reason: repro('hide a row without a photo'));
      await tester.pumpWidget(const SizedBox());
      await pumpLeague(
        tester,
        rows: <Map<String, Object?>>[row(1, 'Zozo', photo: kOtherPhoto)],
      );
      expect(
        find.text('Zozo'),
        findsOneWidget,
        reason: repro('Zozo, hidden by name, now has a photo'),
      );
    });

    testWidgets('the player\'s own row is never hidden by a namesake', (
      WidgetTester tester,
    ) async {
      // Not spelled out by the order: a hidden stranger called like me.
      await hiddenPlayers.hide(name: 'Layla');
      await pumpLeague(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('league-row-2')),
          matching: find.text('Layla'),
        ),
        findsOneWidget,
        reason: repro('own row with name:Layla in the store'),
      );
    });
  });

  group('report from the league', () {
    for (final (String lang, String body) in <(String, String)>[
      (
        'en',
        'Player: Karim\nPhoto: $kPhoto\nSeen in: weekly league\nTime: <time>',
      ),
      (
        'ar',
        'اللاعب: Karim\nالصورة: $kPhoto\nالمكان: الدوري الأسبوعي\n'
            'الوقت: <time>',
      ),
    ]) {
      testWidgets('the mail, $lang', (WidgetTester tester) async {
        final Opener opener = Opener();
        final Cues cues = Cues();
        await pumpLeague(
          tester,
          locale: Locale(lang),
          opener: opener,
          cues: cues,
        );
        await tapKey(tester, const Key('league-row-1'));
        cues.played.clear();
        final DateTime before = DateTime.now().toUtc();
        await tapKey(tester, kReport);
        expect(opener.opened, hasLength(1), reason: repro('$lang: one mail'));
        expectReport(
          opener.opened.single,
          body: body,
          before: before,
          scenario: 'league row 1, $lang',
        );
        expect(cues.played, <FeedbackCue>[
          FeedbackCue.tap,
        ], reason: repro('$lang: Report plays the tap cue only'));
        expect(find.byKey(kSheet), findsOneWidget, reason: repro('stays open'));
        expect(find.byKey(kLine), findsNothing, reason: repro('no failure'));
      });
    }

    testWidgets('no photo is said in words, en', (WidgetTester tester) async {
      final Opener opener = Opener();
      await pumpLeague(tester, opener: opener);
      await tapKey(tester, const Key('league-row-3'));
      final DateTime before = DateTime.now().toUtc();
      await tapKey(tester, kReport);
      expectReport(
        opener.opened.single,
        body:
            'Player: Zozo\nPhoto: no photo\nSeen in: weekly league\n'
            'Time: <time>',
        before: before,
        scenario: 'league row 3, no photo',
      );
    });

    testWidgets('a hidden player is reported under the real name', (
      WidgetTester tester,
    ) async {
      await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
      final Opener opener = Opener();
      await pumpLeague(tester, opener: opener);
      await tapKey(tester, const Key('league-row-1'));
      final DateTime before = DateTime.now().toUtc();
      await tapKey(tester, kReport);
      expectReport(
        opener.opened.single,
        body:
            'Player: Karim\nPhoto: $kPhoto\nSeen in: weekly league\n'
            'Time: <time>',
        before: before,
        scenario: 'report on a hidden league row',
      );
      expect(words(tester, kName), kHidden, reason: repro('sheet stays quiet'));
    });

    testWidgets('a name with mail syntax stays inside the body', (
      WidgetTester tester,
    ) async {
      const String name = 'a&cc=x@y.z?#+ %20';
      final Opener opener = Opener();
      await pumpDirect(tester, name: name, photo: null, opener: opener);
      final DateTime before = DateTime.now().toUtc();
      await tapKey(tester, kReport);
      final Uri uri = opener.opened.single;
      expect(
        uri.queryParameters.keys,
        unorderedEquals(<String>['subject', 'body']),
        reason: repro('name "$name" adds no mail header: $uri'),
      );
      expectReport(
        uri,
        body:
            'Player: $name\nPhoto: no photo\nSeen in: weekly league\n'
            'Time: <time>',
        before: before,
        scenario: 'name "$name"',
      );
    });

    for (final (String scenario, Opener Function() make)
        in <(String, Opener Function())>[
          ('openUrl answers false', () => Opener(answer: false)),
          ('openUrl throws', () => Opener(error: StateError('no mail app'))),
        ]) {
      for (final (String lang, String line) in <(String, String)>[
        ('en', 'Could not open your mail app.'),
        ('ar', 'ما قدرت افتح تطبيق الإيميل.'),
      ]) {
        testWidgets('$scenario: the line in the sheet, $lang', (
          WidgetTester tester,
        ) async {
          final Opener opener = make();
          final Cues cues = Cues();
          await pumpLeague(
            tester,
            locale: Locale(lang),
            opener: opener,
            cues: cues,
          );
          await tapKey(tester, const Key('league-row-1'));
          cues.played.clear();
          await tapKey(tester, kReport);
          await tapKey(tester, kReport);
          tester.takeException();
          expect(opener.opened, hasLength(2), reason: repro('two tries'));
          expect(
            find.byKey(kSheet),
            findsOneWidget,
            reason: repro('$scenario: the sheet stays open'),
          );
          expect(
            find.descendant(
              of: find.byKey(kSheet),
              matching: find.byKey(kLine),
            ),
            findsOneWidget,
            reason: repro('$scenario: one line inside the sheet after 2 tries'),
          );
          expect(words(tester, kLine), line, reason: repro('$scenario, $lang'));
          expect(
            find.byType(SnackBar),
            findsNothing,
            reason: repro('$scenario: no snackbar behind the sheet'),
          );
          expect(
            cues.played.where((FeedbackCue c) => c == FeedbackCue.invalidTap),
            hasLength(2),
            reason: repro('$scenario: invalidTap once a try: ${cues.played}'),
          );
        });
      }
    }

    testWidgets('the sheet is closed before the mail app answers', (
      WidgetTester tester,
    ) async {
      final Opener opener = Opener(gate: Completer<bool>());
      await pumpLeague(tester, opener: opener);
      await tapKey(tester, const Key('league-row-1'));
      await tapKey(tester, kReport);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(kSheet), findsNothing, reason: repro('back closes'));
      opener.gate!.complete(false);
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: repro('openUrl answered false after the sheet was closed'),
      );
    });
  });

  group('friends in the profile', () {
    const Key karim = Key('profile-friend-open-$kKarimId');
    const Key zozo = Key('profile-friend-open-$kZozoId');
    const Key removeKarim = Key('profile-remove-$kKarimId');

    testWidgets('photo and words are one button that opens the sheet', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpProfile(tester);
      final SemanticsNode node = tester.getSemantics(find.byKey(karim));
      expect(
        node,
        isSemantics(isButton: true, hasTapAction: true, onTapHint: kHint),
        reason: repro('friend row semantics'),
      );
      expect(
        node.label,
        allOf(contains('Karim'), contains('Level 5')),
        reason: repro('friend row spoken label, got "${node.label}"'),
      );
      expect(
        tester.getSize(find.byKey(karim)).height,
        greaterThanOrEqualTo(48),
        reason: repro('friend row height'),
      );
      expect(
        find.descendant(
          of: find.byKey(karim),
          matching: find.byKey(removeKarim),
        ),
        findsNothing,
        reason: repro('the remove button is outside the row target'),
      );
      expect(
        find.descendant(
          of: find.byKey(karim),
          matching: find.byType(PhotoAvatar),
        ),
        findsOneWidget,
        reason: repro('the photo is part of the row target'),
      );
      await tapKey(tester, karim);
      expect(words(tester, kName), 'Karim', reason: repro('friend sheet'));
      expect(
        words(tester, const Key('player-sheet-level')),
        contains('5'),
        reason: repro('friend sheet level'),
      );
      expect(
        avatarUnder(tester, const Key('player-sheet-avatar')).photo,
        kPhoto,
        reason: repro('friend sheet photo'),
      );
      semantics.dispose();
    });

    testWidgets('the remove button removes and opens nothing', (
      WidgetTester tester,
    ) async {
      final C721Parts p = await pumpProfile(tester);
      await tapKey(tester, removeKarim);
      expect(find.byKey(kSheet), findsNothing, reason: repro('tap remove'));
      expect(
        p.http.to('/account/friends/remove').single.decoded,
        <String, Object?>{'id': kKarimId},
        reason: repro('one remove call; calls: ${p.http.describe()}'),
      );
      expect(find.byKey(karim), findsNothing, reason: repro('row is gone'));
    });

    testWidgets('Hide leaves no trace of the name, the remove words included', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpProfile(tester);
      await tapKey(tester, karim);
      await tapKey(tester, kHide);
      expect(find.byKey(kSheet), findsNothing, reason: repro('Hide closes'));
      final PhotoAvatar avatar = avatarUnder(tester, karim);
      expect(avatar.name, kHidden, reason: repro('hidden friend avatar'));
      expect(avatar.photo, isNull, reason: repro('hidden friend photo'));
      final SemanticsNode node = tester.getSemantics(find.byKey(karim));
      expect(
        node.label,
        contains(kHidden),
        reason: repro('hidden friend label "${node.label}"'),
      );
      expect(
        tester.widget<IconButton>(find.byKey(removeKarim)).tooltip,
        'Remove $kHidden',
        reason: repro('remove tooltip of a hidden friend'),
      );
      expectNoTrace(tester, 'Karim', 'profile after Hide');

      await tapKey(tester, karim);
      await tapKey(tester, kShow);
      expect(
        avatarUnder(tester, karim).photo,
        kPhoto,
        reason: repro('photo after Show again'),
      );
      expect(
        tester.widget<IconButton>(find.byKey(removeKarim)).tooltip,
        'Remove Karim',
        reason: repro('tooltip after Show again'),
      );

      await tapKey(tester, karim);
      await tapKey(tester, kHide);
      await tapKey(tester, removeKarim);
      expect(
        find.text('$kHidden is no longer in your friends'),
        findsOneWidget,
        reason: repro('the removed line of a hidden friend'),
      );
      expectNoTrace(tester, 'Karim', 'profile after removing a hidden friend');
      semantics.dispose();
    });

    testWidgets('a hidden friend is hidden when the profile opens', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'hidden_players': <String>['name:Zozo'],
      });
      await pumpProfile(tester);
      expect(find.text('Zozo'), findsNothing, reason: repro('name:Zozo'));
      expect(
        avatarUnder(tester, zozo).name,
        kHidden,
        reason: repro('name:Zozo stored before the profile opened'),
      );
    });

    for (final (String lang, String body) in <(String, String)>[
      (
        'en',
        'Player: Karim\nPhoto: $kPhoto\nSeen in: friends list\nTime: <time>',
      ),
      (
        'ar',
        'اللاعب: Karim\nالصورة: $kPhoto\nالمكان: قائمة الأصحاب\n'
            'الوقت: <time>',
      ),
    ]) {
      testWidgets('report a hidden friend, $lang', (WidgetTester tester) async {
        await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
        final Opener opener = Opener();
        await pumpProfile(tester, locale: Locale(lang), opener: opener);
        await tapKey(tester, karim);
        final DateTime before = DateTime.now().toUtc();
        await tapKey(tester, kReport);
        expectReport(
          opener.opened.single,
          body: body,
          before: before,
          scenario: 'hidden friend, $lang',
        );
      });
    }

    testWidgets('the league opened from the profile gets the same openUrl', (
      WidgetTester tester,
    ) async {
      final Opener opener = Opener();
      await pumpProfile(tester, opener: opener);
      await tapKey(tester, const Key('profile-league'));
      await tapKey(tester, const Key('league-row-1'));
      await tapKey(tester, kReport);
      expect(opener.opened.map((Uri u) => u.scheme), <String>[
        'mailto',
      ], reason: repro('profile, league button, row 1, Report'));
    });

    testWidgets('a friend hidden from the league is hidden on the way back', (
      WidgetTester tester,
    ) async {
      await pumpProfile(tester);
      await tapKey(tester, const Key('profile-league'));
      await tapKey(tester, const Key('league-row-1'));
      await tapKey(tester, kHide);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        avatarUnder(tester, karim).name,
        kHidden,
        reason: repro('same photo hidden in the league, then back to profile'),
      );
    });
  });

  group('the sheet itself', () {
    for (final String lang in <String>['en', 'ar']) {
      for (final bool hidden in <bool>[false, true]) {
        final String what = '$lang, ${hidden ? 'hidden' : 'shown'}';

        testWidgets('targets of 48 and direction, $what', (
          WidgetTester tester,
        ) async {
          final SemanticsHandle semantics = tester.ensureSemantics();
          if (hidden) {
            await hiddenPlayers.hide(name: 'Karim', photo: kPhoto);
          }
          await pumpDirect(tester, locale: Locale(lang));
          for (final Key key in <Key>[kReport, if (hidden) kShow else kHide]) {
            final Size size = tester.getSize(find.byKey(key));
            expect(
              size.width >= 48 && size.height >= 48,
              isTrue,
              reason: repro('$what: $key is $size, at least 48x48 wanted'),
            );
          }
          await expectLater(
            tester,
            meetsGuideline(androidTapTargetGuideline),
            reason: repro('$what: every tap target'),
          );
          expect(
            Directionality.of(tester.element(find.byKey(kName))),
            lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            reason: repro('$what: direction'),
          );
          semantics.dispose();
        });

        testWidgets('320x568 at text scale 2.0 does not overflow, $what', (
          WidgetTester tester,
        ) async {
          if (hidden) {
            await hiddenPlayers.hide(name: 'W' * 20, photo: kPhoto);
          }
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await pumpDirect(
            tester,
            name: 'W' * 20,
            locale: Locale(lang),
            opener: Opener(answer: false),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: repro('$what: overflow on opening'),
          );
          await tapKey(tester, kReport);
          await tester.ensureVisible(find.byKey(kLine));
          await tapKey(tester, hidden ? kShow : kHide);
          expect(
            tester.takeException(),
            isNull,
            reason: repro('$what: overflow with the failure line'),
          );
          expect(
            find.byKey(kSheet),
            findsNothing,
            reason: repro('$what: the last button is reachable'),
          );
        });
      }
    }
  });
}
