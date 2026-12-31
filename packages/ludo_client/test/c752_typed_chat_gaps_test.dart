// Screen proof for order 752 (typed chat: no line without its controls, no
// lost draft, no silent refusal). Written from
// work/ludo/orders/752-typed-chat-gaps.md goal items 1 to 8 and sweep 55
// findings 1, 2, 3, 4, 6, 7 and 11 alone; the fix has not been read.
//
// A real GameScreen over a real RoomController on FakeTransport
// (support/end_card_chat_harness.dart); every state is a decoded wire frame
// and every cue is read from the recording feedback service. Time is the
// harness's fake clock; every wait is a bounded pump, never pumpAndSettle.
//
// The three new l10n keys do not exist on a tree without the fix, so their
// expected texts are literals taken from the order, not looked up:
//   typedChatNotSent    "Not sent. No connection, try again when you are back."
//   typedChatMutedNow   "Typing is paused for you right now."
//   typedChatReportName "Report {name}"
// and the Arabic wording from the same order. Existing strings are read
// through AppLocalizations (en).
//
// Ambiguities, reported and not invented around:
//   - item 4 says the send button shakes; the shake already in the sheet
//     wraps the text field. The test accepts a horizontal movement of either
//     the field or the send button after a failed send.
//   - item 7 "the seat empties": read literally, a name that leaves and the
//     same name that returns are two occupants, so the flag is cleared.
//   - item 8: the label is read from the Semantics node of each Report
//     button; it must contain "Report <name>".

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c468_harness.dart';
import 'support/c749_harness.dart';
import 'support/end_card_chat_harness.dart';
import 'support/roll_tray_harness.dart';

const Key _fieldKey = Key('typed-chat-field');
const Key _sendKey = Key('typed-chat-send');

// Literals from the order (keys not on the tree yet).
const String _notSentEn =
    'Not sent. No connection, try again when you are back.';
const String _mutedNowEn = 'Typing is paused for you right now.';
const String _notSentAr = 'ما انبعتت. ما في اتصال، جرّب لما يرجع.';
const String _mutedNowAr = 'الكتابة موقفة عندك هلق.';

final AppLocalizations _en = lookupAppLocalizations(const Locale('en'));

// ---------------------------------------------------------------------
// Reading and driving the screen.
// ---------------------------------------------------------------------

String _sheetText(WidgetTester tester) {
  final Finder rich = find.descendant(
    of: find.byKey(kSheetKey),
    matching: find.byType(RichText),
  );
  return <String>[
    for (final Element e in rich.evaluate())
      (e.widget as RichText).text.toPlainText(),
  ].join('\n');
}

Finder _editable() => find.descendant(
  of: find.byKey(_fieldKey),
  matching: find.byType(EditableText),
);

TextEditingController _controller(WidgetTester tester) =>
    tester.widget<EditableText>(_editable()).controller;

String _draft(WidgetTester tester) => _controller(tester).text;

bool _fieldEnabled(WidgetTester tester) {
  final Finder keyed = find.byKey(_fieldKey);
  final Finder tf = keyed.evaluate().first.widget is TextField
      ? keyed
      : find.descendant(of: keyed, matching: find.byType(TextField));
  return tester.widget<TextField>(tf).enabled != false;
}

Finder _sendButton() {
  final Finder keyed = find.byKey(_sendKey);
  final Finder inner = find.descendant(
    of: keyed,
    matching: find.byWidgetPredicate((Widget x) => x is ButtonStyleButton),
  );
  if (keyed.evaluate().isNotEmpty &&
      keyed.evaluate().first.widget is ButtonStyleButton) {
    return keyed;
  }
  return inner.evaluate().isNotEmpty ? inner : keyed;
}

bool _underMute(Element e) {
  if (e.widget.key == kMuteKey) {
    return true;
  }
  bool found = false;
  e.visitAncestorElements((Element a) {
    if (a.widget.key == kMuteKey) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

Finder _hideSwitch() => find
    .byElementPredicate(
      (Element e) => e.widget is Switch && !_underMute(e),
      description: 'a hide switch (a Switch outside quick-chat-mute)',
    )
    .first;

Future<EndGame> _game(
  WidgetTester tester,
  String name, {
  Locale locale = const Locale('en'),
  int players = 2,
  Map<int, String>? names,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'player_rules_agreed': true,
  });
  return openPlaying(
    tester,
    name,
    locale: locale,
    players: players,
    names: names,
  );
}

Future<void> _open(EndGame g) async {
  g.s.steps.add('open sheet');
  await g.tester.tap(find.byKey(kChatButtonKey));
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 400));
  expect(find.byKey(kSheetKey), findsOneWidget, reason: g.why('sheet opens'));
}

Future<void> _close(EndGame g) async {
  g.s.steps.add('close sheet by barrier');
  await g.tester.tapAt(const Offset(180, 4));
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 400));
  expect(find.byKey(kSheetKey), findsNothing, reason: g.why('sheet closes'));
}

Future<void> _type(EndGame g, String text) async {
  g.s.steps.add('type ${jsonEncode(text)}');
  await g.tester.enterText(_editable(), text);
  await g.tester.pump();
}

Future<int> _tapSend(EndGame g) async {
  final int from = g.sentCount;
  g.s.steps.add('tap send');
  await g.tester.ensureVisible(_sendButton());
  await g.tester.pump();
  await g.tester.tap(_sendButton());
  await g.tester.pump();
  await g.tester.pump();
  return from;
}

Future<void> _serverError(
  EndGame g,
  int from,
  String code, {
  Map<String, Object?> extra = const <String, Object?>{},
}) async {
  final String id = theSayId(g.drive.transport, from, g.why('say sent'));
  g.s.steps.add('server error $code $extra');
  await pushRaw(g.tester, g.drive, errorWith(re: id, code: code, extra: extra));
  await g.s.pump(const Duration(milliseconds: 100));
}

Future<void> _serverAdmit(EndGame g, int from, String text) async {
  final String id = theSayId(g.drive.transport, from, g.why('say sent'));
  g.s.steps.add('server copy of the say');
  await pushRaw(g.tester, g.drive, sayFrame(seat: g.me, text: text, re: id));
  await g.s.pump(const Duration(milliseconds: 450));
}

int _nowMs() => clock.now().millisecondsSinceEpoch;

Future<void> _seatSays(EndGame g, int seat, String text) async {
  g.s.steps.add('say seat=$seat ${jsonEncode(text)}');
  await pushRaw(g.tester, g.drive, sayFrame(seat: seat, text: text));
  await g.s.pump(const Duration(milliseconds: 100));
}

Finder _line(int seat) => find.byKey(chatLineKey(seat));

/// Lets a line's whole life (4.5 s) and any dwell pass.
Future<void> _letLinesExpire(EndGame g) => g.s.pump(
  const Duration(seconds: 7),
  step: const Duration(milliseconds: 250),
);

/// Hides [seat]'s switch row through the sheet, then closes the sheet.
Future<void> _hideViaSheet(EndGame g) async {
  await _open(g);
  await g.tester.tap(_hideSwitch());
  await g.tester.pump();
  await g.s.pump(const Duration(milliseconds: 300));
  await _close(g);
}

/// order 777: the chat-refused cue, looked up by name so the file compiles
/// before the enum value exists.
final FeedbackCue _chatRefusedCue = FeedbackCue.values.byName('chatRefused');

void main() {
  setUpAll(loadAppFonts);

  // =================================================================
  // Item 1. A typed line is drawn only while its controls exist.
  // =================================================================
  testWidgets('item 1: a typed line on screen is removed the moment the game '
      'ends', (tester) async {
    final EndGame g = await _game(tester, 'item1 on screen at game_over');
    try {
      await _seatSays(g, 1, 'abusive words');
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('fixture: the typed line is drawn while playing'),
      );
      await g.gameOver(1);
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(1),
        findsNothing,
        reason: g.why(
          'the typed line must be gone at once when the room leaves playing '
          '(its hide and report controls are unreachable on the end card)',
        ),
      );
      expect(find.textContaining('abusive words'), findsNothing);
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: a typed line that arrives after the game is never '
      'drawn', (tester) async {
    final EndGame g = await _game(tester, 'item1 say after game_over');
    try {
      await g.gameOver(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await _seatSays(g, 1, 'late abuse');
      expect(
        _line(1),
        findsNothing,
        reason: g.why('a say on the end card is not drawn'),
      );
      await _letLinesExpire(g);
      expect(find.textContaining('late abuse'), findsNothing);
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: a typed line in the rematch lobby is never drawn', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'item1 say in rematch lobby');
    try {
      await g.gameOver(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await g.rematchLobby();
      await g.s.pump(const Duration(milliseconds: 100));
      await _seatSays(g, 1, 'lobby abuse');
      expect(
        _line(1),
        findsNothing,
        reason: g.why('a say in the rematch lobby is not drawn'),
      );
      await _letLinesExpire(g);
      expect(find.textContaining('lobby abuse'), findsNothing);
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: a typed line waiting for the dwell never appears after '
      'the game ends', (tester) async {
    final EndGame g = await _game(tester, 'item1 waiting line at game_over');
    try {
      await _seatSays(g, 1, 'first typed');
      await _seatSays(g, 1, 'second typed');
      await g.gameOver(1);
      await g.s.pump(const Duration(milliseconds: 300));
      expect(
        find.textContaining('typed'),
        findsNothing,
        reason: g.why('the shown typed line is gone right after game_over'),
      );
      // The dwell is 1.2 s: the waiting line would surface inside 2.5 s.
      await g.s.pump(
        const Duration(milliseconds: 2500),
        step: const Duration(milliseconds: 100),
      );
      expect(
        find.textContaining('typed'),
        findsNothing,
        reason: g.why(
          'the waiting typed line must not surface on the end card',
        ),
      );
      expect(_line(1), findsNothing);
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: a spectator (no seat) is never shown a typed line', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final EndGame g = await openSpectator(tester, 'item1 spectator');
    try {
      await _seatSays(g, 1, 'spectator sees abuse');
      expect(
        _line(1),
        findsNothing,
        reason: g.why('no seat means no chat button, so no typed line'),
      );
      expect(find.textContaining('spectator sees abuse'), findsNothing);
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: a typed line in the first lobby is never drawn', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final EndGame g = await openFirstLobby(tester, 'item1 first lobby');
    try {
      await _seatSays(g, 1, 'lobby talk');
      expect(
        _line(1),
        findsNothing,
        reason: g.why('room not in play: no chat button, no typed line'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 1: quick messages after the game are unchanged', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'item1 emote after game_over');
    try {
      await g.gameOver(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await g.emote(1, 'good_game');
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('a quick phrase still draws on the end card'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 2. The draft survives the sheet.
  // =================================================================
  testWidgets('item 2: the draft is back, cursor at its end, after my turn '
      'closed the sheet', (tester) async {
    final EndGame g = await _game(tester, 'item2 turn closes the sheet');
    try {
      await _open(g);
      await _type(g, 'half typed line');
      await g.s.push('turn', turnFrame(0));
      await g.s.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(kSheetKey),
        findsNothing,
        reason: g.why('fixture: my turn closes the sheet'),
      );
      await _open(g);
      expect(
        _draft(tester),
        'half typed line',
        reason: g.why('the typed text must survive the close'),
      );
      final TextSelection sel = _controller(tester).selection;
      expect(
        sel.isCollapsed && sel.baseOffset == 'half typed line'.length,
        isTrue,
        reason: g.why('cursor at the end of the draft, got $sel'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 2: the draft is back after a plain close (barrier)', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'item2 barrier close');
    try {
      await _open(g);
      await _type(g, 'unsent words');
      await _close(g);
      await _open(g);
      expect(
        _draft(tester),
        'unsent words',
        reason: g.why('reopening shows the same text'),
      );
      final TextSelection sel = _controller(tester).selection;
      expect(
        sel.isCollapsed && sel.baseOffset == 'unsent words'.length,
        isTrue,
        reason: g.why('cursor at the end, got $sel'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 2: the draft is cleared when a line is admitted', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'item2 admitted clears');
    try {
      await _open(g);
      await _type(g, 'sent line');
      final int from = await _tapSend(g);
      await _close(g);
      await _serverAdmit(g, from, 'sent line');
      await _open(g);
      expect(
        _draft(tester),
        '',
        reason: g.why('admitted: the draft is gone, not restored'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 2: the draft is cleared when the screen is disposed', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'item2 screen disposed');
    try {
      await _open(g);
      await _type(g, 'old screen draft');
      await _close(g);
      await g.tester.pumpWidget(const SizedBox.shrink());
      await g.tester.pump();
      await mountGame(g.tester, g.drive);
      await _open(g);
      expect(
        _draft(tester),
        '',
        reason: g.why('a fresh screen starts with an empty field'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 2: the draft is held in memory only, never written to '
      'preferences', (tester) async {
    final EndGame g = await _game(tester, 'item2 not on disk');
    try {
      await _open(g);
      await _type(g, 'secretdraft77');
      await g.s.push('turn', turnFrame(0));
      await g.s.pump(const Duration(milliseconds: 400));
      await _open(g);
      expect(
        _draft(tester),
        'secretdraft77',
        reason: g.why('fixture: draft restored'),
      );
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      for (final String key in prefs.getKeys()) {
        expect(
          '$key=${prefs.get(key)}'.contains('secretdraft77'),
          isFalse,
          reason: g.why('the draft was written to preferences under $key'),
        );
      }
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 3. A result that lands after the sheet closed still gets its cue.
  // =================================================================
  // Sends 'zzqx', then closes the sheet before the server answers.
  Future<(EndGame, int)> sentAndClosed(
    WidgetTester tester,
    String name, {
    required bool byTurn,
  }) async {
    final EndGame g = await _game(tester, name);
    await _open(g);
    await _type(g, 'zzqx');
    final int from = await _tapSend(g);
    if (byTurn) {
      await g.s.push('turn', turnFrame(0));
      await g.s.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(kSheetKey),
        findsNothing,
        reason: g.why('fixture: my turn closed the sheet'),
      );
    } else {
      await _close(g);
    }
    return (g, from);
  }

  for (final bool byTurn in const <bool>[false, true]) {
    final String how = byTurn ? 'turn start' : 'barrier';

    testWidgets('item 3: admitted after the sheet closed ($how) plays tap '
        'once and rests the field', (tester) async {
      final (EndGame g, int from) = await sentAndClosed(
        tester,
        'item3 admitted $how',
        byTurn: byTurn,
      );
      try {
        final int tapBefore = g.s.count(FeedbackCue.tap);
        await _serverAdmit(g, from, 'zzqx');
        expect(
          g.s.count(FeedbackCue.tap) - tapBefore,
          1,
          reason: g.why('the admitted cue (tap) fires with the sheet gone'),
        );
        await _open(g);
        expect(
          RegExp(r'Next message in \d+ s').hasMatch(_sheetText(tester)),
          isTrue,
          reason: g.why(
            'state applied: rest line, sheet says ${_sheetText(tester)}',
          ),
        );
      } finally {
        await g.done();
      }
    });

    testWidgets('item 3: muted after the sheet closed ($how) plays chatRefused '
        'once and locks the field', (tester) async {
      final (EndGame g, int from) = await sentAndClosed(
        tester,
        'item3 muted $how',
        byTurn: byTurn,
      );
      try {
        final int before = g.s.count(_chatRefusedCue);
        final int noMoveBefore = g.s.count(FeedbackCue.noMove);
        await _serverError(
          g,
          from,
          'CHAT_BLOCKED',
          extra: <String, Object?>{
            'state': 'muted',
            'until': _nowMs() + 600000,
          },
        );
        expect(
          g.s.count(_chatRefusedCue) - before,
          1,
          reason: g.why(
            'the refused cue (chatRefused) fires with the sheet gone',
          ),
        );
        expect(
          g.s.count(FeedbackCue.noMove) - noMoveBefore,
          0,
          reason: g.why('noMove must not fire for a muted chat line'),
        );
        await _open(g);
        expect(
          _sheetText(tester),
          contains('Typing is off until'),
          reason: g.why('state applied: the mute shows on reopen'),
        );
      } finally {
        await g.done();
      }
    });

    testWidgets('item 3: unavailable after the sheet closed ($how) plays '
        'invalidTap once', (tester) async {
      final (EndGame g, int from) = await sentAndClosed(
        tester,
        'item3 unavailable $how',
        byTurn: byTurn,
      );
      try {
        final int before = g.s.count(FeedbackCue.invalidTap);
        await _serverError(g, from, 'CHAT_UNAVAILABLE');
        expect(
          g.s.count(FeedbackCue.invalidTap) - before,
          1,
          reason: g.why('the unavailable cue (invalidTap) fires, sheet gone'),
        );
      } finally {
        await g.done();
      }
    });
  }

  // =================================================================
  // Item 4. A failed send is never silent.
  // =================================================================
  // A connection that drops closes the sheet at once (the screen's own
  // connection-lost handling), so a failed send that the player can still see
  // is the one that times out: the request goes out, no reply comes, and the
  // connection's 10 s request timeout turns it into SayKind.failed.
  Future<EndGame> sendThatTimesOut(
    WidgetTester tester,
    String name, {
    Locale locale = const Locale('en'),
  }) async {
    final EndGame g = await _game(tester, name, locale: locale);
    await _open(g);
    await _type(g, 'keep this draft');
    await _tapSend(g);
    await g.s.pump(
      const Duration(milliseconds: 9800),
      step: const Duration(milliseconds: 200),
    );
    expect(
      find.byKey(kSheetKey),
      findsOneWidget,
      reason: g.why('fixture: the sheet is still open before the timeout'),
    );
    expect(
      _sheetText(tester),
      isNot(contains(_notSentEn)),
      reason: g.why('fixture: no failure line before the timeout'),
    );
    return g;
  }

  testWidgets('item 4: a send that fails says so, plays invalidTap, shakes '
      'and keeps the draft', (tester) async {
    final EndGame g = await sendThatTimesOut(tester, 'item4 timeout en');
    try {
      final Rect fieldRest = tester.getRect(find.byKey(_fieldKey));
      final Rect sendRest = tester.getRect(find.byKey(_sendKey));
      final int before = g.s.count(FeedbackCue.invalidTap);
      double widest = 0;
      for (int i = 0; i < 60; i++) {
        await g.tester.pump(const Duration(milliseconds: 16));
        g.s.clockMs += 16;
        if (find.byKey(_fieldKey).evaluate().isEmpty) {
          break;
        }
        final double a =
            (tester.getRect(find.byKey(_fieldKey)).left - fieldRest.left).abs();
        final double b =
            (tester.getRect(find.byKey(_sendKey)).left - sendRest.left).abs();
        widest = <double>[
          widest,
          a,
          b,
        ].reduce((double x, double y) => x > y ? x : y);
      }
      expect(
        _sheetText(tester),
        contains(_notSentEn),
        reason: g.why('the status slot says the line was not sent'),
      );
      expect(
        g.s.count(FeedbackCue.invalidTap) - before,
        1,
        reason: g.why('a failed send plays invalidTap exactly once'),
      );
      expect(
        widest > 0.5,
        isTrue,
        reason: g.why(
          'the field or send button shakes after a failed send; widest '
          'horizontal move was $widest dp',
        ),
      );
      expect(
        _draft(tester),
        'keep this draft',
        reason: g.why('the draft is kept'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 4: the failure line is Arabic in ar', (tester) async {
    final EndGame g = await sendThatTimesOut(
      tester,
      'item4 timeout ar',
      locale: const Locale('ar'),
    );
    try {
      await g.s.pump(const Duration(milliseconds: 700));
      expect(
        _sheetText(tester),
        contains(_notSentAr),
        reason: g.why('Syrian Arabic failure line from the order'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 4: after a failed send the field is not locked and a '
      'second failed send is felt again', (tester) async {
    final EndGame g = await sendThatTimesOut(tester, 'item4 retry');
    try {
      await g.s.pump(const Duration(milliseconds: 700));
      expect(
        _sheetText(tester),
        contains(_notSentEn),
        reason: g.why('fixture: line shown after the first failed send'),
      );
      expect(
        _fieldEnabled(tester),
        isTrue,
        reason: g.why('the field is not locked by a failed send'),
      );
      final int before = g.s.count(FeedbackCue.invalidTap);
      await _tapSend(g);
      await g.s.pump(
        const Duration(milliseconds: 10700),
        step: const Duration(milliseconds: 200),
      );
      expect(
        g.s.count(FeedbackCue.invalidTap) - before,
        1,
        reason: g.why('a second failed send is again felt, not silent'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 5. A mute the device clock disagrees with is never silent.
  // =================================================================
  for (final String code in const <String>['CHAT_BLOCKED', 'CHAT_MUTED']) {
    for (final String untilKind in const <String>['null', 'past']) {
      testWidgets('item 5: $code state muted with until $untilKind shows the '
          'paused line, plays chatRefused, leaves the field enabled', (
        tester,
      ) async {
        final EndGame g = await _game(tester, 'item5 $code until $untilKind');
        try {
          await _open(g);
          await _type(g, 'zzqx');
          final int from = await _tapSend(g);
          final int before = g.s.count(_chatRefusedCue);
          final int noMoveBefore = g.s.count(FeedbackCue.noMove);
          await _serverError(
            g,
            from,
            code,
            extra: <String, Object?>{
              'state': 'muted',
              'until': untilKind == 'null' ? null : _nowMs() - 60000,
            },
          );
          await g.s.pump(const Duration(milliseconds: 300));
          expect(
            _sheetText(tester),
            contains(_mutedNowEn),
            reason: g.why('the status slot says typing is paused'),
          );
          expect(
            g.s.count(_chatRefusedCue) - before,
            1,
            reason: g.why('the refused cue (chatRefused) plays once'),
          );
          expect(
            g.s.count(FeedbackCue.noMove) - noMoveBefore,
            0,
            reason: g.why('noMove must not fire for a muted chat line'),
          );
          expect(
            _fieldEnabled(tester),
            isTrue,
            reason: g.why('a past or missing until must not lock the field'),
          );
          expect(_draft(tester), 'zzqx', reason: g.why('the draft is kept'));
        } finally {
          await g.done();
        }
      });
    }
  }

  testWidgets('item 5: a mute with a future until shows the until line and '
      'not the paused line', (tester) async {
    final EndGame g = await _game(tester, 'item5 future until');
    try {
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'muted', 'until': _nowMs() + 600000},
      );
      expect(_sheetText(tester), contains('Typing is off until'));
      expect(
        _sheetText(tester),
        isNot(contains(_mutedNowEn)),
        reason: g.why('a real mute keeps its own countdown line'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 5: the paused line is Arabic in ar', (tester) async {
    final EndGame g = await _game(
      tester,
      'item5 ar',
      locale: const Locale('ar'),
    );
    try {
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'muted', 'until': null},
      );
      expect(
        _sheetText(tester),
        contains(_mutedNowAr),
        reason: g.why('Syrian Arabic paused line from the order'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 6. "Hide <name>" hides that player's quick messages too.
  // =================================================================
  testWidgets('item 6: a hidden seat draws no quick-phrase bubble, others '
      'do, unhide brings it back', (tester) async {
    final EndGame g = await _game(tester, 'item6 hide quick', players: 3);
    try {
      await g.emote(1, 'hi');
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('fixture: an unhidden seat draws its quick message'),
      );
      await _letLinesExpire(g);
      await _seatSays(g, 1, 'typed once');
      await _letLinesExpire(g);
      await _hideViaSheet(g);
      await g.emote(1, 'good_game');
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(1),
        findsNothing,
        reason: g.why('Hide Bob hides his quick messages as well'),
      );
      await g.emote(2, 'hi');
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(2),
        findsOneWidget,
        reason: g.why('another seat is unaffected'),
      );
      await _letLinesExpire(g);
      await _open(g);
      expect(
        find.text(_en.typedChatHide('Bob')),
        findsOneWidget,
        reason: g.why('the label stays "Hide Bob"'),
      );
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 300));
      await _close(g);
      await g.emote(1, 'ha_ha');
      await g.s.pump(const Duration(milliseconds: 100));
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('unhidden, his quick message shows again'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 7. Hide follows the person, not the seat number.
  // =================================================================
  testWidgets('item 7: when a hidden player leaves and another joins the seat, '
      'the newcomer is heard', (tester) async {
    final EndGame g = await _game(tester, 'item7 leave and join', players: 3);
    try {
      await _seatSays(g, 1, 'before');
      await _letLinesExpire(g);
      await _hideViaSheet(g);
      await g.playerLeft(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await g.s.push('player_joined', <String, Object?>{
        'seat': 1,
        'name': 'Dina',
      });
      await g.s.pump(const Duration(milliseconds: 100));
      await _seatSays(g, 1, 'hello from the new player');
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('Dina sits in seat 1; Bob\'s hide flag must not apply'),
      );
      await _letLinesExpire(g);
      await _open(g);
      expect(find.text(_en.typedChatHide('Dina')), findsOneWidget);
      expect(
        tester.widget<Switch>(_hideSwitch()).value,
        isFalse,
        reason: g.why('Dina\'s hide switch starts off'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 7: a different name in a hidden seat (room snapshot) is '
      'heard', (tester) async {
    final EndGame g = await _game(tester, 'item7 renamed seat', players: 3);
    try {
      await _seatSays(g, 1, 'before');
      await _letLinesExpire(g);
      await _hideViaSheet(g);
      g.seats = namedSeats(3, 0, names: <int, String>{1: 'Dina'});
      await g.s.push(
        'room',
        endRoomData(
          state: 'PLAYING',
          seats: g.seats,
          players: 3,
          gameId: g.gameId,
          turn: awaitRollTurn(1),
        ),
      );
      await g.s.pump(const Duration(milliseconds: 100));
      await _seatSays(g, 1, 'hello from the new name');
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('a different name in seat 1 clears the hide flag'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 7: a seat that empties clears its hide flag, even for the '
      'same name returning', (tester) async {
    final EndGame g = await _game(
      tester,
      'item7 empties then returns',
      players: 3,
    );
    try {
      await _seatSays(g, 1, 'before');
      await _letLinesExpire(g);
      await _hideViaSheet(g);
      await g.playerLeft(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await g.s.push('player_joined', <String, Object?>{
        'seat': 1,
        'name': 'Bob',
      });
      await g.s.pump(const Duration(milliseconds: 100));
      await _seatSays(g, 1, 'back again');
      expect(
        _line(1),
        findsOneWidget,
        reason: g.why('the seat emptied, so the flag was cleared'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('item 7: a seat with no name has no hide row and no Report '
      'button', (tester) async {
    final EndGame g = await _game(tester, 'item7 empty seat rows', players: 3);
    try {
      await _seatSays(g, 1, 'Bob typed');
      await _letLinesExpire(g);
      await _seatSays(g, 2, 'Cara typed');
      await _letLinesExpire(g);
      await g.playerLeft(1);
      await g.s.pump(const Duration(milliseconds: 100));
      await _open(g);
      expect(
        find.text(_en.typedChatHide('Cara')),
        findsOneWidget,
        reason: g.why('fixture: the seated typist keeps her row'),
      );
      expect(
        find.text(_en.typedChatHide('')),
        findsNothing,
        reason: g.why('no "Hide " with nothing after it for the empty seat'),
      );
      expect(
        find.text(_en.typedChatReport),
        findsOneWidget,
        reason: g.why('one Report button (Cara), none for the empty seat'),
      );
      expect(
        find
            .byWidgetPredicate((Widget w) => w is Switch && w.key != kMuteKey)
            .evaluate()
            .where((Element e) => !_underMute(e))
            .length,
        1,
        reason: g.why('one hide switch only'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // Item 8. Report says whom.
  // =================================================================
  testWidgets('item 8: every Report button carries "Report <name>" as its '
      'accessible label', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final EndGame g = await _game(
      tester,
      'item8 labels en',
      players: 3,
      names: <int, String>{1: 'Karim'},
    );
    try {
      await _seatSays(g, 1, 'one');
      await _letLinesExpire(g);
      await _seatSays(g, 2, 'two');
      await _letLinesExpire(g);
      await _open(g);
      final Finder buttons = find.widgetWithText(
        TextButton,
        _en.typedChatReport,
      );
      expect(
        buttons,
        findsNWidgets(2),
        reason: g.why('fixture: two Report buttons (visible text may stay)'),
      );
      final List<String> labels = <String>[
        for (int i = 0; i < 2; i++) tester.getSemantics(buttons.at(i)).label,
      ];
      expect(
        labels.any((String l) => l.contains('Report Karim')),
        isTrue,
        reason: g.why('a button labelled "Report Karim", labels: $labels'),
      );
      expect(
        labels.any((String l) => l.contains('Report Cara')),
        isTrue,
        reason: g.why('a button labelled "Report Cara", labels: $labels'),
      );
    } finally {
      await g.done();
      handle.dispose();
    }
  });

  testWidgets('item 8: the label is Arabic in ar', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final EndGame g = await _game(
      tester,
      'item8 labels ar',
      locale: const Locale('ar'),
      names: <int, String>{1: 'Karim'},
    );
    try {
      await _seatSays(g, 1, 'one');
      await _letLinesExpire(g);
      await _open(g);
      final Finder buttons = find.byWidgetPredicate(
        (Widget w) =>
            w is TextButton &&
            (w.key is ValueKey<String>) &&
            (w.key! as ValueKey<String>).value.startsWith('typed-chat-report'),
      );
      expect(
        buttons,
        findsOneWidget,
        reason: g.why('fixture: one Report button (found by its key)'),
      );
      final String label = tester.getSemantics(buttons).label;
      expect(
        label,
        contains('بلّغ عن Karim'),
        reason: g.why('Syrian Arabic label from the order, got "$label"'),
      );
    } finally {
      await g.done();
      handle.dispose();
    }
  });
}
