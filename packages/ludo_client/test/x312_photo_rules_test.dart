// X312, client half: the photo rules shown before the first upload
// (order 793).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/photo_controls.dart';
import 'package:ludo_client/src/profile_photo.dart';
import 'package:ludo_client/src/profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c721_fakes.dart';

const String kKey = 'KEY-x312-rules-0123456789abcdefghijklmnop';

const Key kSheet = Key('photo-rules-sheet');
const Key kAgree = Key('photo-rules-agree');
const Key kRead = Key('photo-rules-read');
const Key kLine = Key('photo-rules-line');
const Key kSource = Key('photo-source-sheet');
const Key kChange = Key('profile-photo-change');

const Map<String, List<String>> kWords = <String, List<String>>{
  'en': <String>[
    'Before your first photo',
    'Your friends and the players in your weekly league see your photo.',
    'No nudity, hate or violence, and no photo of someone else.',
    'We remove photos that break these rules.',
    'Read the rules',
    'I agree',
  ],
  'ar': <String>[
    'قبل أول صورة',
    'أصحابك ولاعبين دوريك الأسبوعي بيشوفوا صورتك.',
    'ممنوع العري والكراهية والعنف، وممنوع صورة حدا غيرك.',
    'منشيل أي صورة بتخالف هالقواعد.',
    'اقرا القواعد',
    'موافق',
  ],
};

const Map<String, String> kOpenFailed = <String, String>{
  'en': 'Could not open the rules page.',
  'ar': 'ما قدرنا نفتح صفحة القواعد.',
};

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/x312_photo_rules_test.dart '
    '(the failing test name is printed above; pass it to --plain-name)';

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

Widget app(Widget home, {Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

Future<bool?> agreed() async =>
    (await SharedPreferences.getInstance()).getBool('photo_rules_agreed');

/// Every answer [ensurePhotoRules] gave, in order.
final List<bool> answers = <bool>[];

Future<void> pumpDirect(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Opener? opener,
}) async {
  answers.clear();
  await tester.pumpWidget(
    app(
      Scaffold(
        key: const Key('x312-page'),
        body: Builder(
          builder: (BuildContext context) => TextButton(
            key: const Key('x312-open'),
            onPressed: () async {
              answers.add(
                await ensurePhotoRules(
                  context,
                  origin: kC721Origin,
                  openUrl: opener?.call,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
      locale: locale,
    ),
  );
  await tester.tap(find.byKey(const Key('x312-open')));
  await tester.pumpAndSettle();
}

/// The pictures the app asked for; the player always backs out.
List<PhotoSource> spyOnPicker() {
  final List<PhotoSource> asked = <PhotoSource>[];
  debugPhotoPickerOverride = (PhotoSource source) async {
    asked.add(source);
    return null;
  };
  return asked;
}

Future<C721Parts> pumpProfile(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
  Opener? opener,
}) async {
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
    jsonEncode(<String, Object?>{'friends': <Object?>[]}),
  );
  tester.view.physicalSize = const Size(800, 3200);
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
    ),
  );
  await tester.pumpAndSettle();
  return p;
}

Future<void> tapKey(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

/// The three ways to close a sheet without agreeing.
final Map<String, Future<void> Function(WidgetTester)> kCloses =
    <String, Future<void> Function(WidgetTester)>{
      'tap outside': (WidgetTester t) => t.tapAt(const Offset(10, 10)),
      'system back': (WidgetTester t) async {
        await t.binding.handlePopRoute();
      },
      'drag down': (WidgetTester t) =>
          t.fling(find.byKey(kSheet), const Offset(0, 600), 2000),
    };

String lineWords(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(kLine),
        matching: find.byType(Text),
        matchRoot: true,
      ),
    )
    .data!;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  tearDown(() {
    debugPhotoPickerOverride = null;
    devicePhotoStore = DevicePhotoStore();
  });

  group('ensurePhotoRules', () {
    test('the store key', () {
      expect(kPhotoRulesKey, 'photo_rules_agreed', reason: repro('key'));
    });

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('the words and the direction, $lang', (
        WidgetTester tester,
      ) async {
        await pumpDirect(tester, locale: Locale(lang));
        expect(
          find.byKey(kSheet),
          findsOneWidget,
          reason: repro('$lang: open'),
        );
        for (final String words in kWords[lang]!) {
          expect(
            find.descendant(of: find.byKey(kSheet), matching: find.text(words)),
            findsOneWidget,
            reason: repro('$lang: "$words" in the rules sheet'),
          );
        }
        expect(
          Directionality.of(tester.element(find.byKey(kAgree))),
          lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
          reason: repro('$lang: direction'),
        );
        expect(find.byKey(kLine), findsNothing, reason: repro('no line yet'));
        expect(answers, isEmpty, reason: repro('no answer while open'));
      });
    }

    testWidgets('agree stores, closes and answers true, once', (
      WidgetTester tester,
    ) async {
      await pumpDirect(tester);
      await tester.tap(find.byKey(kAgree));
      await tester.tap(find.byKey(kAgree), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(answers, <bool>[true], reason: repro('two quick taps on agree'));
      expect(await agreed(), isTrue, reason: repro('stored after agree'));
      expect(find.byKey(kSheet), findsNothing, reason: repro('closed'));
      expect(
        find.byKey(const Key('x312-page')),
        findsOneWidget,
        reason: repro('the second tap must not close the page under it'),
      );
    });

    testWidgets('agreed before: true at once, no sheet', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'photo_rules_agreed': true,
      });
      await pumpDirect(tester);
      expect(find.byKey(kSheet), findsNothing, reason: repro('agreed before'));
      expect(answers, <bool>[true], reason: repro('agreed before'));
    });

    testWidgets('a stored false still asks', (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'photo_rules_agreed': false,
      });
      await pumpDirect(tester);
      expect(find.byKey(kSheet), findsOneWidget, reason: repro('stored false'));
    });

    for (final MapEntry<String, Future<void> Function(WidgetTester)> close
        in kCloses.entries) {
      testWidgets('closed by ${close.key}: false, nothing stored', (
        WidgetTester tester,
      ) async {
        await pumpDirect(tester);
        await close.value(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(kSheet), findsNothing, reason: repro(close.key));
        expect(answers, <bool>[false], reason: repro(close.key));
        expect(await agreed(), isNull, reason: repro('${close.key}: store'));
      });
    }

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('Read opens the rules page, $lang, and does not agree', (
        WidgetTester tester,
      ) async {
        final Opener opener = Opener();
        await pumpDirect(tester, locale: Locale(lang), opener: opener);
        await tapKey(tester, kRead);
        expect(opener.opened, <Uri>[
          kC721Origin.resolve('/rules?lang=$lang'),
        ], reason: repro('$lang: Read'));
        expect(await agreed(), isNull, reason: repro('Read is not agreeing'));
        expect(
          answers.where((bool a) => a),
          isEmpty,
          reason: repro('Read must not answer true'),
        );
        expect(find.byKey(kLine), findsNothing, reason: repro('no failure'));
      });

      for (final (String scenario, Opener Function() make)
          in <(String, Opener Function())>[
            ('false', () => Opener(answer: false)),
            ('a throw', () => Opener(error: StateError('no browser'))),
          ]) {
        testWidgets('Read fails with $scenario: the line, $lang', (
          WidgetTester tester,
        ) async {
          await pumpDirect(tester, locale: Locale(lang), opener: make());
          await tapKey(tester, kRead);
          await tapKey(tester, kRead);
          tester.takeException();
          expect(
            find.byKey(kSheet),
            findsOneWidget,
            reason: repro('$scenario: the sheet stays'),
          );
          expect(
            find.descendant(
              of: find.byKey(kSheet),
              matching: find.byKey(kLine),
            ),
            findsOneWidget,
            reason: repro('$scenario: one line in the sheet after two tries'),
          );
          expect(
            lineWords(tester),
            kOpenFailed[lang],
            reason: repro('$scenario, $lang'),
          );
          expect(await agreed(), isNull, reason: repro('nothing stored'));
        });
      }
    }

    testWidgets('closed before the browser answers: no error', (
      WidgetTester tester,
    ) async {
      final Opener opener = Opener(gate: Completer<bool>());
      await pumpDirect(tester, opener: opener);
      await tapKey(tester, kRead);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      opener.gate!.complete(false);
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: repro('openUrl answered false after the sheet was closed'),
      );
      expect(answers, <bool>[false], reason: repro('closed, not agreed'));
    });

    for (final String lang in <String>['en', 'ar']) {
      testWidgets('targets of at least 48, $lang', (WidgetTester tester) async {
        final SemanticsHandle semantics = tester.ensureSemantics();
        await pumpDirect(tester, locale: Locale(lang));
        for (final Key key in <Key>[kAgree, kRead]) {
          final Size size = tester.getSize(find.byKey(key));
          expect(
            size.width >= 48 && size.height >= 48,
            isTrue,
            reason: repro('$lang: $key is $size, at least 48x48 wanted'),
          );
        }
        await expectLater(
          tester,
          meetsGuideline(androidTapTargetGuideline),
          reason: repro('$lang: every tap target'),
        );
        semantics.dispose();
      });

      testWidgets('320x568 at text scale 2.0 does not overflow, $lang', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpDirect(
          tester,
          locale: Locale(lang),
          opener: Opener(answer: false),
        );
        expect(
          tester.takeException(),
          isNull,
          reason: repro('$lang: overflow on opening'),
        );
        await tapKey(tester, kRead);
        await tester.ensureVisible(find.byKey(kLine));
        await tapKey(tester, kAgree);
        expect(
          tester.takeException(),
          isNull,
          reason: repro('$lang: overflow with the failure line'),
        );
        expect(answers, <bool>[true], reason: repro('$lang: agree reachable'));
      });
    }
  });

  group('the profile', () {
    testWidgets('rules first, the picker only after agreeing, once', (
      WidgetTester tester,
    ) async {
      final List<PhotoSource> asked = spyOnPicker();
      await pumpProfile(tester);
      await tapKey(tester, kChange);
      expect(find.byKey(kSheet), findsOneWidget, reason: repro('first change'));
      expect(find.byKey(kSource), findsNothing, reason: repro('before agree'));
      expect(asked, isEmpty, reason: repro('picker before agree'));

      await tapKey(tester, kAgree);
      expect(find.byKey(kSheet), findsNothing, reason: repro('after agree'));
      expect(find.byKey(kSource), findsOneWidget, reason: repro('after agree'));
      expect(asked, isEmpty, reason: repro('no source chosen yet'));
      await tapKey(tester, const Key('photo-source-gallery'));
      expect(asked, <PhotoSource>[
        PhotoSource.gallery,
      ], reason: repro('gallery chosen after agreeing'));

      await tapKey(tester, kChange);
      expect(find.byKey(kSheet), findsNothing, reason: repro('second change'));
      expect(find.byKey(kSource), findsOneWidget, reason: repro('second'));
    });

    for (final MapEntry<String, Future<void> Function(WidgetTester)> close
        in kCloses.entries) {
      testWidgets('rules closed by ${close.key}: nothing opens or is kept', (
        WidgetTester tester,
      ) async {
        final List<PhotoSource> asked = spyOnPicker();
        await pumpProfile(tester);
        await tapKey(tester, kChange);
        await close.value(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(kSheet), findsNothing, reason: repro(close.key));
        expect(find.byKey(kSource), findsNothing, reason: repro(close.key));
        expect(asked, isEmpty, reason: repro('${close.key}: picker'));
        expect(await agreed(), isNull, reason: repro('${close.key}: store'));
        await tapKey(tester, kChange);
        expect(
          find.byKey(kSheet),
          findsOneWidget,
          reason: repro('${close.key}: asked again next time'),
        );
      });
    }

    testWidgets('agreed on an earlier run: straight to the source sheet', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'photo_rules_agreed': true,
      });
      spyOnPicker();
      await pumpProfile(tester);
      await tapKey(tester, kChange);
      expect(find.byKey(kSheet), findsNothing, reason: repro('stored true'));
      expect(find.byKey(kSource), findsOneWidget, reason: repro('stored true'));
    });

    testWidgets('Read uses the profile openUrl and the server origin', (
      WidgetTester tester,
    ) async {
      final Opener opener = Opener();
      await pumpProfile(tester, locale: const Locale('ar'), opener: opener);
      await tapKey(tester, kChange);
      await tapKey(tester, kRead);
      expect(opener.opened, <Uri>[
        kC721Origin.resolve('/rules?lang=ar'),
      ], reason: repro('Read from the profile, ar'));
    });
  });

  testWidgets('a guest photo never shows the rules', (
    WidgetTester tester,
  ) async {
    final Directory dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('x312'),
    ))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final List<PhotoSource> asked = <PhotoSource>[];
    debugPhotoPickerOverride = (PhotoSource source) async {
      asked.add(source);
      return null as Uint8List?;
    };
    await tester.pumpWidget(
      app(
        Scaffold(
          body: DevicePhotoRow(
            name: 'Layla',
            store: DevicePhotoStore(directory: () async => dir),
          ),
        ),
      ),
    );
    await tapKey(tester, const Key('device-photo-choose'));
    expect(find.byKey(kSheet), findsNothing, reason: repro('guest'));
    expect(find.byKey(kSource), findsOneWidget, reason: repro('guest'));
    await tapKey(tester, const Key('photo-source-camera'));
    expect(asked, <PhotoSource>[PhotoSource.camera], reason: repro('guest'));
    expect(await agreed(), isNull, reason: repro('a guest stores no answer'));
  });
}
