// Order X305, client half, docs/PROTOCOL.md section 50.8: the "Suggest a
// message" chip at the end of the quick messages sheet and the small form it
// opens. The flow, the 40 code point limit, every answer's message in
// English and Arabic, right to left, and what TalkBack reads.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/net/quick_catalog.dart';
import 'package:ludo_client/src/quick_chat.dart';
import 'package:ludo_client/src/quick_suggest.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

const Key _chip = Key('quick-suggest-chip');
const Key _dialog = Key('quick-suggest-dialog');
const Key _field = Key('quick-suggest-field');
const Key _send = Key('quick-suggest-send');
const Key _close = Key('quick-suggest-close');

/// The sheet over a bare screen, with [onSuggest] answering every send.
Future<List<String>> _openSheet(
  WidgetTester tester, {
  Future<SuggestOutcome> Function(String text)? onSuggest,
  Locale locale = const Locale('en'),
}) async {
  final List<String> asked = <String>[];
  await tester.pumpWidget(
    rollTrayHarness(
      FeedbackScope(
        settings: FeedbackSettings.forTest(),
        service: RecordingFeedback(),
        child: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('open'),
                onPressed: () => showQuickChatSheet(
                  context,
                  onPick: (_) {},
                  muted: ValueNotifier<bool>(false),
                  onSuggest: onSuggest == null
                      ? null
                      : (String text) {
                          asked.add(text);
                          return onSuggest(text);
                        },
                ),
                child: const SizedBox(width: 40, height: 40),
              ),
            ),
          ),
        ),
      ),
      locale: locale,
    ),
  );
  await tester.tap(find.byKey(const Key('open')));
  await tester.pumpAndSettle();
  return asked;
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(_chip));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(_chip));
  await tester.pumpAndSettle();
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(_field), text);
  await tester.pump();
}

String _counter(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(
        of: find.byKey(const Key('quick-suggest-counter')),
        matching: find.byType(Text),
      ),
    )
    .last
    .data!;

bool _sendEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(_send)).onPressed != null;

/// Every answer a send can get, with its English and Arabic message.
final List<(String, SuggestOutcome, String, String)> _answers =
    <(String, SuggestOutcome, String, String)>[
      (
        'sent',
        const SuggestOutcome(kind: SuggestKind.sent),
        'Thanks. Your suggestion was sent.',
        'شكراً. انبعت اقتراحك.',
      ),
      (
        'limit with a wait',
        const SuggestOutcome(kind: SuggestKind.limit, retryMs: 3900000),
        'You have sent 3 suggestions today. You can send another in 1 h 5 min.',
        'بعتت 3 اقتراحات اليوم. فيك تبعت غيره بعد 1 س 5 د.',
      ),
      (
        'limit under an hour',
        const SuggestOutcome(kind: SuggestKind.limit, retryMs: 61000),
        'You have sent 3 suggestions today. You can send another in 2 min.',
        'بعتت 3 اقتراحات اليوم. فيك تبعت غيره بعد 2 د.',
      ),
      (
        'limit, list full',
        const SuggestOutcome(kind: SuggestKind.limit),
        'Plenty of suggestions are waiting to be read. Try again later.',
        'في اقتراحات كتير ناطرة تنقرا. جرّب بعدين.',
      ),
      (
        'refused',
        const SuggestOutcome(kind: SuggestKind.refused),
        "That message can't be suggested. Keep it friendly.",
        'ما فيك تقترح هالرسالة. خلّيها لطيفة.',
      ),
      (
        'unavailable',
        const SuggestOutcome(kind: SuggestKind.unavailable),
        'Suggestions are not being taken right now.',
        'الاقتراحات موقفة هلق.',
      ),
      (
        'muted',
        const SuggestOutcome(kind: SuggestKind.muted),
        'Typing is paused for you, and so are suggestions.',
        'الكتابة موقفة عندك، والاقتراحات كمان.',
      ),
      (
        'failed',
        const SuggestOutcome(kind: SuggestKind.failed),
        'Not sent. No connection, try again when you are back.',
        'ما انبعتت. ما في اتصال، جرّب لما يرجع.',
      ),
    ];

void main() {
  testWidgets('the chip is the last one, and only when suggesting is '
      'offered', (tester) async {
    await _openSheet(tester);
    expect(find.byKey(_chip), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await _openSheet(
      tester,
      onSuggest: (_) async => const SuggestOutcome(kind: SuggestKind.sent),
    );
    expect(find.byKey(_chip), findsOneWidget);
    final Wrap wrap = tester.widget<Wrap>(
      find.ancestor(of: find.byKey(_chip), matching: find.byType(Wrap)),
    );
    expect(wrap.children.last.key, _chip);
    expect(find.text('Suggest a message'), findsOneWidget);
  });

  testWidgets('the chip closes the sheet and opens the form; a line goes '
      'out trimmed by the caller and the form says thanks', (tester) async {
    final Completer<SuggestOutcome> answer = Completer<SuggestOutcome>();
    final List<String> asked = await _openSheet(
      tester,
      onSuggest: (_) => answer.future,
    );
    await _openDialog(tester);
    expect(find.byKey(const Key('quick-chat-sheet')), findsNothing);
    expect(find.byKey(_dialog), findsOneWidget);
    expect(find.text('Suggest a quick message'), findsOneWidget);
    expect(_counter(tester), '0/40');
    expect(_sendEnabled(tester), isFalse, reason: 'nothing typed yet');
    await _type(tester, 'Well played');
    expect(_counter(tester), '11/40');
    expect(_sendEnabled(tester), isTrue);
    await tester.tap(find.byKey(_send));
    await tester.pump();
    expect(asked, <String>['Well played']);
    expect(_sendEnabled(tester), isFalse, reason: 'one send at a time');
    answer.complete(const SuggestOutcome(kind: SuggestKind.sent));
    await tester.pumpAndSettle();
    expect(find.text('Thanks. Your suggestion was sent.'), findsOneWidget);
    expect(find.byKey(_send), findsNothing, reason: 'done: only Close');
    await tester.tap(find.byKey(_close));
    await tester.pumpAndSettle();
    expect(find.byKey(_dialog), findsNothing);
  });

  testWidgets('40 code points is the most: 41 turns the counter red and '
      'stops the send; spaces are folded before counting', (tester) async {
    final List<String> asked = await _openSheet(
      tester,
      onSuggest: (_) async => const SuggestOutcome(kind: SuggestKind.sent),
    );
    await _openDialog(tester);
    await _type(tester, 'a' * 40);
    expect(_counter(tester), '40/40');
    expect(find.text('Use 1 to 40 plain characters.'), findsNothing);
    expect(_sendEnabled(tester), isTrue);
    await _type(tester, 'a' * 41);
    expect(_counter(tester), '41/40');
    expect(find.text('Use 1 to 40 plain characters.'), findsOneWidget);
    expect(_sendEnabled(tester), isFalse);
    // Emoji are one code point each.
    await _type(tester, '\u{1F600}' * 40);
    expect(_counter(tester), '40/40');
    expect(_sendEnabled(tester), isTrue);
    // Runs of spaces count as one, as the server folds them.
    await _type(tester, '  ${'b' * 20}     ${'c' * 19}  ');
    expect(_counter(tester), '40/40');
    expect(_sendEnabled(tester), isTrue);
    await _type(tester, '    ');
    expect(_sendEnabled(tester), isFalse);
    expect(asked, isEmpty);
    expect(normalizeSuggestText('a' * 41), isNull);
    expect(normalizeSuggestText('  x  y '), 'x y');
  });

  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    for (final (String name, SuggestOutcome outcome, String en, String ar)
        in _answers) {
      testWidgets('${locale.languageCode}: $name shows its message as a '
          'live region', (tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await _openSheet(
          tester,
          locale: locale,
          onSuggest: (_) async => outcome,
        );
        await _openDialog(tester);
        await _type(tester, 'Yalla');
        await tester.tap(find.byKey(_send));
        await tester.pumpAndSettle();
        final String want = locale.languageCode == 'ar' ? ar : en;
        expect(find.text(want), findsOneWidget);
        final Finder status = find.byKey(
          Key('quick-suggest-status-${outcome.kind.name}'),
        );
        expect(status, findsOneWidget);
        final Semantics live = tester.widget<Semantics>(
          find.ancestor(of: status, matching: find.byType(Semantics)).first,
        );
        expect(live.properties.liveRegion, isTrue);
        if (outcome.kind != SuggestKind.sent) {
          // A refusal leaves the text to edit; an edit takes it down.
          await _type(tester, 'Yalla yalla');
          expect(find.text(want), findsNothing);
        }
        handle.dispose();
      });
    }
  }

  testWidgets('Arabic: right to left, Close on the right and Send on the '
      'left; English the other way', (tester) async {
    for (final Locale locale in const <Locale>[Locale('ar'), Locale('en')]) {
      await _openSheet(
        tester,
        locale: locale,
        onSuggest: (_) async => const SuggestOutcome(kind: SuggestKind.sent),
      );
      await _openDialog(tester);
      final bool rtl = locale.languageCode == 'ar';
      expect(
        Directionality.of(tester.element(find.byKey(_field))),
        rtl ? TextDirection.rtl : TextDirection.ltr,
      );
      expect(
        find.text(rtl ? 'اقترح رسالة سريعة' : 'Suggest a quick message'),
        findsOneWidget,
      );
      final double close = tester.getCenter(find.byKey(_close)).dx;
      final double send = tester.getCenter(find.byKey(_send)).dx;
      expect(close > send, rtl, reason: '${locale.languageCode}: buttons');
      await tester.tap(find.byKey(_close));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('TalkBack: the chip is a button with a label and a hint; the '
      'title is a header', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await _openSheet(
      tester,
      onSuggest: (_) async => const SuggestOutcome(kind: SuggestKind.sent),
    );
    await tester.ensureVisible(find.byKey(_chip));
    await tester.pumpAndSettle();
    final SemanticsNode chip = tester.getSemantics(find.byKey(_chip));
    expect(chip.label, 'Suggest a message');
    expect(chip.hint, 'Opens a short form');
    expect(chip.flagsCollection.isButton, isTrue);
    expect(chip.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(tester.getSize(find.byKey(_chip)).height, greaterThanOrEqualTo(48));
    await _openDialog(tester);
    expect(
      tester.getSemantics(find.text('Suggest a quick message')),
      matchesSemantics(label: 'Suggest a quick message', isHeader: true),
    );
    handle.dispose();
  });

  test('the wait is whole minutes, rounded up', () {
    final AppLocalizations en = lookupAppLocalizations(const Locale('en'));
    final AppLocalizations ar = lookupAppLocalizations(const Locale('ar'));
    expect(quickSuggestWaitText(en, 1), '1 min');
    expect(quickSuggestWaitText(en, 60000), '1 min');
    expect(quickSuggestWaitText(en, 60001), '2 min');
    expect(quickSuggestWaitText(en, 3599999), '1 h 0 min');
    expect(quickSuggestWaitText(en, 3540000), '59 min');
    expect(quickSuggestWaitText(en, 86400000), '24 h 0 min');
    expect(quickSuggestWaitText(ar, 3900000), '1 س 5 د');
  });

  group('on the table', () {
    Future<RollTrayDrive> mount(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      phoneSurface(tester);
      final RollTrayDrive d = await connectPlaying(
        tester,
        turn: awaitRollTurn(0),
        seats: <Map<String, Object?>>[
          seatJson(0, name: 'Sam'),
          seatJson(1, name: 'Bob'),
        ],
      );
      await tester.pumpWidget(
        rollTrayHarness(
          FeedbackScope(
            settings: FeedbackSettings.forTest(),
            service: d.feedback,
            child: GameScreen(controller: d.controller),
          ),
          disableAnimations: true,
        ),
      );
      await tester.pump();
      await tester.pump();
      return d;
    }

    testWidgets('a seated player finds the chip in the sheet and the line '
        'goes out as suggest_quick {text}', (tester) async {
      final RollTrayDrive d = await mount(tester);
      await tester.tap(find.byKey(const Key('game-chat-button')));
      await tester.pumpAndSettle();
      await _openDialog(tester);
      await _type(tester, '  Nice   one ');
      final int from = d.transport.sentRaw.length;
      await tester.tap(find.byKey(_send));
      await tester.pump();
      final List<Map<String, Object?>> sent = <Map<String, Object?>>[
        for (final String text in d.transport.sentRaw.skip(from))
          if (frameType(text) == 'suggest_quick') decodeFrame(text),
      ];
      expect(sent, hasLength(1));
      expect(sent.single['d'], <String, Object?>{'text': 'Nice one'});
      d.transport.pushText(
        jsonEncode(<String, Object?>{
          'v': 1,
          't': 'suggest_quick',
          'id': 'x305-suggest-reply',
          're': sent.single['id'],
          'd': <String, Object?>{},
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('Thanks. Your suggestion was sent.'), findsOneWidget);
      await tester.tap(find.byKey(_close));
      await tester.pumpAndSettle();
      await releaseGame(tester, d);
    });
  });
}
