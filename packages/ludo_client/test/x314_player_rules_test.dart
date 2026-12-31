// X314, client half: the rules are accepted once before the first typed name
// or message (order 802). Written from the order and docs/PROTOCOL.md section
// 59. Home is a real HomeScreen over the c701 rig, the chat sheet is a real
// GameScreen over the c485 end card harness, both on FakeTransport.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/player_rules.dart';
import 'package:ludo_client/src/quick_chat.dart' show kQuickChatIds;
import 'package:ludo_client/src/typed_chat.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Already resolved as part of shared_preferences; the only way to make a
// preference read or write fail on demand.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/types.dart';

import 'support/c468_harness.dart' show turnFrame;
import 'support/c701_harness.dart';
import 'support/c749_harness.dart';
import 'support/end_card_chat_harness.dart';
import 'support/home_flow.dart';
import 'support/roll_tray_harness.dart';

const String kKey = 'player_rules_agreed';
const String _storeKey = 'flutter.$kKey';
const String _nameKey = 'session.lastName';

const Key kNote = Key('player-rules-note');
const Key kRead = Key('player-rules-read');
const Key kLine = Key('player-rules-line');
const Key kBlock = Key('typed-chat-rules');
const Key kAgree = Key('typed-chat-agree');
const Key kField = Key('typed-chat-field');
const Key kSend = Key('typed-chat-send');

const Map<String, String> kRulesLine = <String, String>{
  'en':
      'Other players see your name and what you type. No insults, hate, '
      'threats or sexual talk.',
  'ar':
      'اللاعبين التانيين بيشوفوا اسمك واللي بتكتبه. ممنوع الإهانات والكراهية '
      'والتهديد والكلام الجنسي.',
};
const Map<String, String> kReadWords = <String, String>{
  'en': 'Read the rules',
  'ar': 'اقرا القواعد',
};
const Map<String, String> kAgreeWords = <String, String>{
  'en': 'I agree',
  'ar': 'موافق',
};
const Map<String, String> kOpenFailed = <String, String>{
  'en': 'Could not open the rules page.',
  'ar': 'ما قدرنا نفتح صفحة القواعد.',
};
const Map<String, String> kAgreeSave = <String, String>{
  'en': 'Agree and save',
  'ar': 'وافق واحفظ',
};
const Map<String, String> kAgreePlay = <String, String>{
  'en': 'Agree and play',
  'ar': 'وافق والعب',
};
const Map<String, String> kOldSave = <String, String>{
  'en': 'Save',
  'ar': 'احفظ',
};
const Map<String, String> kOldPlay = <String, String>{
  'en': 'Save and play',
  'ar': 'احفظ والعب',
};

const List<String> kLangs = <String>['en', 'ar'];
const Size kPhone = Size(360, 640);
const double kKeyboard = 300;

String repro(String scenario) =>
    '$scenario. Reproduce: flutter test test/x314_player_rules_test.dart '
    '(the failing test name is printed above; pass it to --plain-name)';

/// A preference store that can be made to fail, hang or refuse.
class RulesStore extends InMemorySharedPreferencesStore {
  RulesStore([Map<String, Object> data = const <String, Object>{}])
    : super.withData(<String, Object>{
        for (final MapEntry<String, Object> e in data.entries)
          'flutter.${e.key}': e.value,
      });

  bool failRead = false;
  Completer<void>? readGate;

  /// What a write of the rules answer does: null stores it, 'refuse' answers
  /// false, 'throw' throws, 'hang' never answers.
  String? write;
  int ruleWrites = 0;

  Future<void> _beforeRead() async {
    if (readGate != null) await readGate!.future;
    if (failRead) throw StateError('x314: preference read refused');
  }

  @override
  Future<Map<String, Object>> getAll() async {
    await _beforeRead();
    return super.getAll();
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    await _beforeRead();
    return super.getAllWithParameters(parameters);
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (key == _storeKey) {
      ruleWrites += 1;
      switch (write) {
        case 'refuse':
          return Future<bool>.value(false);
        case 'throw':
          return Future<bool>.error(StateError('x314: write refused'));
        case 'hang':
          return Completer<bool>().future;
      }
    }
    return super.setValue(valueType, key, value);
  }

  /// What is on the disk for [key], read past every failure switch.
  Future<Object?> disk(String key) async =>
      (await super.getAll())['flutter.$key'];
}

/// Puts [store] behind SharedPreferences and drops the cached instance.
RulesStore install(RulesStore store) {
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance = store;
  return store;
}

/// The app is closed and opened again.
void restart() {
  debugResetPlayerRules();
  SharedPreferences.resetStatic();
}

Future<Object?> stored([String key = kKey]) async =>
    (await SharedPreferences.getInstance()).get(key);

/// Runs [body] and hands back what it reported through FlutterError.
Future<List<Object>> errorsDuring(Future<void> Function() body) async {
  final List<Object> errors = <Object>[];
  final FlutterExceptionHandler? before = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails d) => errors.add(d.exception);
  try {
    await body();
  } finally {
    FlutterError.onError = before;
  }
  return errors;
}

/// The urls handed to the system, which answers [answer].
List<String> listenLaunches(WidgetTester tester, {bool answer = true}) {
  final List<String> urls = <String>[];
  const MethodChannel channel = MethodChannel(
    'plugins.flutter.io/url_launcher',
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    MethodCall call,
  ) async {
    final Object? args = call.arguments;
    if (call.method == 'launch' && args is Map) urls.add('${args['url']}');
    return answer;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
  return urls;
}

Future<void> settle(WidgetTester tester) async {
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> press(WidgetTester tester, Key key) async {
  expect(find.byKey(key), findsOneWidget, reason: repro('$key to press'));
  await tester.ensureVisible(find.byKey(key));
  await tester.pump();
  await tester.tap(find.byKey(key));
  await tester.pump();
  await settle(tester);
}

Finder inKey(Key key, Finder what) =>
    find.descendant(of: find.byKey(key), matching: what);

// ---- home ----------------------------------------------------------------

C701Rig rigFor(
  WidgetTester tester,
  String lang, {
  double scale = 1.0,
  Size size = kPhone,
}) => C701Rig(
  tester,
  C701Variant(Locale(lang), size, scale: scale),
  file: 'x314_player_rules_test.dart',
  row: 'see the test name above',
);

Future<void> openFromChip(C701Rig r) => openNameDialog(r.tester);

Future<void> openFromPlay(C701Rig r) async {
  await r.tap(find.byKey(homeRandomButtonKey), what: 'home-random-button');
  await pumpUntilAtRest(
    r.tester,
    find.byKey(homeNameFieldKey),
    what: 'the name dialog after Random game. ${r.repro}',
  );
}

Future<void> type(C701Rig r, String name) async {
  await r.tester.enterText(find.byKey(homeNameFieldKey), name);
  await r.tester.pump();
}

Future<void> dialogGone(C701Rig r, String what) async {
  await pumpUntilGone(
    r.tester,
    find.byKey(homeNameDialogKey),
    what: '$what. ${r.repro}',
  );
}

/// The dialog as section 59 item 2 words it, [asked] or as it was.
void expectDialog(
  String lang,
  String button, {
  required bool asked,
  required String when,
}) {
  expect(
    find.byKey(homeNameDialogKey),
    findsOneWidget,
    reason: repro('$when, $lang: expected the name dialog'),
  );
  expect(
    inKey(homeNameSaveKey, find.text(button)),
    findsOneWidget,
    reason: repro('$when, $lang: expected the button to read "$button"'),
  );
  expect(
    inKey(homeNameDialogKey, find.byKey(kNote)),
    asked ? findsOneWidget : findsNothing,
    reason: repro('$when, $lang: rules note in the dialog, expected $asked'),
  );
  for (final String words in <String>[kRulesLine[lang]!, kReadWords[lang]!]) {
    expect(
      inKey(homeNameDialogKey, find.text(words)),
      asked ? findsOneWidget : findsNothing,
      reason: repro('$when, $lang: "$words" in the dialog, expected $asked'),
    );
  }
}

// ---- chat ----------------------------------------------------------------

Future<EndGame> openGame(
  WidgetTester tester,
  String name, {
  String lang = 'en',
  double scale = 1.0,
}) => openPlaying(
  tester,
  name,
  locale: Locale(lang),
  textScale: scale,
  size: kPhone,
);

Future<void> openSheet(EndGame g) async {
  g.s.steps.add('open sheet');
  await g.tester.tap(find.byKey(kChatButtonKey));
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 500));
  expect(find.byKey(kSheetKey), findsOneWidget, reason: g.why('sheet opens'));
}

Future<void> closeSheet(EndGame g) async {
  g.s.steps.add('close sheet by the barrier');
  await g.tester.tapAt(const Offset(180, 4));
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 500));
  expect(find.byKey(kSheetKey), findsNothing, reason: g.why('sheet closes'));
}

Future<void> tapInSheet(EndGame g, Key key) async {
  expect(find.byKey(key), findsOneWidget, reason: g.why('$key to press'));
  g.s.steps.add('tap $key');
  await g.tester.ensureVisible(find.byKey(key));
  await g.tester.pump();
  await g.tester.tap(find.byKey(key));
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 500));
}

final Finder kCounter = find.descendant(
  of: find.byKey(kSheetKey),
  matching: find.byWidgetPredicate(
    (Widget w) =>
        w is RichText &&
        RegExp(r'^\s*\d+\s*/\s*80\s*$').hasMatch(w.text.toPlainText()),
  ),
);

Finder editable() => inKey(kField, find.byType(EditableText));

void expectAsked(EndGame g, String when) {
  expect(
    inKey(kSheetKey, find.byKey(kBlock)),
    findsOneWidget,
    reason: g.why('$when: typed-chat-rules in the sheet'),
  );
  expect(
    inKey(kBlock, find.byKey(kNote)),
    findsOneWidget,
    reason: g.why('$when: the note inside the block'),
  );
  expect(
    inKey(kBlock, find.byKey(kAgree)),
    findsOneWidget,
    reason: g.why('$when: I agree inside the block'),
  );
  expect(find.byKey(kField), findsNothing, reason: g.why('$when: no field'));
  expect(find.byKey(kSend), findsNothing, reason: g.why('$when: no send'));
  expect(kCounter, findsNothing, reason: g.why('$when: no counter'));
}

void expectNotAsked(EndGame g, String when) {
  for (final Key key in <Key>[kBlock, kAgree, kNote]) {
    expect(find.byKey(key), findsNothing, reason: g.why('$when: no $key'));
  }
  expect(find.byKey(kField), findsOneWidget, reason: g.why('$when: field'));
  expect(find.byKey(kSend), findsOneWidget, reason: g.why('$when: send'));
}

/// Types [text], sends it and returns the say frames that went out.
Future<List<Map<String, Object?>>> say(EndGame g, String text) async {
  final int from = g.sentCount;
  g.s.steps.add('say "$text"');
  await g.tester.enterText(editable(), text);
  await g.tester.pump();
  await g.tester.ensureVisible(find.byKey(kSend));
  await g.tester.tap(find.byKey(kSend));
  await g.tester.pump();
  await g.tester.pump();
  return saysSince(g.drive.transport, from);
}

Future<void> expectSayGoesOut(EndGame g, String text) async {
  final List<Map<String, Object?>> says = await say(g, text);
  expect(says, hasLength(1), reason: g.why('one say for "$text", got $says'));
  expect(
    (says.single['d']! as Map<String, Object?>)['text'],
    text,
    reason: g.why('the say carries the typed words, got ${says.single}'),
  );
}

Future<void> withGame(EndGame g, Future<void> Function() body) async {
  try {
    await body();
  } finally {
    await g.done();
  }
}

// ---- the note alone ------------------------------------------------------

Widget app(Widget child, String lang, {FeedbackService? scope}) {
  Widget home = Scaffold(body: SingleChildScrollView(child: child));
  if (scope != null) {
    home = FeedbackScope(
      settings: FeedbackSettings.forTest(),
      service: scope,
      child: home,
    );
  }
  return MaterialApp(
    locale: Locale(lang),
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  );
}

final Uri kOrigin = Uri.parse('https://x314.invalid:8443');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAppFonts);
  setUp(() {
    debugResetPlayerRules();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('the answer', () {
    test('the store key', () {
      expect(kPlayerRulesKey, kKey, reason: repro('key'));
    });

    for (final (String what, Map<String, Object> prefs, bool want)
        in <(String, Map<String, Object>, bool)>[
          ('nothing stored', <String, Object>{}, false),
          ('stored false', <String, Object>{kKey: false}, false),
          ('stored true', <String, Object>{kKey: true}, true),
          (
            'only the photo rules agreed',
            <String, Object>{'photo_rules_agreed': true},
            false,
          ),
        ]) {
      test('$what reads $want', () async {
        SharedPreferences.setMockInitialValues(prefs);
        expect(await playerRulesAgreed(), want, reason: repro(what));
      });
    }

    test('agreeing stores the answer and not the photo answer', () async {
      await agreePlayerRules();
      expect(await stored(), isTrue, reason: repro('stored after agree'));
      expect(
        await stored('photo_rules_agreed'),
        isNull,
        reason: repro('the photo answer stays its own'),
      );
      restart();
      expect(await playerRulesAgreed(), isTrue, reason: repro('next run'));
    });

    test('after a good write the store is the only memory', () async {
      await agreePlayerRules();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      expect(
        await playerRulesAgreed(),
        isFalse,
        reason: repro('the in-memory answer is for a failed write only'),
      );
    });

    test('a read that fails is not accepted and is reported', () async {
      install(RulesStore(<String, Object>{kKey: true})).failRead = true;
      bool? answer;
      final List<Object> errors = await errorsDuring(() async {
        answer = await playerRulesAgreed();
      });
      expect(answer, isFalse, reason: repro('read failure'));
      expect(errors, isNotEmpty, reason: repro('read failure reported'));
    });

    for (final String how in <String>['refuse', 'throw']) {
      test('a write that does $how: held this run, asked next run', () async {
        final RulesStore store = install(RulesStore())..write = how;
        final List<Object> errors = await errorsDuring(agreePlayerRules);
        expect(errors, isNotEmpty, reason: repro('$how: reported'));
        expect(await playerRulesAgreed(), isTrue, reason: repro('$how: run'));
        expect(await store.disk(kKey), isNull, reason: repro('$how: disk'));
        restart();
        expect(
          await playerRulesAgreed(),
          isFalse,
          reason: repro('$how: asked again after a restart'),
        );
      });
    }
  });

  group('the name dialog', () {
    for (final String lang in kLangs) {
      for (final bool fromPlay in <bool>[false, true]) {
        final String from = fromPlay ? 'a play button' : 'the chip';
        final String button = (fromPlay ? kAgreePlay : kAgreeSave)[lang]!;
        final String old = (fromPlay ? kOldPlay : kOldSave)[lang]!;

        testWidgets('from $from, $lang: one tap saves and accepts', (
          WidgetTester tester,
        ) async {
          final C701Rig r = rigFor(tester, lang);
          await runRow(r, () async {
            await r.mount();
            await (fromPlay ? openFromPlay(r) : openFromChip(r));
            expectDialog(lang, button, asked: true, when: 'first open');
            expect(
              tester.getCenter(find.byKey(kNote)).dy,
              greaterThan(tester.getCenter(find.byKey(homeNameFieldKey)).dy),
              reason: repro('$lang: the note sits under the field'),
            );
            expect(
              Directionality.of(tester.element(find.byKey(kNote))),
              lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
              reason: repro('$lang: direction'),
            );
            expect(await stored(), isNull, reason: repro('open is not agree'));
            await type(r, 'Karim');
            await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
            await dialogGone(r, 'one tap on "$button" closes the dialog');
            expect(await stored(), isTrue, reason: repro('$from: accepted'));
            expect(
              await stored(_nameKey),
              'Karim',
              reason: repro('$from: name stored'),
            );
            if (fromPlay) {
              await r.waitUntil(
                () => r.sent('find_game').isNotEmpty,
                'find_game after "$button" with no further tap',
              );
              expect(r.taps, 2, reason: repro('no extra tap, took ${r.taps}'));
            } else {
              await openFromChip(r);
              expectDialog(lang, old, asked: false, when: 'second open');
            }
          });
        });

        testWidgets('from $from, $lang: an empty name accepts nothing', (
          WidgetTester tester,
        ) async {
          final C701Rig r = rigFor(tester, lang);
          await runRow(r, () async {
            await r.mount();
            await (fromPlay ? openFromPlay(r) : openFromChip(r));
            for (final String name in <String>['', '    ']) {
              await type(r, name);
              await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
              await tester.testTextInput.receiveAction(TextInputAction.done);
              await settle(tester);
              expectDialog(lang, button, asked: true, when: 'refused "$name"');
              expect(
                find.byKey(homeNameRequiredKey),
                findsOneWidget,
                reason: repro('"$name" is refused as before'),
              );
              expect(await stored(), isNull, reason: repro('"$name": answer'));
              expect(await stored(_nameKey), isNull, reason: repro('name'));
            }
            expect(r.transports, isEmpty, reason: repro('nothing sent'));
          });
        });

        for (final String how in <String>['cancel', 'back', 'tap outside']) {
          testWidgets('from $from, $lang: $how accepts nothing', (
            WidgetTester tester,
          ) async {
            final C701Rig r = rigFor(tester, lang);
            await runRow(r, () async {
              await r.mount();
              await (fromPlay ? openFromPlay(r) : openFromChip(r));
              await type(r, 'Karim');
              switch (how) {
                case 'cancel':
                  await r.tap(find.byKey(homeNameCancelKey), what: 'cancel');
                case 'back':
                  await tester.binding.handlePopRoute();
                case 'tap outside':
                  await tester.tapAt(const Offset(4, 4));
              }
              await dialogGone(r, how);
              await settle(tester);
              expect(await stored(), isNull, reason: repro('$how: answer'));
              expect(await stored(_nameKey), isNull, reason: repro(how));
              expect(r.transports, isEmpty, reason: repro('$how: sent'));
              await (fromPlay ? openFromPlay(r) : openFromChip(r));
              expectDialog(lang, button, asked: true, when: 'after $how');
            });
          });
        }

        testWidgets('from $from, $lang: accepted before, the old dialog', (
          WidgetTester tester,
        ) async {
          final C701Rig r = rigFor(tester, lang);
          await runRow(r, () async {
            await r.mount(prefs: <String, Object>{kKey: true});
            await (fromPlay ? openFromPlay(r) : openFromChip(r));
            expectDialog(lang, old, asked: false, when: 'accepted before');
          });
        });
      }

      testWidgets('a stored name is not asked on a play button, $lang', (
        WidgetTester tester,
      ) async {
        final C701Rig r = rigFor(tester, lang);
        await runRow(r, () async {
          await r.mount(prefs: <String, Object>{_nameKey: 'Nour'});
          await settle(tester);
          expect(find.byKey(kNote), findsNothing, reason: repro('home'));
          await r.enterQueue();
          expect(
            find.byKey(homeNameDialogKey),
            findsNothing,
            reason: repro('$lang: a named player starts at once'),
          );
          expect(find.byKey(kNote), findsNothing, reason: repro('queue'));
          expect(r.sent('find_game'), hasLength(1), reason: repro('one join'));
          expect(await stored(), isNull, reason: repro('nothing accepted'));
        });
      });

      testWidgets('a stored name is not asked on a link join, $lang', (
        WidgetTester tester,
      ) async {
        final C701Rig r = rigFor(tester, lang);
        final StreamController<Uri> links = StreamController<Uri>.broadcast();
        addTearDown(links.close);
        await runRow(r, () async {
          await r.mount(
            prefs: <String, Object>{_nameKey: 'Nour'},
            linkStream: () => links.stream,
          );
          links.add(Uri.parse('https://ludo.provefair.app/r/t5k2q9a-x7m3pd'));
          await r.waitUntil(
            () => r.sent('join_room').isNotEmpty,
            'a join_room for the link with no dialog',
          );
          expect(
            find.byKey(homeNameDialogKey),
            findsNothing,
            reason: repro(''),
          );
          expect(find.byKey(kNote), findsNothing, reason: repro('$lang link'));
          expect(await stored(), isNull, reason: repro('nothing accepted'));
        });
      });
    }

    testWidgets('a link with no name asks in the dialog and accepts on save', (
      WidgetTester tester,
    ) async {
      final C701Rig r = rigFor(tester, 'en');
      final StreamController<Uri> links = StreamController<Uri>.broadcast();
      addTearDown(links.close);
      await runRow(r, () async {
        await r.mount(linkStream: () => links.stream);
        links.add(Uri.parse('https://ludo.provefair.app/r/t5k2q9a-x7m3pd'));
        await pumpUntilAtRest(
          tester,
          find.byKey(homeNameFieldKey),
          what: 'the name dialog for a link. ${r.repro}',
        );
        expect(find.byKey(kNote), findsOneWidget, reason: repro('link dialog'));
        expect(r.sent('join_room'), isEmpty, reason: repro('before a name'));
        await submitName(tester, 'Karim');
        await r.waitUntil(
          () => r.sent('join_room').isNotEmpty,
          'the join after the keyboard save',
        );
        expect(await stored(), isTrue, reason: repro('keyboard save accepts'));
      });
    });

    testWidgets('two taps on save: one answer, one join, home stays', (
      WidgetTester tester,
    ) async {
      final C701Rig r = rigFor(tester, 'en');
      await runRow(r, () async {
        await r.mount();
        await openFromPlay(r);
        await type(r, 'Karim');
        await tester.tap(find.byKey(homeNameSaveKey));
        await tester.tap(find.byKey(homeNameSaveKey), warnIfMissed: false);
        await settle(tester);
        await r.waitUntil(() => r.sent('find_game').isNotEmpty, 'find_game');
        expect(r.sent('find_game'), hasLength(1), reason: repro('two taps'));
        expect(find.byKey(homeRandomButtonKey), findsOneWidget, reason: '');
        expect(await stored(), isTrue, reason: repro('two taps'));
      });
    });

    testWidgets('a slow read: no dialog until it lands, then exactly one', (
      WidgetTester tester,
    ) async {
      final C701Rig r = rigFor(tester, 'en');
      await runRow(r, () async {
        await r.mount();
        final RulesStore store = install(RulesStore())
          ..readGate = Completer<void>();
        await tester.tap(find.byKey(homeNameChipKey));
        await tester.pump();
        await tester.tap(find.byKey(homeNameChipKey), warnIfMissed: false);
        await settle(tester);
        expect(
          find.byKey(homeNameDialogKey),
          findsNothing,
          reason: repro('the answer is read before the dialog is shown'),
        );
        store.readGate!.complete();
        await settle(tester);
        expect(
          find.byKey(homeNameDialogKey),
          findsOneWidget,
          reason: repro('two chip taps during the read, one dialog'),
        );
        await r.tap(find.byKey(homeNameCancelKey), what: 'cancel');
        await dialogGone(r, 'no second dialog under the first');
        await settle(tester);
        expect(find.byKey(homeNameDialogKey), findsNothing, reason: repro(''));
      });
    });

    testWidgets('a failed read asks, and the chip still works afterwards', (
      WidgetTester tester,
    ) async {
      final C701Rig r = rigFor(tester, 'en');
      await runRow(r, () async {
        await r.mount(prefs: <String, Object>{kKey: true});
        final RulesStore store = install(
          RulesStore(<String, Object>{kKey: true}),
        )..failRead = true;
        final List<Object> errors = await errorsDuring(() async {
          await openFromChip(r);
          expectDialog('en', 'Agree and save', asked: true, when: 'read fail');
          await r.tap(find.byKey(homeNameCancelKey), what: 'cancel');
          await dialogGone(r, 'cancel');
        });
        expect(errors, isNotEmpty, reason: repro('read failure reported'));
        store.failRead = false;
        restart();
        await openFromChip(r);
        expectDialog('en', 'Save', asked: false, when: 'read works again');
      });
    });

    testWidgets('the dialog does not wait for the write', (
      WidgetTester tester,
    ) async {
      final C701Rig r = rigFor(tester, 'en');
      await runRow(r, () async {
        await r.mount();
        final RulesStore store = install(RulesStore())..write = 'hang';
        await openFromPlay(r);
        await type(r, 'Karim');
        await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
        await dialogGone(r, 'the write never answers');
        await r.waitUntil(() => r.sent('find_game').isNotEmpty, 'find_game');
        expect(store.ruleWrites, 1, reason: repro('one write was started'));
      });
    });

    for (final String how in <String>['refuse', 'throw']) {
      testWidgets('write does $how: play goes on, asked after a restart', (
        WidgetTester tester,
      ) async {
        final C701Rig r = rigFor(tester, 'en');
        await runRow(r, () async {
          await r.mount();
          install(RulesStore()).write = how;
          final List<Object> errors = await errorsDuring(() async {
            await openFromChip(r);
            await type(r, 'Karim');
            await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
            await dialogGone(r, '$how: save goes on');
            await settle(tester);
          });
          expect(errors, isNotEmpty, reason: repro('$how: reported'));
          expect(await stored(_nameKey), 'Karim', reason: repro('$how: name'));
          await openFromChip(r);
          expectDialog('en', 'Save', asked: false, when: '$how, same run');
          await r.tap(find.byKey(homeNameCancelKey), what: 'cancel');
          await dialogGone(r, 'cancel');
          restart();
          await openFromChip(r);
          expectDialog('en', 'Agree and save', asked: true, when: 'restart');
        });
      });
    }
  });

  group('the chat sheet', () {
    for (final String lang in kLangs) {
      testWidgets('not accepted, $lang: the block, quick messages still send', (
        WidgetTester tester,
      ) async {
        final EndGame g = await openGame(tester, 'asked $lang', lang: lang);
        await withGame(g, () async {
          await openSheet(g);
          expectAsked(g, 'first open');
          for (final String words in <String>[
            kRulesLine[lang]!,
            kReadWords[lang]!,
            kAgreeWords[lang]!,
          ]) {
            expect(
              inKey(kBlock, find.text(words)),
              findsOneWidget,
              reason: g.why('"$words" in the block'),
            );
          }
          final int from = g.sentCount;
          await tapInSheet(g, sheetChipKey(kQuickChatIds.first));
          expect(
            g.emotesSent(from),
            hasLength(1),
            reason: g.why('a quick message goes out without accepting'),
          );
          expect(saysSince(g.drive.transport, 0), isEmpty, reason: g.why(''));
          expect(await stored(), isNull, reason: g.why('nothing accepted'));
        });
      });

      testWidgets('I agree, $lang: the field, focused, and the say goes out', (
        WidgetTester tester,
      ) async {
        final EndGame g = await openGame(tester, 'agree $lang', lang: lang);
        await withGame(g, () async {
          await openSheet(g);
          await tapInSheet(g, kAgree);
          expect(find.byKey(kSheetKey), findsOneWidget, reason: g.why('stays'));
          expectNotAsked(g, 'after I agree');
          expect(
            tester.widget<EditableText>(editable()).focusNode.hasFocus,
            isTrue,
            reason: g.why('the field is focused after I agree'),
          );
          expect(await stored(), isTrue, reason: g.why('stored'));
          await expectSayGoesOut(g, 'hello');
        });
      });

      testWidgets('accepted before, $lang: no block', (
        WidgetTester tester,
      ) async {
        SharedPreferences.setMockInitialValues(<String, Object>{kKey: true});
        final EndGame g = await openGame(tester, 'stored $lang', lang: lang);
        await withGame(g, () async {
          await openSheet(g);
          expectNotAsked(g, 'accepted before');
          await expectSayGoesOut(g, 'hello');
        });
      });
    }

    testWidgets('my turn closes the sheet and the block: nothing accepted', (
      WidgetTester tester,
    ) async {
      final EndGame g = await openGame(tester, 'turn closes');
      await withGame(g, () async {
        await openSheet(g);
        expectAsked(g, 'before my turn');
        await g.s.push('turn', turnFrame(g.me));
        await g.s.pump(const Duration(milliseconds: 600));
        for (final Key key in <Key>[kSheetKey, kBlock, kNote, kAgree]) {
          expect(
            find.byKey(key),
            findsNothing,
            reason: g.why('$key must not be left over the board on my turn'),
          );
        }
        expect(await stored(), isNull, reason: g.why('nothing accepted'));
        await openSheet(g);
        expectAsked(g, 'reopened on my turn');
      });
    });

    testWidgets('closed by the barrier: nothing accepted, asked again', (
      WidgetTester tester,
    ) async {
      final EndGame g = await openGame(tester, 'barrier');
      await withGame(g, () async {
        await openSheet(g);
        await closeSheet(g);
        expect(await stored(), isNull, reason: g.why('nothing accepted'));
        await openSheet(g);
        expectAsked(g, 'reopened');
      });
    });

    testWidgets('a slow read: field locked, no refusal worded, then asked', (
      WidgetTester tester,
    ) async {
      final EndGame g = await openGame(tester, 'slow read');
      await withGame(g, () async {
        final RulesStore store = install(RulesStore())
          ..readGate = Completer<void>();
        await openSheet(g);
        expect(
          find.byKey(kField),
          findsOneWidget,
          reason: g.why('field shown'),
        );
        final TextField field = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(kField),
            matching: find.byType(TextField),
            matchRoot: true,
          ),
        );
        expect(
          field.enabled == false || field.readOnly,
          isTrue,
          reason: g.why(
            'locked while unknown: enabled=${field.enabled} '
            'readOnly=${field.readOnly}',
          ),
        );
        for (final String id in <String>[
          'rules',
          'off',
          'muted',
          'warned',
          'unavailable',
          'not-sent',
          'muted-now',
        ]) {
          expect(
            find.byKey(Key('typed-chat-$id')),
            findsNothing,
            reason: g.why('typed-chat-$id before the answer is known'),
          );
        }
        store.readGate!.complete();
        await g.s.pump(const Duration(milliseconds: 500));
        expectAsked(g, 'once the answer is known');
      });
    });

    testWidgets('sheet closed before the read lands: no error', (
      WidgetTester tester,
    ) async {
      final EndGame g = await openGame(tester, 'closed while reading');
      await withGame(g, () async {
        final RulesStore store = install(RulesStore())
          ..readGate = Completer<void>();
        await openSheet(g);
        await closeSheet(g);
        store.readGate!.complete();
        await g.s.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull, reason: g.why('late read'));
      });
    });

    testWidgets('a failed read asks', (WidgetTester tester) async {
      final EndGame g = await openGame(tester, 'read fails');
      await withGame(g, () async {
        install(RulesStore(<String, Object>{kKey: true})).failRead = true;
        final List<Object> errors = await errorsDuring(() async {
          await openSheet(g);
          expectAsked(g, 'read failed');
        });
        expect(errors, isNotEmpty, reason: g.why('read failure reported'));
      });
    });

    for (final String how in <String>['refuse', 'throw']) {
      testWidgets('write does $how: chat goes on, asked after a restart', (
        WidgetTester tester,
      ) async {
        final EndGame g = await openGame(tester, 'write $how');
        await withGame(g, () async {
          final RulesStore store = install(RulesStore())..write = how;
          final List<Object> errors = await errorsDuring(() async {
            await openSheet(g);
            await tapInSheet(g, kAgree);
          });
          expect(errors, isNotEmpty, reason: g.why('$how: reported'));
          expectNotAsked(g, '$how: after I agree');
          await closeSheet(g);
          await openSheet(g);
          expectNotAsked(g, '$how: same run');
          await expectSayGoesOut(g, 'hello');
          await closeSheet(g);
          expect(await store.disk(kKey), isNull, reason: g.why('disk'));
          restart();
          await openSheet(g);
          expectAsked(g, '$how: after a restart');
        });
      });
    }

    for (final (String state, String code) in <(String, String)>[
      ('off', 'CHAT_MUTED'),
      ('muted', 'CHAT_BLOCKED'),
    ]) {
      testWidgets('typing $state and not accepted: that line only', (
        WidgetTester tester,
      ) async {
        SharedPreferences.setMockInitialValues(<String, Object>{kKey: true});
        final EndGame g = await openGame(tester, 'typing $state');
        await withGame(g, () async {
          await openSheet(g);
          final List<Map<String, Object?>> says = await say(g, 'zzqx');
          expect(says, hasLength(1), reason: g.why('say sent'));
          await pushRaw(
            tester,
            g.drive,
            errorWith(
              re: says.single['id']! as String,
              code: code,
              extra: <String, Object?>{
                'state': state,
                'until': state == 'off'
                    ? null
                    : clock
                          .now()
                          .add(const Duration(minutes: 10))
                          .millisecondsSinceEpoch,
              },
            ),
          );
          await g.s.pump(const Duration(milliseconds: 500));
          if (find.byKey(kSheetKey).evaluate().isNotEmpty) {
            await closeSheet(g);
          }
          SharedPreferences.setMockInitialValues(<String, Object>{});
          debugResetPlayerRules();
          await openSheet(g);
          expect(
            find.byKey(Key('typed-chat-$state')),
            findsOneWidget,
            reason: g.why('the $state line as before'),
          );
          for (final Key key in <Key>[kBlock, kAgree, kNote]) {
            expect(
              find.byKey(key),
              findsNothing,
              reason: g.why('typing $state: no $key'),
            );
          }
        });
      });
    }
  });

  group('one answer for both', () {
    for (final String? how in <String?>[null, 'refuse']) {
      final String label = how == null ? 'stored' : 'not stored';

      testWidgets('accepted in the dialog covers the chat, $label', (
        WidgetTester tester,
      ) async {
        final C701Rig r = rigFor(tester, 'en');
        await errorsDuring(() async {
          await runRow(r, () async {
            await r.mount();
            install(RulesStore()).write = how;
            await openFromChip(r);
            await type(r, 'Karim');
            await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
            await dialogGone(r, 'save');
          });
          final EndGame g = await openGame(tester, 'dialog then chat $label');
          await withGame(g, () async {
            await openSheet(g);
            expectNotAsked(g, 'accepted in the name dialog');
          });
        });
      });

      testWidgets('accepted in the chat covers the dialog, $label', (
        WidgetTester tester,
      ) async {
        await errorsDuring(() async {
          install(RulesStore()).write = how;
          final EndGame g = await openGame(tester, 'chat then dialog $label');
          await withGame(g, () async {
            await openSheet(g);
            await tapInSheet(g, kAgree);
            await closeSheet(g);
          });
          final C701Rig r = rigFor(tester, 'en');
          await runRow(r, () async {
            await r.mount(keepPrefs: true);
            await openFromChip(r);
            expectDialog('en', 'Save', asked: false, when: 'after the chat');
          });
        });
      });
    }
  });

  group('Read the rules', () {
    for (final String lang in kLangs) {
      testWidgets('the note opens <origin>/rules, $lang', (
        WidgetTester tester,
      ) async {
        final List<Uri> opened = <Uri>[];
        final RecordingFeedback cues = RecordingFeedback();
        await tester.pumpWidget(
          app(
            PlayerRulesNote(
              origin: kOrigin,
              openUrl: (Uri url) async {
                opened.add(url);
                return true;
              },
              feedback: cues,
            ),
            lang,
          ),
        );
        await press(tester, kRead);
        expect(opened, <Uri>[
          Uri.parse('https://x314.invalid:8443/rules?lang=$lang'),
        ], reason: repro('$lang: url'));
        expect(cues.recorded, <FeedbackCue>[
          FeedbackCue.tap,
        ], reason: repro('$lang: cues on success'));
        expect(find.byKey(kLine), findsNothing, reason: repro('no failure'));
        expect(
          await stored(),
          isNull,
          reason: repro('reading is not agreeing'),
        );
      });

      for (final String how in <String>['false', 'throw']) {
        testWidgets('open answers $how: the line and invalidTap, $lang', (
          WidgetTester tester,
        ) async {
          bool fail = true;
          final RecordingFeedback cues = RecordingFeedback();
          await tester.pumpWidget(
            app(
              PlayerRulesNote(
                origin: kOrigin,
                openUrl: (Uri url) async {
                  if (fail && how == 'throw') throw StateError('no browser');
                  return !fail;
                },
              ),
              lang,
              scope: cues,
            ),
          );
          await press(tester, kRead);
          await press(tester, kRead);
          expect(
            inKey(kNote, find.text(kOpenFailed[lang]!)),
            findsOneWidget,
            reason: repro('$how, $lang: one failure line after two tries'),
          );
          expect(find.byKey(kLine), findsOneWidget, reason: repro(how));
          expect(cues.recorded, <FeedbackCue>[
            FeedbackCue.tap,
            FeedbackCue.invalidTap,
            FeedbackCue.tap,
            FeedbackCue.invalidTap,
          ], reason: repro('$how: cues'));
          fail = false;
          await press(tester, kRead);
          expect(find.byKey(kLine), findsNothing, reason: repro('then opened'));
        });
      }

      testWidgets('the dialog link, $lang: url, and the dialog stays', (
        WidgetTester tester,
      ) async {
        final List<String> urls = listenLaunches(tester);
        final C701Rig r = rigFor(tester, lang);
        await runRow(r, () async {
          await r.mount();
          await openFromChip(r);
          await type(r, 'Karim');
          await press(tester, kRead);
          expect(urls, <String>[
            'https://ludo.provefair.app/rules?lang=$lang',
          ], reason: repro('$lang: dialog link'));
          expect(find.byKey(homeNameDialogKey), findsOneWidget, reason: '');
          expect(await stored(), isNull, reason: repro('not accepted'));
        });
      });

      testWidgets('the dialog link fails, $lang: the line', (
        WidgetTester tester,
      ) async {
        listenLaunches(tester, answer: false);
        final C701Rig r = rigFor(tester, lang);
        await runRow(r, () async {
          await r.mount();
          await openFromChip(r);
          await press(tester, kRead);
          expect(
            inKey(homeNameDialogKey, find.text(kOpenFailed[lang]!)),
            findsOneWidget,
            reason: repro('$lang: failure line in the dialog'),
          );
        });
      });

      testWidgets('the sheet link, $lang: url, failure and cue', (
        WidgetTester tester,
      ) async {
        final List<String> urls = listenLaunches(tester, answer: false);
        final EndGame g = await openGame(tester, 'link $lang', lang: lang);
        await withGame(g, () async {
          await openSheet(g);
          final int before = g.drive.feedback.recorded.length;
          await tapInSheet(g, kRead);
          expect(urls, <String>[
            'https://ludo.provefair.app/rules?lang=$lang',
          ], reason: g.why('sheet link'));
          expect(
            inKey(kBlock, find.text(kOpenFailed[lang]!)),
            findsOneWidget,
            reason: g.why('failure line in the block'),
          );
          expect(
            g.drive.feedback.recorded.sublist(before),
            contains(FeedbackCue.invalidTap),
            reason: g.why('invalidTap on failure'),
          );
          expect(await stored(), isNull, reason: g.why('not accepted'));
        });
      });
    }

    testWidgets('TypedChatSection hands its origin and opener to the note', (
      WidgetTester tester,
    ) async {
      final List<Uri> opened = <Uri>[];
      await tester.pumpWidget(
        app(
          TypedChatSection(
            state: TypedChatState(),
            onSay: (String text) async => throw StateError('x314: no say'),
            onAdmitted: () {},
            rulesOrigin: kOrigin,
            openUrl: (Uri url) async {
              opened.add(url);
              return true;
            },
          ),
          'ar',
        ),
      );
      await settle(tester);
      await press(tester, kRead);
      expect(opened, <Uri>[
        Uri.parse('https://x314.invalid:8443/rules?lang=ar'),
      ], reason: repro('rulesOrigin and openUrl'));
    });

    testWidgets('gone before the browser answers: no error', (
      WidgetTester tester,
    ) async {
      final Completer<bool> gate = Completer<bool>();
      await tester.pumpWidget(
        app(
          PlayerRulesNote(origin: kOrigin, openUrl: (Uri url) => gate.future),
          'en',
        ),
      );
      await press(tester, kRead);
      await tester.pumpWidget(const SizedBox());
      gate.complete(false);
      await settle(tester);
      expect(tester.takeException(), isNull, reason: repro('late answer'));
    });
  });

  group('360x640 with the keyboard up', () {
    void expectReachable(WidgetTester tester, Key key, String where) {
      final Rect rect = tester.getRect(find.byKey(key));
      expect(
        find.byKey(key).hitTestable(),
        findsOneWidget,
        reason: repro('$where: $key at $rect must take a tap'),
      );
      expect(
        rect.top >= 0 && rect.bottom <= kPhone.height - kKeyboard,
        isTrue,
        reason: repro(
          '$where: $key at $rect, above the keyboard at '
          '${kPhone.height - kKeyboard} wanted',
        ),
      );
      expect(
        rect.height >= 48 && rect.width >= 48,
        isTrue,
        reason: repro('$where: $key is ${rect.size}, 48x48 wanted'),
      );
    }

    for (final String lang in kLangs) {
      for (final double scale in <double>[1.0, 2.0]) {
        for (final bool fromPlay in <bool>[false, true]) {
          final String from = fromPlay ? 'play' : 'chip';
          testWidgets('the dialog from $from, $lang, scale $scale', (
            WidgetTester tester,
          ) async {
            final String where = 'dialog $from $lang scale $scale';
            listenLaunches(tester, answer: false);
            final C701Rig r = rigFor(tester, lang, scale: scale);
            await runRow(r, () async {
              await r.mount();
              await (fromPlay ? openFromPlay(r) : openFromChip(r));
              tester.view.viewInsets = const FakeViewPadding(bottom: kKeyboard);
              await settle(tester);
              r.expectNoOverflow('$where, opened');
              // The failure line is the tallest the dialog gets.
              await tester.ensureVisible(find.byKey(kRead));
              await settle(tester);
              expectReachable(tester, kRead, where);
              await tester.tap(find.byKey(kRead));
              await settle(tester);
              expect(find.byKey(kLine), findsOneWidget, reason: repro(where));
              r.expectNoOverflow('$where, with the failure line');
              await tester.ensureVisible(find.byKey(homeNameSaveKey));
              await settle(tester);
              expectReachable(tester, homeNameSaveKey, where);
              await type(r, 'Karim');
              await tester.tap(find.byKey(homeNameSaveKey));
              await dialogGone(r, '$where: save by tap');
              expect(await stored(), isTrue, reason: repro(where));
              tester.view.resetViewInsets();
              await settle(tester);
            });
          });
        }

        testWidgets('the sheet, $lang, scale $scale', (
          WidgetTester tester,
        ) async {
          final String where = 'sheet $lang scale $scale';
          listenLaunches(tester, answer: false);
          final EndGame g = await openGame(
            tester,
            where,
            lang: lang,
            scale: scale,
          );
          await withGame(g, () async {
            await openSheet(g);
            tester.view.viewInsets = const FakeViewPadding(bottom: kKeyboard);
            addTearDown(tester.view.resetViewInsets);
            await g.s.pump(const Duration(milliseconds: 500));
            expect(tester.takeException(), isNull, reason: g.why('overflow'));
            await tester.ensureVisible(find.byKey(kRead));
            await g.s.pump(const Duration(milliseconds: 300));
            expectReachable(tester, kRead, where);
            await tapInSheet(g, kRead);
            expect(find.byKey(kLine), findsOneWidget, reason: g.why('line'));
            expect(tester.takeException(), isNull, reason: g.why('overflow'));
            await tester.ensureVisible(find.byKey(kAgree));
            await g.s.pump(const Duration(milliseconds: 300));
            expectReachable(tester, kAgree, where);
            await tapInSheet(g, kAgree);
            expect(tester.takeException(), isNull, reason: g.why('overflow'));
            expectNotAsked(g, 'agreed with the keyboard up');
          });
        });
      }
    }

    for (final String lang in kLangs) {
      testWidgets('a keyboard of 380, $lang, scale 2: the sheet fits', (
        WidgetTester tester,
      ) async {
        final EndGame g = await openGame(
          tester,
          'tall keyboard $lang',
          lang: lang,
          scale: 2,
        );
        await withGame(g, () async {
          await openSheet(g);
          tester.view.viewInsets = const FakeViewPadding(bottom: 380);
          addTearDown(tester.view.resetViewInsets);
          // The table behind the sheet has a row that is too wide at this
          // height, with or without the rules (X332). Only the sheet is
          // judged here, and it overflows downwards.
          final List<Object> errors = await errorsDuring(
            () => g.s.pump(const Duration(milliseconds: 500)),
          );
          expect(
            errors.where((Object e) => '$e'.contains('on the bottom')),
            isEmpty,
            reason: g.why('the sheet fits'),
          );
          await tester.ensureVisible(find.byKey(kAgree));
          await g.s.pump(const Duration(milliseconds: 300));
          expect(
            find.byKey(kAgree).hitTestable(),
            findsOneWidget,
            reason: g.why('I agree can be scrolled to'),
          );
        });
      });
    }

    // Emulator frames showed the button saying "Agree" over a line the
    // keyboard had pushed out of sight.
    for (final String lang in kLangs) {
      for (final bool fromPlay in <bool>[false, true]) {
        final String from = fromPlay ? 'play' : 'chip';
        testWidgets('the dialog from $from, $lang: the rules are in sight', (
          WidgetTester tester,
        ) async {
          final C701Rig r = rigFor(tester, lang);
          await runRow(r, () async {
            await r.mount();
            await (fromPlay ? openFromPlay(r) : openFromChip(r));
            tester.view.viewInsets = const FakeViewPadding(bottom: kKeyboard);
            await settle(tester);
            final Rect view = tester.getRect(
              find
                  .ancestor(
                    of: find.byKey(kNote),
                    matching: find.byType(SingleChildScrollView),
                  )
                  .first,
            );
            final Rect save = tester.getRect(find.byKey(homeNameSaveKey));
            for (final Finder part in <Finder>[
              find.text(kRulesLine[lang]!),
              find.byKey(kRead),
            ]) {
              final Rect rect = tester.getRect(part);
              expect(
                rect.top >= view.top - 0.5 &&
                    rect.bottom <= view.bottom + 0.5 &&
                    rect.bottom <= save.top + 0.5,
                isTrue,
                reason: repro(
                  '$from $lang: $part at $rect, in $view and above $save '
                  'without scrolling',
                ),
              );
            }
            final Rect cancel = tester.getRect(find.byKey(homeNameCancelKey));
            expect(
              (cancel.center.dy - save.center.dy).abs(),
              lessThan(12),
              reason: repro('$from $lang: one row, $cancel and $save'),
            );
            tester.view.resetViewInsets();
            await settle(tester);
          });
        });
      }
    }
  });
}
