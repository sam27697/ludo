// Order X305, client half, against docs/PROTOCOL.md section 50: the quick
// message catalog on the wire (50.4), custom `emote` pushes (50.6) and the
// new error codes (50.10), and what the sheet and the table do with them.
//
// The controller cases sit on the roll-tray harness: a real RoomController
// over FakeTransport, every server frame a JSON string as the wire has it.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/net/frame.dart';
import 'package:ludo_client/src/net/quick_catalog.dart';
import 'package:ludo_client/src/net/room_controller.dart';
import 'package:ludo_client/src/phrase_sounds.dart';
import 'package:ludo_client/src/quick_chat.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'net/fake_transport.dart';
import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

int _ids = 0;

String _frame(String type, Map<String, Object?> data, {String? re}) {
  _ids += 1;
  return jsonEncode(<String, Object?>{
    'v': 1,
    't': type,
    'id': 'x305-frame-${_ids.toString().padLeft(6, '0')}',
    're': ?re,
    'd': data,
  });
}

const String _wave = 'c_wave0001';
const String _tea = 'c_tea00002';

Map<String, Object?> _view({
  Object? v = 1,
  List<Map<String, Object?>>? messages,
  List<String> off = const <String>[],
}) => <String, Object?>{
  'v': v,
  'messages':
      messages ??
      <Map<String, Object?>>[
        <String, Object?>{
          'id': _wave,
          'en': 'Wave hello',
          'ar': 'سلام عليكم',
          'sound': 'qc_hi',
        },
        <String, Object?>{
          'id': _tea,
          'en': 'Tea time',
          'ar': 'وقت الشاي',
          'sound': null,
        },
      ],
  'off': off,
};

String _customEmote(int seat, String id, {String? re, String? sound}) =>
    _frame('emote', <String, Object?>{
      'seat': seat,
      'emote': id,
      'custom': <String, Object?>{
        'en': 'Wave hello',
        'ar': 'سلام عليكم',
        'sound': sound,
      },
    }, re: re);

String _error(String re, String code, [Map<String, Object?>? extra]) => _frame(
  'error',
  <String, Object?>{'code': code, 'message': code, ...?extra},
  re: re,
);

List<Map<String, Object?>> _sentOf(FakeTransport t, String type) =>
    <Map<String, Object?>>[
      for (final String text in t.sentRaw)
        if (frameType(text) == type) decodeFrame(text),
    ];

Future<RollTrayDrive> _open(WidgetTester tester) => connectPlaying(
  tester,
  turn: awaitRollTurn(0),
  seats: <Map<String, Object?>>[
    seatJson(0, name: 'Sam'),
    seatJson(1, name: 'Bob'),
  ],
  mySeat: 0,
  gameId: 'x305-game',
);

/// Answers the controller's own `quick_catalog` request with [view].
Future<void> _answerCatalog(
  WidgetTester tester,
  RollTrayDrive d,
  Map<String, Object?> view,
) async {
  final Map<String, Object?> ask = _sentOf(d.transport, 'quick_catalog').last;
  await pushRaw(
    tester,
    d,
    _frame('quick_catalog', view, re: ask['id']! as String),
  );
}

class _Sounds implements FeedbackService, PhraseSoundPlayer {
  final List<FeedbackCue> cues = <FeedbackCue>[];
  final List<String> phrases = <String>[];

  @override
  void play(FeedbackCue cue) => cues.add(cue);

  @override
  void playPhrase(String soundId) => phrases.add(soundId);
}

Future<_Sounds> _mount(
  WidgetTester tester,
  RollTrayDrive d, {
  Locale locale = const Locale('en'),
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  phoneSurface(tester);
  final _Sounds sounds = _Sounds();
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: sounds,
        child: GameScreen(controller: d.controller),
      ),
      locale: locale,
      disableAnimations: true,
    ),
  );
  await tester.pump();
  await tester.pump();
  return sounds;
}

void main() {
  group('QuickCatalog.parse', () {
    test('a v1 view: custom lines in order, built-ins switched off', () {
      final QuickCatalog c = QuickCatalog.parse(
        _view(off: const <String>['ha_ha', 'qalo']),
      );
      expect(c.messages.map((QuickCustomMessage m) => m.id), <String>[
        _wave,
        _tea,
      ]);
      expect(c.messages.first.sound, 'qc_hi');
      expect(c.messages.last.sound, isNull);
      expect(c.builtinOn('ha_ha'), isFalse);
      expect(c.builtinOn('qalo'), isFalse);
      expect(c.builtinOn('hi'), isTrue);
      expect(c.custom(_tea)?.textFor('ar'), 'وقت الشاي');
      expect(c.custom(_tea)?.textFor('en'), 'Tea time');
    });

    test('an unknown v keeps the built-in lines only', () {
      for (final Object? v in <Object?>[2, 0, '1', null, 1.5]) {
        final QuickCatalog c = QuickCatalog.parse(
          _view(v: v, off: const <String>['hi']),
        );
        expect(c, QuickCatalog.builtinsOnly, reason: 'v=$v');
        expect(c.messages, isEmpty, reason: 'v=$v');
        expect(c.builtinOn('hi'), isTrue, reason: 'v=$v');
      }
    });

    test('messages or off that is not a list is built-ins only', () {
      expect(
        QuickCatalog.parse(<String, Object?>{
          'v': 1,
          'messages': 'x',
          'off': <String>[],
        }),
        QuickCatalog.builtinsOnly,
      );
      expect(
        QuickCatalog.parse(<String, Object?>{'v': 1, 'messages': <Object?>[]}),
        QuickCatalog.builtinsOnly,
      );
    });

    test('an entry this client cannot show is skipped, the rest kept', () {
      final QuickCatalog c = QuickCatalog.parse(
        _view(
          messages: <Map<String, Object?>>[
            <String, Object?>{'id': 'hi', 'en': 'a', 'ar': 'b'},
            <String, Object?>{'id': 'c_SHOUTING', 'en': 'a', 'ar': 'b'},
            <String, Object?>{'id': 'c_abcdefgh', 'en': 'only english'},
            <String, Object?>{'id': 'c_abcdefgh', 'en': '', 'ar': 'b'},
            <String, Object?>{
              'id': 'c_12345678',
              'en': 'Fine',
              'ar': 'تمام',
              'sound': 7,
            },
          ],
        ),
      );
      expect(c.messages, hasLength(1));
      expect(c.messages.single.id, 'c_12345678');
      expect(c.messages.single.sound, isNull);
    });

    test('the custom id shape of section 50.2 item 1', () {
      expect(isCustomQuickId('c_abc12345'), isTrue);
      expect(isCustomQuickId('c_abc1234'), isFalse);
      expect(isCustomQuickId('c_abc123456'), isFalse);
      expect(isCustomQuickId('c_ABC12345'), isFalse);
      expect(isCustomQuickId('hi'), isFalse);
    });

    test('an emote push carries its words in custom', () {
      final QuickCustomMessage? m = QuickCustomMessage.fromEmote(
        <String, Object?>{
          'seat': 1,
          'emote': _wave,
          'custom': <String, Object?>{'en': 'E', 'ar': 'ع', 'sound': 'qc_oops'},
        },
      );
      expect(m?.id, _wave);
      expect(m?.textFor('en'), 'E');
      expect(m?.textFor('ar'), 'ع');
      expect(m?.sound, 'qc_oops');
      expect(
        QuickCustomMessage.fromEmote(<String, Object?>{
          'seat': 1,
          'emote': 'hi',
        }),
        isNull,
      );
    });
  });

  group('controller', () {
    testWidgets('asks quick_catalog {} once the socket holds a seat, and '
        'only once per socket', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        final List<Map<String, Object?>> asks = _sentOf(
          d.transport,
          'quick_catalog',
        );
        expect(asks, hasLength(1));
        expect(asks.single['d'], <String, Object?>{});
        expect(d.controller.quickCatalog, QuickCatalog.builtinsOnly);
        await d.push(
          tester,
          'room',
          roomData(
            seats: <Map<String, Object?>>[
              seatJson(0, name: 'Sam'),
              seatJson(1, name: 'Bob'),
            ],
            turn: awaitRollTurn(0),
            gameId: 'x305-game',
          ),
        );
        // A later room push on the same socket asks nothing new.
        expect(_sentOf(d.transport, 'quick_catalog'), hasLength(1));
      } finally {
        await releaseGame(tester, d);
      }
    });

    testWidgets('the answer and every later push replace the view; an '
        'unknown v falls back to built-ins only', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        int changes = 0;
        d.controller.quickCatalogListenable.addListener(() => changes += 1);
        await _answerCatalog(tester, d, _view(off: const <String>['oops']));
        expect(d.controller.quickCatalog.messages, hasLength(2));
        expect(d.controller.quickCatalog.builtinOn('oops'), isFalse);
        expect(d.controller.quickCustom(_tea)?.en, 'Tea time');
        expect(changes, 1);
        await pushRaw(
          tester,
          d,
          _frame(
            'quick_catalog',
            _view(messages: <Map<String, Object?>>[], off: const <String>[]),
          ),
        );
        expect(d.controller.quickCatalog.messages, isEmpty);
        expect(d.controller.quickCatalog.builtinOn('oops'), isTrue);
        await _answerCatalog(tester, d, _view());
        await pushRaw(tester, d, _frame('quick_catalog', _view(v: 9)));
        expect(d.controller.quickCatalog, QuickCatalog.builtinsOnly);
        expect(d.controller.phase, RoomPhase.connected);
      } finally {
        await releaseGame(tester, d);
      }
    });

    testWidgets('a resumed socket asks again', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        d.transport.endFromFarSide();
        await tester.pump();
        await tester.pump();
        final FakeTransport next = FakeTransport();
        d.enqueueTransport(next);
        unawaited(d.controller.reconnect());
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        expect(frameType(next.sentRaw.last), 'resume');
        next.pushText(
          roomReplyFrame(
            re: requestIdOf(next.sentRaw.last),
            seats: <Map<String, Object?>>[
              seatJson(0, name: 'Sam'),
              seatJson(1, name: 'Bob'),
            ],
            turn: awaitRollTurn(0),
            seq: d.lastSeq + 1,
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(_sentOf(next, 'quick_catalog'), hasLength(1));
      } finally {
        await releaseGame(tester, d);
      }
    });

    testWidgets('a custom emote push records its words; neither it nor the '
        'catalog enters the game transcript', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        await _answerCatalog(tester, d, _view());
        await pushRaw(tester, d, _customEmote(1, 'c_zzzz9999'));
        expect(d.controller.quickCustom('c_zzzz9999')?.ar, 'سلام عليكم');
        final List<String> types = <String>[
          for (final Frame f in d.controller.gameTranscript) f.type,
        ];
        expect(types, isNot(contains('emote')));
        expect(types, isNot(contains('quick_catalog')));
      } finally {
        await releaseGame(tester, d);
      }
    });

    testWidgets('EMOTE_UNAVAILABLE is its own outcome and leaves the room '
        'connected', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        final int from = d.transport.sentRaw.length;
        EmoteOutcome? outcome;
        unawaited(
          d.controller
              .sendEmoteOutcome(_wave)
              .then((EmoteOutcome o) => outcome = o),
        );
        await tester.pump();
        final Map<String, Object?> sent = emotesSince(d.transport, from).single;
        expect(sent['d'], <String, Object?>{'emote': _wave});
        await pushRaw(
          tester,
          d,
          _error(sent['id']! as String, 'EMOTE_UNAVAILABLE'),
        );
        expect(outcome, EmoteOutcome.unavailable);
        expect(d.controller.phase, RoomPhase.connected);
        expect(d.controller.errorCode, isNull);
      } finally {
        await releaseGame(tester, d);
      }
    });

    for (final (
          String code,
          Map<String, Object?> extra,
          SuggestKind kind,
          int? retry,
        )
        in <(String, Map<String, Object?>, SuggestKind, int?)>[
          (
            'SUGGEST_LIMIT',
            <String, Object?>{'retry_ms': 5400000},
            SuggestKind.limit,
            5400000,
          ),
          (
            'SUGGEST_LIMIT',
            <String, Object?>{'retry_ms': null},
            SuggestKind.limit,
            null,
          ),
          ('SUGGEST_REFUSED', <String, Object?>{}, SuggestKind.refused, null),
          (
            'SUGGEST_UNAVAILABLE',
            <String, Object?>{},
            SuggestKind.unavailable,
            null,
          ),
          (
            'CHAT_MUTED',
            <String, Object?>{'state': 'muted', 'until': 1900000000000},
            SuggestKind.muted,
            null,
          ),
          ('BAD_FIELD', <String, Object?>{}, SuggestKind.invalid, null),
          ('INTERNAL', <String, Object?>{}, SuggestKind.failed, null),
        ]) {
      testWidgets('$code ${extra.isEmpty ? '' : '$extra '}is '
          '${kind.name} and does not fail the room', (tester) async {
        final RollTrayDrive d = await _open(tester);
        try {
          SuggestOutcome? outcome;
          unawaited(
            d.controller
                .sendSuggestion('  More   tea ')
                .then((SuggestOutcome o) => outcome = o),
          );
          await tester.pump();
          final Map<String, Object?> sent = _sentOf(
            d.transport,
            'suggest_quick',
          ).single;
          expect(sent['d'], <String, Object?>{'text': 'More tea'});
          await pushRaw(tester, d, _error(sent['id']! as String, code, extra));
          expect(outcome?.kind, kind);
          expect(outcome?.retryMs, retry);
          expect(d.controller.phase, RoomPhase.connected);
          expect(d.controller.errorCode, isNull);
          expect(d.transport.isClosed, isFalse);
        } finally {
          await releaseGame(tester, d);
        }
      });
    }

    testWidgets('an accepted suggestion; text the server would refuse is '
        'never sent', (tester) async {
      final RollTrayDrive d = await _open(tester);
      try {
        for (final String bad in <String>['', '   ', 'a' * 41, 'a\nb']) {
          expect(
            (await d.controller.sendSuggestion(bad)).kind,
            SuggestKind.invalid,
            reason: jsonEncode(bad),
          );
        }
        expect(_sentOf(d.transport, 'suggest_quick'), isEmpty);
        SuggestOutcome? outcome;
        unawaited(
          d.controller
              .sendSuggestion('a' * 40)
              .then((SuggestOutcome o) => outcome = o),
        );
        await tester.pump();
        final Map<String, Object?> sent = _sentOf(
          d.transport,
          'suggest_quick',
        ).single;
        await pushRaw(
          tester,
          d,
          _frame(
            'suggest_quick',
            <String, Object?>{},
            re: sent['id']! as String,
          ),
        );
        expect(outcome?.kind, SuggestKind.sent);
      } finally {
        await releaseGame(tester, d);
      }
    });
  });

  group('sheet', () {
    Future<List<String>> openSheet(
      WidgetTester tester,
      ValueNotifier<QuickCatalog> catalog,
      List<String> picked, {
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        rollTrayHarness(
          Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open'),
                  onPressed: () => showQuickChatSheet(
                    context,
                    onPick: picked.add,
                    muted: ValueNotifier<bool>(false),
                    catalog: catalog,
                  ),
                  child: const SizedBox(width: 40, height: 40),
                ),
              ),
            ),
          ),
          locale: locale,
        ),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      return <String>[
        for (final Element e
            in find
                .byWidgetPredicate(
                  (Widget w) =>
                      w.key is ValueKey<String> &&
                      (w.key! as ValueKey<String>).value.startsWith(
                        'quick-chat-',
                      ) &&
                      (w.key! as ValueKey<String>).value !=
                          'quick-chat-sheet' &&
                      (w.key! as ValueKey<String>).value != 'quick-chat-mute',
                )
                .evaluate())
          (e.widget.key! as ValueKey<String>).value.substring(11),
      ];
    }

    testWidgets('off hides built-ins; custom lines follow them in order; a '
        'tap sends the custom id', (tester) async {
      final ValueNotifier<QuickCatalog> catalog = ValueNotifier<QuickCatalog>(
        QuickCatalog.parse(_view(off: const <String>['hi', 'qalo'])),
      );
      final List<String> picked = <String>[];
      final List<String> chips = await openSheet(tester, catalog, picked);
      expect(chips, <String>[
        for (final String id in kQuickChatIds)
          if (id != 'hi' && id != 'qalo') id,
        _wave,
        _tea,
      ]);
      expect(find.text('Wave hello'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('quick-chat-$_tea')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-chat-$_tea')));
      await tester.pumpAndSettle();
      expect(picked, <String>[_tea]);
    });

    testWidgets('no view yet: every built-in, no custom line', (tester) async {
      final List<String> chips = await openSheet(
        tester,
        ValueNotifier<QuickCatalog>(QuickCatalog.builtinsOnly),
        <String>[],
      );
      expect(chips, kQuickChatIds);
    });

    testWidgets('Arabic shows the Arabic words; a push while open updates '
        'the chips', (tester) async {
      final ValueNotifier<QuickCatalog> catalog = ValueNotifier<QuickCatalog>(
        QuickCatalog.parse(_view()),
      );
      await openSheet(tester, catalog, <String>[], locale: const Locale('ar'));
      expect(find.text('وقت الشاي'), findsOneWidget);
      expect(find.text('Tea time'), findsNothing);
      catalog.value = QuickCatalog.parse(
        _view(messages: <Map<String, Object?>>[], off: const <String>['oops']),
      );
      await tester.pump();
      expect(find.text('وقت الشاي'), findsNothing);
      expect(find.byKey(const Key('quick-chat-oops')), findsNothing);
    });

    test('the sound a custom line names maps to a shipped clip or nothing', () {
      QuickCustomMessage m(String? s) =>
          QuickCustomMessage(id: _wave, en: 'a', ar: 'b', sound: s);
      expect(customQuickSound(m('qc_hi')), 'qc_hi');
      expect(customQuickSound(m('qc_whose_are_you')), 'qc_whose_are_you');
      expect(customQuickSound(m('fb_win')), isNull);
      expect(customQuickSound(m('qc_unknown')), isNull);
      expect(customQuickSound(m(null)), isNull);
      expect(customQuickSound(null), isNull);
    });
  });

  group('table', () {
    for (final (Locale locale, String words) in <(Locale, String)>[
      (const Locale('en'), 'Wave hello'),
      (const Locale('ar'), 'سلام عليكم'),
    ]) {
      testWidgets('${locale.languageCode}: another seat\'s custom line shows '
          'in the viewer\'s language and plays its clip', (tester) async {
        final RollTrayDrive d = await _open(tester);
        final _Sounds sounds = await _mount(tester, d, locale: locale);
        // Not in this phone's view at all: the push's words are enough.
        await pushRaw(tester, d, _customEmote(1, _wave, sound: 'qc_hi'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(
            of: find.byKey(const Key('end-card-chat-1')),
            matching: find.textContaining(words),
          ),
          findsWidgets,
        );
        expect(sounds.phrases, <String>['qc_hi']);
        await releaseGame(tester, d);
      });
    }

    testWidgets('a custom line with no clip plays nothing; a custom id with '
        'no words shows nothing', (tester) async {
      final RollTrayDrive d = await _open(tester);
      final _Sounds sounds = await _mount(tester, d);
      await pushRaw(
        tester,
        d,
        _frame('emote', <String, Object?>{'seat': 1, 'emote': 'c_nowords1'}),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('end-card-chat-1')), findsNothing);
      await pushRaw(tester, d, _customEmote(1, _tea));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('end-card-chat-1')), findsOneWidget);
      expect(sounds.phrases, isEmpty);
      await releaseGame(tester, d);
    });

    testWidgets('a hidden-others switch hides custom lines too', (
      tester,
    ) async {
      final RollTrayDrive d = await _open(tester);
      await _mount(tester, d);
      await tester.tap(find.byKey(const Key('game-chat-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-chat-mute')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await pushRaw(tester, d, _customEmote(1, _wave));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('end-card-chat-1')), findsNothing);
      await releaseGame(tester, d);
    });

    testWidgets('EMOTE_UNAVAILABLE: a refusal cue and a short notice, the '
        'room stays connected and the button does not rest', (tester) async {
      final RollTrayDrive d = await _open(tester);
      final _Sounds sounds = await _mount(tester, d);
      await _answerCatalog(tester, d, _view());
      await tester.tap(find.byKey(const Key('game-chat-button')));
      await tester.pumpAndSettle();
      final int from = d.transport.sentRaw.length;
      await tester.ensureVisible(find.byKey(const Key('quick-chat-$_wave')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quick-chat-$_wave')));
      await tester.pumpAndSettle();
      final Map<String, Object?> sent = emotesSince(d.transport, from).single;
      expect(sent['d'], <String, Object?>{'emote': _wave});
      await pushRaw(
        tester,
        d,
        _error(sent['id']! as String, 'EMOTE_UNAVAILABLE'),
      );
      await tester.pump();
      expect(sounds.cues, contains(FeedbackCue.invalidTap));
      expect(
        find.text('That message is not available any more.'),
        findsOneWidget,
      );
      expect(d.controller.phase, RoomPhase.connected);
      // No rest: the chat button opens the sheet again at once.
      await tester.tap(find.byKey(const Key('game-chat-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('quick-chat-sheet')), findsOneWidget);
      await releaseGame(tester, d);
    });
  });
}
