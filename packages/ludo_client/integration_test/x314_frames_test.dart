// Frames of order 802 (X314): the name dialog from the chip and from a play
// button, and the chat sheet before and after "I agree", in English and
// Arabic. Same drive contract as screenshots_test.dart:
//
//   flutter drive --profile \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/x314_frames_test.dart
//
// The room is the fake transport of the widget tests.

import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/home_screen.dart';
import 'package:ludo_client/src/player_rules.dart';
import 'package:ludo_client/src/theme.dart' show buildAppTheme;
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/end_card_chat_harness.dart';
import 'support/offline_seams.dart';

/// Under plain `flutter test` nothing answers the screenshot channel. On a
/// device the plugin does, and must be left alone.
void stubScreenshotChannel(WidgetTester tester) {
  if (!kIsWeb && Platform.isAndroid) return;
  const MethodChannel channel = MethodChannel(
    'plugins.flutter.io/integration_test',
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (MethodCall call) async =>
        call.method == 'captureScreenshot' ? Uint8List(0) : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
}

/// Pumps until [ready], failing with [what] after ten seconds of frames.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() ready,
  String what,
) async {
  for (int frame = 0; frame < 312 && !ready(); frame++) {
    await tester.pump(const Duration(milliseconds: 32));
  }
  if (!ready()) {
    throw TestFailure(
      'x314 frames: still waiting for $what. Reproduce: flutter drive '
      '--driver=test_driver/integration_test.dart '
      '--target=integration_test/x314_frames_test.dart',
    );
  }
}

Widget app(Widget home, Locale locale) => MaterialApp(
  theme: buildAppTheme(),
  debugShowCheckedModeBanner: false,
  locale: locale,
  supportedLocales: appSupportedLocales,
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    AppLocalizations.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  installOfflineSeams();

  for (final String lang in <String>['en', 'ar']) {
    testWidgets('x314 frames, $lang', (WidgetTester tester) async {
      final Locale locale = Locale(lang);
      stubScreenshotChannel(tester);
      await binding.convertFlutterSurfaceToImage();
      if (kIsWeb || !Platform.isAndroid) {
        SharedPreferences.setMockInitialValues(<String, Object>{});
      }
      await (await SharedPreferences.getInstance()).clear();
      debugResetPlayerRules();

      Future<void> shoot(String step) async {
        // Real frames, so the surface has painted what was just checked.
        for (int frame = 0; frame < 30; frame++) {
          await tester.pump(const Duration(milliseconds: 32));
        }
        await binding.takeScreenshot('x314-$step-$lang');
      }

      Future<void> waitFor(Key key) => pumpUntil(
        tester,
        () => find.byKey(key).evaluate().isNotEmpty,
        '$key, $lang',
      );

      Future<void> waitGone(Key key) => pumpUntil(
        tester,
        () => find.byKey(key).evaluate().isEmpty,
        '$key to go, $lang',
      );

      Future<void> press(Key key) async {
        await waitFor(key);
        await tester.ensureVisible(find.byKey(key));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(key));
        await tester.pump();
      }

      const Key dialog = Key('home-name-dialog');
      const Key note = Key('player-rules-note');

      await tester.pumpWidget(app(HomeScreen(onToggleLocale: () {}), locale));
      for (final (String step, Key opener) in <(String, Key)>[
        ('name-chip', const Key('home-name-chip')),
        ('name-play', const Key('home-random-button')),
      ]) {
        await press(opener);
        await waitFor(dialog);
        await waitFor(note);
        await shoot(step);
        await press(const Key('home-name-cancel'));
        await waitGone(dialog);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      final EndGame g = await openPlaying(
        tester,
        'x314 frames $lang',
        locale: locale,
      );
      // The harness sizes the surface for widget tests; a device keeps its
      // own.
      if (!kIsWeb && Platform.isAndroid) {
        tester.view.reset();
        await tester.pump();
      }
      try {
        await press(kChatButtonKey);
        await waitFor(const Key('typed-chat-rules'));
        await shoot('chat-asked');

        await press(const Key('typed-chat-agree'));
        await waitFor(const Key('typed-chat-field'));
        await waitGone(note);
        await shoot('chat-agreed');
      } finally {
        await g.done();
      }
    });
  }
}
