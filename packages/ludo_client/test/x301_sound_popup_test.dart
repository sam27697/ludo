// X301: the speaker button opens a sound menu (Music, Sound effects,
// Vibration, Mute all), FeedbackSettings gains a persisted music switch, and
// PlatformFeedbackService asks the platform channel to start and stop the
// ambient track.
//
// The button is mounted on its own in a MaterialApp under an explicit
// FeedbackScope, so each case holds the exact settings object and a
// recording service. Channel cases mock `app.fayad.ludo/feedback` the same
// way feedback_sound_toggle_test.dart does.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/app.dart' show appSupportedLocales;
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/sound_toggle.dart';
import 'package:shared_preferences/shared_preferences.dart';

const Key _button = Key('x301-sound-button');
const MethodChannel _channel = MethodChannel('app.fayad.ludo/feedback');

class _Recorder implements FeedbackService {
  final List<FeedbackCue> cues = <FeedbackCue>[];

  @override
  void play(FeedbackCue cue) => cues.add(cue);
}

Future<void> _mount(
  WidgetTester tester, {
  required FeedbackSettings settings,
  FeedbackService service = const NoopFeedbackService(),
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      supportedLocales: appSupportedLocales,
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: FeedbackScope(
        settings: settings,
        service: service,
        child: Scaffold(
          appBar: AppBar(
            actions: const <Widget>[SoundToggleButton(key: _button)],
          ),
          body: const SizedBox.expand(),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(_button));
  await tester.pumpAndSettle();
}

Future<void> _tapRow(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key).first);
  await tester.pumpAndSettle();
}

bool _crossed(WidgetTester tester) {
  final bool off = find
      .descendant(
        of: find.byKey(_button),
        matching: find.byIcon(Icons.volume_off_rounded),
      )
      .evaluate()
      .isNotEmpty;
  final bool on = find
      .descendant(
        of: find.byKey(_button),
        matching: find.byIcon(Icons.volume_up_rounded),
      )
      .evaluate()
      .isNotEmpty;
  expect(off != on, isTrue, reason: 'the button shows exactly one glyph');
  return off;
}

SemanticsNode _rowNode(WidgetTester tester, Key key) => tester.getSemantics(
  find.descendant(of: find.byKey(key), matching: find.byType(Switch)),
);

bool? _checked(WidgetTester tester, Key key) =>
    _rowNode(tester, key).flagsCollection.isToggled.toBoolOrNull();

List<MethodCall> _mockChannel() {
  final List<MethodCall> calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (MethodCall call) async {
        calls.add(call);
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null),
  );
  return calls;
}

List<Object?> _musicCalls(List<MethodCall> calls) => calls
    .where((MethodCall c) => c.method == 'music')
    .map((MethodCall c) => (c.arguments as Map<Object?, Object?>)['on'])
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('the menu', () {
    testWidgets('a tap opens Music, Sound effects, Vibration and Mute all, '
        'each showing its switch', (tester) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(
        music: true,
        haptics: false,
      );
      await _mount(tester, settings: settings);
      expect(find.byKey(soundMenuMusicKey), findsNothing);

      await _open(tester);
      expect(find.text('Music'), findsOneWidget);
      expect(find.text('Sound effects'), findsOneWidget);
      expect(find.text('Vibration'), findsOneWidget);
      expect(find.text('Mute all'), findsOneWidget);
      final SemanticsHandle handle = tester.ensureSemantics();
      expect(_checked(tester, soundMenuMusicKey), isTrue);
      expect(_checked(tester, soundMenuEffectsKey), isTrue);
      expect(_checked(tester, soundMenuVibrationKey), isFalse);
      handle.dispose();
    });

    testWidgets('each row flips only its own channel, the menu stays open, '
        'and only turning one on plays the tap', (tester) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      final _Recorder service = _Recorder();
      await _mount(tester, settings: settings, service: service);
      await _open(tester);

      await _tapRow(tester, soundMenuMusicKey);
      expect(
        (settings.music, settings.sound, settings.haptics),
        (false, true, true),
      );
      await _tapRow(tester, soundMenuEffectsKey);
      expect(
        (settings.music, settings.sound, settings.haptics),
        (false, false, true),
      );
      await _tapRow(tester, soundMenuVibrationKey);
      expect(
        (settings.music, settings.sound, settings.haptics),
        (false, false, false),
      );
      expect(service.cues, isEmpty, reason: 'turning off plays nothing');
      expect(find.byKey(soundMenuMuteAllKey), findsOneWidget);

      await _tapRow(tester, soundMenuVibrationKey);
      expect(settings.haptics, isTrue);
      expect(service.cues, <FeedbackCue>[FeedbackCue.tap]);
    });

    testWidgets('the crossed speaker shows only while all three are off', (
      tester,
    ) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(
        music: true,
        sound: false,
        haptics: false,
      );
      await _mount(tester, settings: settings);
      expect(_crossed(tester), isFalse, reason: 'music alone is still on');

      settings.music = false;
      await tester.pump();
      expect(_crossed(tester), isTrue);

      settings.haptics = true;
      await tester.pump();
      expect(_crossed(tester), isFalse);
    });

    testWidgets('Mute all turns every channel off, then the row reads Turn '
        'all on and brings them all back with one tap cue', (tester) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      final _Recorder service = _Recorder();
      await _mount(tester, settings: settings, service: service);
      await _open(tester);

      await _tapRow(tester, soundMenuMuteAllKey);
      expect(settings.muted, isTrue);
      expect(
        (settings.music, settings.sound, settings.haptics),
        (false, false, false),
      );
      expect(_crossed(tester), isTrue);
      expect(service.cues, isEmpty);

      if (find.byKey(soundMenuMuteAllKey).evaluate().isEmpty) {
        await _open(tester);
      }
      expect(find.text('Turn all on'), findsOneWidget);
      await _tapRow(tester, soundMenuMuteAllKey);
      expect(
        (settings.music, settings.sound, settings.haptics),
        (true, true, true),
      );
      expect(_crossed(tester), isFalse);
      expect(service.cues, <FeedbackCue>[FeedbackCue.tap]);
    });

    testWidgets('with the music kill switch the Music row is gone and music '
        'never counts as on', (tester) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(
        music: true,
        sound: false,
        haptics: false,
        musicAvailable: false,
      );
      expect(settings.musicPlays, isFalse);
      expect(settings.muted, isTrue);
      await _mount(tester, settings: settings);
      expect(_crossed(tester), isTrue);
      await _open(tester);
      expect(find.byKey(soundMenuMusicKey), findsNothing);
      expect(find.byKey(soundMenuEffectsKey), findsWidgets);
      expect(find.byKey(soundMenuVibrationKey), findsWidgets);
    });
  });

  group('TalkBack', () {
    testWidgets('the button is a labelled button whose value says On or '
        'All off', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      await _mount(tester, settings: settings);
      SemanticsNode node = tester.getSemantics(find.byKey(_button));
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.label, 'Sound, music and vibration');
      expect(node.value, 'On');
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      settings.muted = true;
      await tester.pump();
      node = tester.getSemantics(find.byKey(_button));
      expect(node.value, 'All off');
      handle.dispose();
    });

    testWidgets('each menu row is a switch named by its label and toggled '
        'by its state', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final FeedbackSettings settings = FeedbackSettings.forTest(music: false);
      await _mount(tester, settings: settings);
      await _open(tester);
      expect(
        _rowNode(tester, soundMenuMusicKey),
        isSemantics(
          label: 'Music',
          hasToggledState: true,
          isToggled: false,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(_checked(tester, soundMenuEffectsKey), isTrue);
      await _tapRow(tester, soundMenuMusicKey);
      expect(_checked(tester, soundMenuMusicKey), isTrue);
      handle.dispose();
    });
  });

  group('Arabic, right to left', () {
    testWidgets('the rows read in Arabic and each switch sits on the left '
        'of its label', (tester) async {
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      await _mount(tester, settings: settings, locale: const Locale('ar'));
      final SemanticsHandle handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.byKey(_button)).label,
        'الصوت والموسيقى والاهتزاز',
      );
      await _open(tester);
      for (final String text in <String>[
        'الموسيقى',
        'المؤثرات الصوتية',
        'الاهتزاز',
        'كتم الكل',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(
        Directionality.of(tester.element(find.text('الموسيقى'))),
        TextDirection.rtl,
      );
      final double box = tester
          .getCenter(
            find.descendant(
              of: find.byKey(soundMenuMusicKey).first,
              matching: find.byType(Switch),
            ),
          )
          .dx;
      final double label = tester.getCenter(find.text('الموسيقى')).dx;
      expect(
        box,
        lessThan(label),
        reason: 'the switch ends the row, on the left',
      );
      handle.dispose();
    });

    testWidgets('in English the switch sits on the right of its label', (
      tester,
    ) async {
      await _mount(tester, settings: FeedbackSettings.forTest(music: true));
      await _open(tester);
      final double box = tester
          .getCenter(
            find.descendant(
              of: find.byKey(soundMenuMusicKey).first,
              matching: find.byType(Switch),
            ),
          )
          .dx;
      expect(box, greaterThan(tester.getCenter(find.text('Music')).dx));
    });
  });

  group('persistence', () {
    test('an empty store loads with music, sound and vibration on', () async {
      final FeedbackSettings settings = await FeedbackSettings.load();
      expect(
        (settings.music, settings.sound, settings.haptics),
        (true, true, true),
      );
      expect(settings.musicPlays, kMusicAvailable);
    });

    test('a switch set from the menu survives a relaunch on its own', () async {
      final FeedbackSettings settings = await FeedbackSettings.load();
      settings.music = false;
      await pumpEventQueue();
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('feedback.music'), isFalse);
      expect(prefs.getBool('feedback.split'), isTrue);

      final FeedbackSettings relaunched = await FeedbackSettings.load();
      expect(
        (relaunched.music, relaunched.sound, relaunched.haptics),
        (false, true, true),
      );

      relaunched.sound = false;
      await pumpEventQueue();
      final FeedbackSettings third = await FeedbackSettings.load();
      expect((third.music, third.sound, third.haptics), (false, false, true));
    });

    test('mute all persists every key off and a relaunch is muted', () async {
      final FeedbackSettings settings = await FeedbackSettings.load();
      settings.muted = true;
      await pumpEventQueue();
      final FeedbackSettings relaunched = await FeedbackSettings.load();
      expect(relaunched.muted, isTrue);
      expect(relaunched.music, isFalse);
    });

    test('a store from before the menu keeps the old migration', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'feedback.haptics': false,
        'feedback.sound': false,
      });
      final FeedbackSettings muted = await FeedbackSettings.load();
      expect(muted.muted, isTrue, reason: 'a muted player stays muted');
      expect(muted.music, isFalse, reason: 'and gets no new music');

      SharedPreferences.setMockInitialValues(<String, Object>{
        'feedback.haptics': false,
        'feedback.sound': true,
      });
      final FeedbackSettings half = await FeedbackSettings.load();
      expect((half.music, half.sound, half.haptics), (true, true, true));
    });
  });

  group('the platform channel', () {
    test('nothing is sent while music stays off', () async {
      final List<MethodCall> calls = _mockChannel();
      final PlatformFeedbackService service = PlatformFeedbackService(
        FeedbackSettings.forTest(),
        _channel,
      );
      await pumpEventQueue();
      service.dispose();
      await pumpEventQueue();
      expect(calls, isEmpty);
    });

    test('music on asks to start, music off and mute all ask to stop, and '
        'dispose stops the track', () async {
      final List<MethodCall> calls = _mockChannel();
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      final PlatformFeedbackService service = PlatformFeedbackService(
        settings,
        _channel,
      );
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true]);

      settings.sound = false;
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true], reason: 'no repeat');

      settings.music = false;
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true, false]);

      settings.muted = false;
      await pumpEventQueue();
      settings.muted = true;
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true, false, true, false]);

      settings.music = true;
      await pumpEventQueue();
      service.dispose();
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[
        true,
        false,
        true,
        false,
        true,
        false,
      ]);
    });

    test(
      'the kill switch never sends music, whatever the switch says',
      () async {
        final List<MethodCall> calls = _mockChannel();
        final FeedbackSettings settings = FeedbackSettings.forTest(
          music: true,
          musicAvailable: false,
        );
        final PlatformFeedbackService service = PlatformFeedbackService(
          settings,
          _channel,
        );
        settings.muted = false;
        settings.music = true;
        await pumpEventQueue();
        service.dispose();
        await pumpEventQueue();
        expect(_musicCalls(calls), isEmpty);
      },
    );

    test('a newer service takes over: disposing the older one leaves the '
        'newer one playing, and a newer one with music off stops the '
        'track', () async {
      final List<MethodCall> calls = _mockChannel();
      final PlatformFeedbackService placeholder = PlatformFeedbackService(
        FeedbackSettings.forTest(music: true),
        _channel,
      );
      final FeedbackSettings loaded = FeedbackSettings.forTest(music: true);
      final PlatformFeedbackService real = PlatformFeedbackService(
        loaded,
        _channel,
      );
      placeholder.dispose();
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true]);

      final PlatformFeedbackService quiet = PlatformFeedbackService(
        FeedbackSettings.forTest(music: false),
        _channel,
      );
      real.dispose();
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true, false]);
      quiet.dispose();
      await pumpEventQueue();
      expect(_musicCalls(calls), <Object?>[true, false]);
    });

    testWidgets('the Music row in the menu reaches the channel', (
      tester,
    ) async {
      final List<MethodCall> calls = _mockChannel();
      final FeedbackSettings settings = FeedbackSettings.forTest(music: true);
      final PlatformFeedbackService service = PlatformFeedbackService(
        settings,
        _channel,
      );
      addTearDown(service.dispose);
      await _mount(tester, settings: settings, service: service);
      await _open(tester);
      await _tapRow(tester, soundMenuMusicKey);
      await tester.runAsync(() => pumpEventQueue());
      await _tapRow(tester, soundMenuMusicKey);
      await tester.runAsync(() => pumpEventQueue());
      expect(_musicCalls(calls), <Object?>[true, false, true]);
    });
  });
}
