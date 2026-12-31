// Screen proof for order 749 (X249 typed chat, client half): the quick-chat
// sheet's typed line, every server answer shown and felt, the received bubble,
// hide and report. Written from work/ludo/orders/749-x249-typed-chat-client.md
// and docs/PROTOCOL.md section 42 alone; the implementation has not been
// read. The file does not compile on a tree without lib/src/typed_chat.dart
// and the sheet changes; that is the expected failing arm until integration.
//
// A real GameScreen over a real RoomController on FakeTransport
// (support/end_card_chat_harness.dart), every state a decoded wire frame.
// Time is the harness's fake clock (Scn.pump); `until` is built from
// clock.now(), the clock flutter_test moves.
//
// Symbols and keys assumed beyond the fixed interfaces (order text names them
// in prose, not as identifiers):
//   - keys `typed-chat-field` and `typed-chat-send` (named by the order);
//     either may sit on the widget itself or on a wrapper around the
//     TextField / the button.
//   - visible English strings quoted in the order: "Type a message", "N/80",
//     "Next message in N s", the warned banner, "Typing is off until",
//     "Typing is off for you. Quick messages still work.", "Typing is not
//     available right now.", "Hide <name>" and "Report".
//   - the received line is the header line key `end-card-chat-<seat>` that
//     quick messages already use.
//   - Arabic is asserted by script and direction only: the exact Syrian
//     wording is the author's.
//
// Ambiguities, reported and not invented around:
//   - after `failed` the sheet may stay open or close; the draft is read from
//     the field when open and after reopening otherwise.
//   - the keyboard action is tried as send, then done, then go.
//   - state off is held for the session of the room screen; "client reads it
//     each open" gives no other source and is not asserted beyond that.
//   - no cue is asserted for unavailable or for off.

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/feedback.dart';
import 'package:ludo_client/src/quick_chat.dart' show kQuickChatIds;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c749_harness.dart';
import 'support/end_card_chat_harness.dart';
import 'support/roll_tray_harness.dart';

const Key _fieldKey = Key('typed-chat-field');
const Key _sendKey = Key('typed-chat-send');

const String _warnedEn =
    "That message can't be sent. Keep it friendly. Next time you are muted "
    'for 10 minutes.';
const String _offEn = 'Typing is off for you. Quick messages still work.';
const String _unavailableEn = 'Typing is not available right now.';
const String _hintEn = 'Type a message';

final RegExp _arabic = RegExp(r'[\u0600-\u06FF]');
final RegExp _digits = RegExp(r'[0-9\u0660-\u0669]+');

// ---------------------------------------------------------------------
// Reading the screen.
// ---------------------------------------------------------------------

/// Every painted string under the open sheet, joined, with the typographic
/// apostrophe folded to ASCII. The text in the field itself is not included.
String _sheetText(WidgetTester tester) {
  final Finder rich = find.descendant(
    of: find.byKey(kSheetKey),
    matching: find.byType(RichText),
  );
  return <String>[
    for (final Element e in rich.evaluate())
      (e.widget as RichText).text.toPlainText(),
  ].join('\n').replaceAll(String.fromCharCode(0x2019), "'");
}

Finder _editable() => find.descendant(
  of: find.byKey(_fieldKey),
  matching: find.byType(EditableText),
);

Finder _textField() {
  final Finder keyed = find.byKey(_fieldKey);
  return keyed.evaluate().isNotEmpty &&
          keyed.evaluate().first.widget is TextField
      ? keyed
      : find.descendant(of: keyed, matching: find.byType(TextField));
}

String _draft(WidgetTester tester) =>
    tester.widget<EditableText>(_editable()).controller.text;

bool _fieldEnabled(WidgetTester tester) =>
    tester.widget<TextField>(_textField()).enabled != false;

Finder _sendButton() {
  final Finder keyed = find.byKey(_sendKey);
  if (keyed.evaluate().isEmpty) {
    return keyed;
  }
  final Widget w = keyed.evaluate().first.widget;
  if (w is ButtonStyleButton) {
    return keyed;
  }
  final Finder inner = find.descendant(
    of: keyed,
    matching: find.byWidgetPredicate((Widget x) => x is ButtonStyleButton),
  );
  return inner.evaluate().isNotEmpty ? inner : keyed;
}

bool _sendEnabled(WidgetTester tester) {
  final Widget w = tester.widget(_sendButton());
  if (w is IconButton) {
    return w.onPressed != null;
  }
  if (w is ButtonStyleButton) {
    return w.onPressed != null;
  }
  fail('typed-chat-send is a ${w.runtimeType}; expected an IconButton');
}

/// The "N/80" counter's Text widget, or null.
Finder _counter() => find.descendant(
  of: find.byKey(kSheetKey),
  matching: find.byWidgetPredicate(
    (Widget w) =>
        w is RichText &&
        RegExp(r'^\s*\d+\s*/\s*80\s*$').hasMatch(w.text.toPlainText()),
  ),
);

String _counterText(WidgetTester tester) =>
    tester.widget<RichText>(_counter().first).text.toPlainText().trim();

int? _restSeconds(WidgetTester tester) {
  final RegExpMatch? m = RegExp(r'Next message in (\d+) s')
      .firstMatch(_sheetText(tester));
  return m == null ? null : int.parse(m.group(1)!);
}

Color? _textColor(WidgetTester tester, Finder rich) {
  final RichText w = tester.widget<RichText>(rich.first);
  Color? c;
  void walk(InlineSpan s, Color? inherited) {
    if (s is TextSpan) {
      final Color? own = s.style?.color ?? inherited;
      if (s.text != null && s.text!.trim().isNotEmpty) {
        c ??= own;
      }
      for (final InlineSpan child in s.children ?? const <InlineSpan>[]) {
        walk(child, own);
      }
    }
  }

  walk(w.text, null);
  return c;
}

bool _isRed(Color? c) =>
    c != null && c.r > c.g + 0.25 && c.r > c.b + 0.25 && c.r > 0.45;

const List<IconData> _xIcons = <IconData>[
  Icons.close,
  Icons.close_rounded,
  Icons.cancel,
  Icons.cancel_rounded,
  Icons.cancel_outlined,
  Icons.highlight_off,
  Icons.highlight_off_rounded,
  Icons.clear,
  Icons.block,
  Icons.error,
  Icons.error_rounded,
  Icons.error_outline,
];

int _xShapesInSheet() {
  int n = 0;
  for (final IconData icon in _xIcons) {
    n += find
        .descendant(of: find.byKey(kSheetKey), matching: find.byIcon(icon))
        .evaluate()
        .length;
  }
  n += find
      .descendant(
        of: find.byKey(kSheetKey),
        matching: find.textContaining(
          RegExp('[\u00D7\u2715\u2716\u2717\u2718]'),
        ),
      )
      .evaluate()
      .length;
  return n;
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

/// The per-seat hide switches: every Switch in the sheet except the sheet's
/// own mute switch.
Finder _hideSwitch() => find
    .byElementPredicate(
      (Element e) => e.widget is Switch && !_underMute(e),
      description: 'a hide switch (a Switch outside quick-chat-mute)',
    )
    .first;

// ---------------------------------------------------------------------
// Driving the screen.
// ---------------------------------------------------------------------

Future<EndGame> _game(
  WidgetTester tester,
  String name, {
  Locale locale = const Locale('en'),
  double scale = 1.0,
  Size size = const Size(360, 640),
  int players = 2,
  bool reduced = false,
}) => openPlaying(
  tester,
  name,
  locale: locale,
  textScale: scale,
  size: size,
  players: players,
  reduced: reduced,
);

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

/// Taps send and returns the index the new request frames start at.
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

List<Map<String, Object?>> _says(EndGame g, int from) =>
    saysSince(g.drive.transport, from);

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
  g.s.steps.add('say seat=$seat');
  await pushRaw(g.tester, g.drive, sayFrame(seat: seat, text: text));
  await g.s.pump(const Duration(milliseconds: 100));
}

/// States the sheet can be driven into.
enum _State { idle, resting, warned, muted, off, unavailable }

Future<void> _enter(EndGame g, _State state) async {
  switch (state) {
    case _State.idle:
      await _open(g);
    case _State.resting:
      await _open(g);
      await _type(g, 'first');
      final int from = await _tapSend(g);
      await _serverAdmit(g, from, 'first');
      await _open(g);
    case _State.warned:
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'warned', 'until': null},
      );
    case _State.muted:
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'muted', 'until': _nowMs() + 600000},
      );
    case _State.off:
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_MUTED',
        extra: <String, Object?>{'state': 'off', 'until': null},
      );
    case _State.unavailable:
      await _open(g);
      await _type(g, 'zzqx');
      final int from = await _tapSend(g);
      await _serverError(g, from, 'CHAT_UNAVAILABLE');
  }
}

void _useKeyboard(WidgetTester tester, double height) {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  addTearDown(tester.view.resetViewInsets);
}

/// A url_launcher spy, as end_card_test.dart does it.
List<MethodCall> _listenLaunches(WidgetTester tester) {
  final List<MethodCall> calls = <MethodCall>[];
  Future<Object?> handler(MethodCall call) async {
    calls.add(call);
    return true;
  }

  for (final String name in const <String>[
    'plugins.flutter.io/url_launcher',
    'plugins.flutter.io/url_launcher_macos',
    'plugins.flutter.io/url_launcher_linux',
    'plugins.flutter.io/url_launcher_windows',
    'plugins.flutter.io/url_launcher_web',
    'plugins.flutter.io/url_launcher_android',
    'plugins.flutter.io/url_launcher_ios',
  ]) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel(name),
      handler,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(name),
        null,
      ),
    );
  }
  return calls;
}

void _collectUrls(Object? value, List<String> out) {
  if (value is String) {
    out.add(value);
  } else if (value is Map) {
    for (final Object? v in value.values) {
      _collectUrls(v, out);
    }
  } else if (value is Iterable) {
    for (final Object? v in value) {
      _collectUrls(v, out);
    }
  }
}

/// order 777: the chat-refused cue, looked up by name so the file compiles
/// before the enum value exists.
final FeedbackCue _chatRefusedCue = FeedbackCue.values.byName('chatRefused');

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'player_rules_agreed': true,
    });
  });

  // =================================================================
  // 1. The idle sheet.
  // =================================================================
  testWidgets('idle sheet: field, hint, 0/80 counter, 48 dp send, every '
      'quick chip kept', (tester) async {
    final EndGame g = await _game(tester, 'idle en 360x640');
    try {
      await _open(g);
      expect(find.byKey(_fieldKey), findsOneWidget, reason: g.why('field'));
      expect(find.byKey(_sendKey), findsOneWidget, reason: g.why('send'));
      expect(_sheetText(tester), contains(_hintEn), reason: g.why('hint'));
      expect(
        _counterText(tester),
        '0/80',
        reason: g.why('counter starts 0/80'),
      );
      expect(_sendEnabled(tester), isFalse, reason: g.why('empty = disabled'));
      final Size send = tester.getSize(find.byKey(_sendKey));
      expect(send.width, greaterThanOrEqualTo(48), reason: g.why('send 48 dp'));
      expect(
        send.height,
        greaterThanOrEqualTo(48),
        reason: g.why('send 48 dp'),
      );
      for (final String id in kQuickChatIds) {
        expect(
          find.byKey(sheetChipKey(id)),
          findsOneWidget,
          reason: g.why('quick chip $id is still in the sheet'),
        );
      }
      expect(_restSeconds(tester), isNull, reason: g.why('no rest line yet'));
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  testWidgets('counter counts code points: emoji is one, and it reads N/80', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'counter');
    try {
      await _open(g);
      await _type(g, 'ab\u{1F600}');
      expect(
        _counterText(tester),
        '3/80',
        reason: g.why('2 letters + 1 emoji'),
      );
      await _type(g, 'a' * 79 + '\u{1F600}');
      expect(_counterText(tester), '80/80', reason: g.why('80 code points'));
      expect(
        _isRed(_textColor(tester, _counter())),
        isFalse,
        reason: g.why('80/80 is not red'),
      );
      expect(_sendEnabled(tester), isTrue, reason: g.why('80 is sendable'));
    } finally {
      await g.done();
    }
  });

  testWidgets('beyond 80: counter red with an X, and nothing over 80 is ever '
      'sent', (tester) async {
    final EndGame g = await _game(tester, 'over 80');
    try {
      await _open(g);
      await _type(g, 'a' * 85);
      final int cps = codePointCount(_draft(tester));
      final int from = g.sentCount;
      await g.tester.ensureVisible(_sendButton());
      await g.tester.tap(_sendButton(), warnIfMissed: false);
      await g.tester.pump();
      for (final Map<String, Object?> req in _says(g, from)) {
        final String sent =
            (req['d']! as Map<String, Object?>)['text']! as String;
        expect(
          codePointCount(sent),
          lessThanOrEqualTo(80),
          reason: g.why('a say of ${codePointCount(sent)} code points left'),
        );
      }
      if (cps > 80) {
        expect(_counterText(tester), '$cps/80', reason: g.why('counter'));
        expect(
          _isRed(_textColor(tester, _counter())),
          isTrue,
          reason: g.why('over 80 is red'),
        );
        expect(
          _xShapesInSheet(),
          greaterThan(0),
          reason: g.why('red is paired with an X shape (P9)'),
        );
        expect(_says(g, from), isEmpty, reason: g.why('over 80 never sends'));
      } else {
        expect(cps, 80, reason: g.why('a clipped field holds exactly 80'));
      }
    } finally {
      await g.done();
    }
  });

  testWidgets('a forbidden character: counter red with an X, send refuses', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'forbidden char');
    try {
      await _open(g);
      for (final String bad in <String>[
        'hi${cp(0x202E)}there',
        'hi${cp(0x200B)}there',
        'hi\u0007there',
        'hi${cp(0x2067)}there',
      ]) {
        await _type(g, bad);
        final int from = g.sentCount;
        await g.tester.tap(_sendButton(), warnIfMissed: false);
        await g.tester.pump();
        await g.tester.testTextInput.receiveAction(TextInputAction.send);
        await g.tester.pump();
        expect(
          _says(g, from),
          isEmpty,
          reason: g.why('${jsonEncode(bad)} must never be sent'),
        );
        expect(
          _isRed(_textColor(tester, _counter())),
          isTrue,
          reason: g.why('${jsonEncode(bad)}: counter red'),
        );
        expect(
          _xShapesInSheet(),
          greaterThan(0),
          reason: g.why('${jsonEncode(bad)}: X shape beside the red'),
        );
      }
    } finally {
      await g.done();
    }
  });

  testWidgets('only spaces never sends, by button or keyboard', (tester) async {
    final EndGame g = await _game(tester, 'blank');
    try {
      await _open(g);
      await _type(g, '      ');
      final int from = g.sentCount;
      await g.tester.tap(_sendButton(), warnIfMissed: false);
      await g.tester.pump();
      await g.tester.testTextInput.receiveAction(TextInputAction.send);
      await g.tester.pump();
      expect(_says(g, from), isEmpty, reason: g.why('blank is not sent'));
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 2. Admitted.
  // =================================================================
  testWidgets('admitted: sends the collapsed line, closes, clears the draft, '
      'plays tap only', (tester) async {
    final EndGame g = await _game(tester, 'admitted');
    try {
      await _open(g);
      await _type(g, '  good   game  ');
      final int tapBefore = g.s.count(FeedbackCue.tap);
      final int noMoveBefore = g.s.count(FeedbackCue.noMove);
      final int invalidBefore = g.s.count(FeedbackCue.invalidTap);
      final int from = await _tapSend(g);
      final List<Map<String, Object?>> sent = _says(g, from);
      expect(sent, hasLength(1), reason: g.why('one say sent, got $sent'));
      expect(sent.single['d'], <String, Object?>{
        'text': 'good game',
      }, reason: g.why('the wire text is the collapsed text'));
      await _serverAdmit(g, from, 'good game');
      expect(
        find.byKey(kSheetKey),
        findsNothing,
        reason: g.why('admitted closes the sheet like a chip'),
      );
      expect(
        g.s.count(FeedbackCue.tap) - tapBefore,
        1,
        reason: g.why('cue tap exactly once'),
      );
      expect(
        g.s.count(FeedbackCue.noMove) - noMoveBefore,
        0,
        reason: g.why('no noMove'),
      );
      expect(
        g.s.count(FeedbackCue.invalidTap) - invalidBefore,
        0,
        reason: g.why('no invalidTap'),
      );
      await _open(g);
      expect(_draft(tester), '', reason: g.why('the draft is cleared'));
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  testWidgets('the keyboard action sends too', (tester) async {
    final EndGame g = await _game(tester, 'keyboard action');
    try {
      await _open(g);
      await _type(g, 'hello');
      final int from = g.sentCount;
      for (final TextInputAction action in <TextInputAction>[
        TextInputAction.send,
        TextInputAction.done,
        TextInputAction.go,
      ]) {
        if (_says(g, from).isNotEmpty) {
          break;
        }
        await g.tester.testTextInput.receiveAction(action);
        await g.tester.pump();
      }
      expect(
        _says(g, from),
        hasLength(1),
        reason: g.why('the keyboard action sent exactly one say'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('after an admit the device rests 25 s: disabled send, '
      'countdown, then ready at 25 s (section 49)', (tester) async {
    final EndGame g = await _game(tester, 'rest after admit');
    try {
      await _open(g);
      await _type(g, 'first');
      final int from = await _tapSend(g);
      await _serverAdmit(g, from, 'first');
      await _open(g);
      await _type(g, 'second');
      final int? start = _restSeconds(tester);
      expect(
        start,
        isNotNull,
        reason: g.why(
          '"Next message in N s" under the field; sheet says: '
          '${_sheetText(tester)}',
        ),
      );
      expect(start, inInclusiveRange(23, 25), reason: g.why('about 25 s'));
      expect(_sendEnabled(tester), isFalse, reason: g.why('send disabled'));
      final int mark = g.sentCount;
      await g.tester.tap(_sendButton(), warnIfMissed: false);
      await g.tester.pump();
      await g.tester.testTextInput.receiveAction(TextInputAction.send);
      await g.tester.pump();
      expect(_says(g, mark), isEmpty, reason: g.why('resting never sends'));
      await g.s.pump(
        const Duration(seconds: 10),
        step: const Duration(seconds: 1),
      );
      expect(
        _restSeconds(tester),
        inInclusiveRange(13, 16),
        reason: g.why('the countdown is live: ${_sheetText(tester)}'),
      );
      await g.s.pump(
        const Duration(seconds: 14),
        step: const Duration(seconds: 1),
      );
      expect(
        _sendEnabled(tester),
        isFalse,
        reason: g.why('still resting at 24 s'),
      );
      await g.s.pump(
        const Duration(milliseconds: 2500),
        step: const Duration(milliseconds: 500),
      );
      expect(_restSeconds(tester), isNull, reason: g.why('rest line gone'));
      expect(_sendEnabled(tester), isTrue, reason: g.why('ready after 25 s'));
      expect(
        _draft(tester),
        'second',
        reason: g.why('draft kept while resting'),
      );
      final int again = await _tapSend(g);
      expect(_says(g, again), hasLength(1), reason: g.why('second send goes'));
    } finally {
      await g.done();
    }
  });

  testWidgets('quick chips stay usable while the typed line rests', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'chips while resting');
    try {
      await _open(g);
      await _type(g, 'first');
      final int from = await _tapSend(g);
      await _serverAdmit(g, from, 'first');
      await _open(g);
      final int mark = g.sentCount;
      await g.tester.tap(find.byKey(sheetChipKey('hi')));
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 100));
      final List<Map<String, Object?>> emotes = g.emotesSent(mark);
      expect(emotes, hasLength(1), reason: g.why('a chip still sends an id'));
      expect(emotes.single['d'], <String, Object?>{'emote': 'hi'});
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 3. RATE_LIMITED.
  // =================================================================
  testWidgets('RATE_LIMITED retry_ms wins: rest of that length, invalidTap, '
      'draft kept, then ready', (tester) async {
    final EndGame g = await _game(tester, 'rate limited');
    try {
      await _open(g);
      await _type(g, 'hello');
      final int invalidBefore = g.s.count(FeedbackCue.invalidTap);
      final int tapBefore = g.s.count(FeedbackCue.tap);
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 25000},
      );
      expect(
        find.byKey(kSheetKey),
        findsOneWidget,
        reason: g.why('the sheet stays open'),
      );
      expect(_draft(tester), 'hello', reason: g.why('draft kept'));
      expect(
        _restSeconds(tester),
        inInclusiveRange(23, 25),
        reason: g.why('the wait is the server\'s 25 s: ${_sheetText(tester)}'),
      );
      expect(_sendEnabled(tester), isFalse, reason: g.why('send disabled'));
      expect(
        g.s.count(FeedbackCue.invalidTap) - invalidBefore,
        1,
        reason: g.why('invalidTap once'),
      );
      expect(
        g.s.count(FeedbackCue.tap) - tapBefore,
        0,
        reason: g.why('not a tap cue'),
      );
      await g.s.pump(
        const Duration(seconds: 24),
        step: const Duration(seconds: 1),
      );
      expect(
        _sendEnabled(tester),
        isFalse,
        reason: g.why('still resting 24 s'),
      );
      await g.s.pump(
        const Duration(milliseconds: 1500),
        step: const Duration(milliseconds: 500),
      );
      expect(_sendEnabled(tester), isTrue, reason: g.why('ready after 25 s'));
      expect(_restSeconds(tester), isNull);
      expect(_draft(tester), 'hello');
    } finally {
      await g.done();
    }
  });

  testWidgets('RATE_LIMITED retry_ms 1 rests about a second, not a minute', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'rate limited 1 ms');
    try {
      await _open(g);
      await _type(g, 'hello');
      final int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 1},
      );
      await g.s.pump(
        const Duration(seconds: 2),
        step: const Duration(milliseconds: 500),
      );
      expect(_sendEnabled(tester), isTrue, reason: g.why('ready after 2 s'));
    } finally {
      await g.done();
    }
  });

  testWidgets('a second RATE_LIMITED resets the countdown to the new value', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'rate limited twice');
    try {
      await _open(g);
      await _type(g, 'hello');
      int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 3000},
      );
      await g.s.pump(
        const Duration(milliseconds: 3500),
        step: const Duration(milliseconds: 500),
      );
      expect(_sendEnabled(tester), isTrue, reason: g.why('ready after 3 s'));
      from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'RATE_LIMITED',
        extra: <String, Object?>{'retry_ms': 40000},
      );
      expect(
        _restSeconds(tester),
        inInclusiveRange(38, 40),
        reason: g.why('reset to the new 40 s: ${_sheetText(tester)}'),
      );
      expect(_sendEnabled(tester), isFalse);
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 4. CHAT_BLOCKED warned.
  // =================================================================
  testWidgets(
    'warned: red banner with an X, field and draft stay, chatRefused, '
    'no word echoed, can send again',
    (tester) async {
      final EndGame g = await _game(tester, 'warned');
      try {
        await _open(g);
        await _type(g, 'zzqx');
        final int refusedBefore = g.s.count(_chatRefusedCue);
        final int noMoveBefore = g.s.count(FeedbackCue.noMove);
        final int tapBefore = g.s.count(FeedbackCue.tap);
        final int from = await _tapSend(g);
        await _serverError(
          g,
          from,
          'CHAT_BLOCKED',
          extra: <String, Object?>{'state': 'warned', 'until': null},
        );
        expect(
          find.byKey(kSheetKey),
          findsOneWidget,
          reason: g.why('stays open'),
        );
        final String text = _sheetText(tester);
        expect(
          text,
          contains(_warnedEn),
          reason: g.why('banner, sheet says: $text'),
        );
        expect(
          text,
          isNot(contains('zzqx')),
          reason: g.why('the blocked text is never echoed'),
        );
        expect(_draft(tester), 'zzqx', reason: g.why('field keeps the draft'));
        expect(_fieldEnabled(tester), isTrue, reason: g.why('field enabled'));
        expect(
          g.s.count(_chatRefusedCue) - refusedBefore,
          1,
          reason: g.why('chatRefused once'),
        );
        expect(
          g.s.count(FeedbackCue.noMove) - noMoveBefore,
          0,
          reason: g.why('noMove must not fire for a blocked chat line'),
        );
        expect(
          g.s.count(FeedbackCue.tap) - tapBefore,
          0,
          reason: g.why('no tap cue'),
        );
        final Finder banner = find.descendant(
          of: find.byKey(kSheetKey),
          matching: find.byWidgetPredicate(
            (Widget w) =>
                w is RichText &&
                w.text
                    .toPlainText()
                    .replaceAll(String.fromCharCode(0x2019), "'")
                    .contains('Keep it friendly'),
          ),
        );
        expect(banner, findsOneWidget, reason: g.why('banner text found'));
        expect(
          _isRed(_textColor(tester, banner)),
          isTrue,
          reason: g.why('banner text is red'),
        );
        expect(
          _xShapesInSheet(),
          greaterThan(0),
          reason: g.why('an X shape beside the red text'),
        );
        expect(
          _sendEnabled(tester),
          isTrue,
          reason: g.why('a blocked line does not move the cadence'),
        );
        final int again = await _tapSend(g);
        expect(_says(g, again), hasLength(1), reason: g.why('can send again'));
      } finally {
        await g.done();
      }
    },
  );

  // =================================================================
  // 5. Muted.
  // =================================================================
  for (final String code in <String>['CHAT_BLOCKED', 'CHAT_MUTED']) {
    testWidgets('$code muted: field and send disabled, banner with a '
        'countdown, chatRefused once, chips usable, lifts at until', (
      tester,
    ) async {
      final EndGame g = await _game(tester, 'muted via $code');
      try {
        await _open(g);
        await _type(g, 'zzqx');
        final int refusedBefore = g.s.count(_chatRefusedCue);
        final int noMoveBefore = g.s.count(FeedbackCue.noMove);
        final int from = await _tapSend(g);
        await _serverError(
          g,
          from,
          code,
          extra: <String, Object?>{
            'state': 'muted',
            'until': _nowMs() + 600000,
          },
        );
        final String text = _sheetText(tester);
        expect(
          text,
          contains('Typing is off until'),
          reason: g.why('banner, sheet says: $text'),
        );
        expect(_fieldEnabled(tester), isFalse, reason: g.why('field disabled'));
        expect(_sendEnabled(tester), isFalse, reason: g.why('send disabled'));
        expect(
          g.s.count(_chatRefusedCue) - refusedBefore,
          1,
          reason: g.why('chatRefused on the first show'),
        );
        expect(
          g.s.count(FeedbackCue.noMove) - noMoveBefore,
          0,
          reason: g.why('noMove must not fire for a muted chat line'),
        );
        expect(
          _xShapesInSheet(),
          greaterThan(0),
          reason: g.why('X shape beside the red banner'),
        );
        final int mark = g.sentCount;
        await g.tester.testTextInput.receiveAction(TextInputAction.send);
        await g.tester.pump();
        expect(_says(g, mark), isEmpty, reason: g.why('muted never sends'));

        // Quick messages stay usable.
        await g.tester.tap(find.byKey(sheetChipKey('nice')));
        await g.tester.pump();
        await g.s.pump(const Duration(milliseconds: 100));
        expect(
          g.emotesSent(mark),
          hasLength(1),
          reason: g.why('a chip still sends while muted'),
        );

        // The mute is live: it lifts when the server's time passes.
        await _open(g);
        expect(
          _sheetText(tester),
          contains('Typing is off until'),
          reason: g.why('still muted on reopen'),
        );
        await g.s.pump(
          const Duration(seconds: 590),
          step: const Duration(seconds: 10),
        );
        expect(
          _sheetText(tester),
          contains('Typing is off until'),
          reason: g.why('still muted at 590 s of 600'),
        );
        await g.s.pump(
          const Duration(seconds: 12),
          step: const Duration(seconds: 1),
        );
        expect(
          _sheetText(tester),
          isNot(contains('Typing is off until')),
          reason: g.why('banner gone after until'),
        );
        expect(
          _fieldEnabled(tester),
          isTrue,
          reason: g.why('field enabled again'),
        );
      } finally {
        await g.done();
      }
    });
  }

  testWidgets(
    'a mute that is already over on arrival does not lock the field',
    (tester) async {
      final EndGame g = await _game(tester, 'until in the past');
      try {
        await _open(g);
        await _type(g, 'zzqx');
        final int from = await _tapSend(g);
        await _serverError(
          g,
          from,
          'CHAT_MUTED',
          extra: <String, Object?>{'state': 'muted', 'until': _nowMs() - 5000},
        );
        await g.s.pump(
          const Duration(seconds: 2),
          step: const Duration(seconds: 1),
        );
        expect(
          _fieldEnabled(tester),
          isTrue,
          reason: g.why('a past until leaves the field usable'),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await g.done();
      }
    },
  );

  // =================================================================
  // 6. Off, unavailable, failed.
  // =================================================================
  for (final String code in <String>['CHAT_MUTED', 'CHAT_BLOCKED']) {
    testWidgets('$code off: the field is replaced by the permanent line, '
        'quick messages work, still off on every reopen', (tester) async {
      final EndGame g = await _game(tester, 'off via $code');
      try {
        await _open(g);
        await _type(g, 'zzqx');
        final int from = await _tapSend(g);
        await _serverError(
          g,
          from,
          code,
          extra: <String, Object?>{'state': 'off', 'until': null},
        );
        expect(
          find.byKey(_fieldKey),
          findsNothing,
          reason: g.why('the field is gone, sheet says ${_sheetText(tester)}'),
        );
        expect(_sheetText(tester), contains(_offEn), reason: g.why('off line'));
        expect(
          _xShapesInSheet(),
          greaterThan(0),
          reason: g.why('X shape with the red text'),
        );
        final int mark = g.sentCount;
        await g.tester.tap(find.byKey(sheetChipKey('hi')));
        await g.tester.pump();
        await g.s.pump(const Duration(milliseconds: 100));
        expect(g.emotesSent(mark), hasLength(1), reason: g.why('chips work'));
        await g.s.pump(
          const Duration(hours: 2),
          step: const Duration(minutes: 10),
        );
        await _open(g);
        expect(
          find.byKey(_fieldKey),
          findsNothing,
          reason: g.why('still off after two hours and a reopen'),
        );
        expect(_sheetText(tester), contains(_offEn));
        expect(tester.takeException(), isNull);
      } finally {
        await g.done();
      }
    });
  }

  testWidgets('unavailable: the plain line shows, nothing crashes', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'unavailable');
    try {
      await _enter(g, _State.unavailable);
      expect(
        _sheetText(tester),
        contains(_unavailableEn),
        reason: g.why('sheet says ${_sheetText(tester)}'),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  testWidgets('failed (an error code nobody maps): the draft is kept and no '
      'typed-chat banner is shown', (tester) async {
    final EndGame g = await _game(tester, 'failed');
    try {
      await _open(g);
      await _type(g, 'keep me');
      final int from = await _tapSend(g);
      await _serverError(g, from, 'SOME_CODE_FROM_A_NEWER_SERVER');
      if (find.byKey(kSheetKey).evaluate().isEmpty) {
        await _open(g);
      }
      expect(_draft(tester), 'keep me', reason: g.why('the draft is kept'));
      final String text = _sheetText(tester);
      expect(text, isNot(contains(_warnedEn)), reason: g.why(text));
      expect(text, isNot(contains(_offEn)), reason: g.why(text));
      expect(text, isNot(contains('Typing is off until')), reason: g.why(text));
      expect(text, isNot(contains(_unavailableEn)), reason: g.why(text));
      expect(
        _restSeconds(tester),
        isNull,
        reason: g.why('no rest after a failure'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('a lost connection mid-send keeps the draft', (tester) async {
    final EndGame g = await _game(tester, 'closed mid send');
    try {
      await _open(g);
      await _type(g, 'keep me too');
      await _tapSend(g);
      g.drive.transport.endFromFarSide();
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 200));
      if (find.byKey(kSheetKey).evaluate().isEmpty) {
        if (find.byKey(kChatButtonKey).evaluate().isEmpty) {
          // The reconnect UI owns the screen and hides the chat button; the
          // draft is then not reachable and nothing more is asserted.
          return;
        }
        await _open(g);
      }
      expect(_draft(tester), 'keep me too', reason: g.why('draft kept'));
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 7. Layout: states x languages x sizes, with the keyboard open.
  // =================================================================
  for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
    for (final double scale in const <double>[1.0, 2.0]) {
      for (final _State state in _State.values) {
        testWidgets('${locale.languageCode} ${state.name} at 360x640 scale '
            '$scale, keyboard open: no overflow, send reachable at 48 dp', (
          tester,
        ) async {
          final String name =
              'layout ${locale.languageCode} ${state.name} x$scale';
          final EndGame g = await _game(
            tester,
            name,
            locale: locale,
            scale: scale,
          );
          try {
            _useKeyboard(tester, 280);
            await _enter(g, state);
            await g.tester.pump(const Duration(milliseconds: 400));
            expect(
              tester.takeException(),
              isNull,
              reason: g.why('no overflow or other exception'),
            );
            final bool rtl = locale.languageCode == 'ar';
            final TextDirection dir = Directionality.of(
              tester.element(find.byKey(kSheetKey)),
            );
            expect(
              dir,
              rtl ? TextDirection.rtl : TextDirection.ltr,
              reason: g.why('sheet direction'),
            );
            if (rtl) {
              expect(
                _arabic.hasMatch(_sheetText(tester)),
                isTrue,
                reason: g.why('Arabic strings in the sheet'),
              );
            }
            if (state != _State.off) {
              expect(
                find.byKey(_sendKey),
                findsOneWidget,
                reason: g.why('send'),
              );
              await tester.ensureVisible(find.byKey(_sendKey));
              await tester.pump();
              final Rect r = tester.getRect(find.byKey(_sendKey));
              expect(
                r.width,
                greaterThanOrEqualTo(48),
                reason: g.why('48 wide'),
              );
              expect(
                r.height,
                greaterThanOrEqualTo(48),
                reason: g.why('48 high'),
              );
              expect(
                r.bottom,
                lessThanOrEqualTo(640.0 - 280.0 + 0.5),
                reason: g.why('send sits above the keyboard, rect $r'),
              );
              expect(
                r.top,
                greaterThanOrEqualTo(0),
                reason: g.why('send on screen, rect $r'),
              );
              if (state == _State.idle || state == _State.warned) {
                await _type(g, 'ok');
                final int from = await _tapSend(g);
                expect(
                  _says(g, from),
                  hasLength(1),
                  reason: g.why('the send button works with the keyboard up'),
                );
              }
            } else {
              expect(find.byKey(_fieldKey), findsNothing, reason: g.why('off'));
            }
            if (state == _State.resting) {
              final String t = _sheetText(tester);
              expect(
                _digits.hasMatch(t),
                isTrue,
                reason: g.why('a countdown number is shown: $t'),
              );
              if (!rtl) {
                expect(_restSeconds(tester), isNotNull, reason: g.why(t));
              } else {
                expect(
                  t,
                  isNot(contains('Next message in')),
                  reason: g.why('Arabic shows no English line'),
                );
              }
            }
            if (rtl && state == _State.warned) {
              expect(
                _sheetText(tester),
                isNot(contains(_warnedEn)),
                reason: g.why('Arabic banner is not the English one'),
              );
              expect(_sheetText(tester), isNot(contains('Keep it friendly')));
            }
            if (rtl && state == _State.off) {
              expect(_sheetText(tester), isNot(contains(_offEn)));
            }
            if (rtl && state == _State.unavailable) {
              expect(_sheetText(tester), isNot(contains(_unavailableEn)));
            }
            if (rtl && state == _State.idle) {
              expect(
                _sheetText(tester),
                isNot(contains(_hintEn)),
                reason: g.why('Arabic hint is not the English one'),
              );
            }
            expect(tester.takeException(), isNull);
          } finally {
            await g.done();
          }
        });
      }
    }
  }

  testWidgets('motion off still shows every state', (tester) async {
    final EndGame g = await _game(
      tester,
      'reduced motion warned',
      reduced: true,
    );
    try {
      await _enter(g, _State.warned);
      expect(
        _sheetText(tester),
        contains(_warnedEn),
        reason: g.why('banner with animations disabled'),
      );
      expect(_xShapesInSheet(), greaterThan(0));
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 8. A received typed line.
  // =================================================================
  Finder lineFinder(int seat) => find.byKey(chatLineKey(seat));

  testWidgets('a received line is drawn in the header band, as received', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'received line');
    try {
      expect(lineFinder(1), findsNothing, reason: g.why('nothing yet'));
      await _seatSays(g, 1, 'See you at the finish!');
      expect(lineFinder(1), findsOneWidget, reason: g.why('bubble for seat 1'));
      expect(
        textUnder(tester, lineFinder(1)),
        contains('See you at the finish!'),
        reason: g.why('text drawn as received'),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  testWidgets('a typed line lives 4500 ms: up at 4000, gone by 5800', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'typed life');
    try {
      await _seatSays(g, 1, 'hello table');
      final int zero = g.s.clockMs - 100;
      await g.s.pump(
        Duration(milliseconds: zero + 3900 - g.s.clockMs),
        step: const Duration(milliseconds: 100),
      );
      expect(lineFinder(1), findsOneWidget, reason: g.why('still up at ~3900'));
      await g.s.pump(
        const Duration(milliseconds: 500),
        step: const Duration(milliseconds: 100),
      );
      expect(
        lineFinder(1),
        findsOneWidget,
        reason: g.why('still up at ~4400 (a quick message is gone by 2500)'),
      );
      await g.s.pump(
        const Duration(milliseconds: 1400),
        step: const Duration(milliseconds: 100),
      );
      expect(lineFinder(1), findsNothing, reason: g.why('gone by ~5800'));
    } finally {
      await g.done();
    }
  });

  testWidgets('text is at most two lines and ellipsised, at scale 2.0 too', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'two lines', scale: 2.0);
    try {
      await _seatSays(g, 1, 'word ' * 15);
      expect(lineFinder(1), findsOneWidget);
      final List<RichText> rich = <RichText>[
        for (final Element e
            in find
                .descendant(of: lineFinder(1), matching: find.byType(RichText))
                .evaluate())
          e.widget as RichText,
      ];
      expect(rich, isNotEmpty, reason: g.why('the line has text'));
      final RichText body = rich.firstWhere(
        (RichText r) => r.text.toPlainText().contains('word'),
        orElse: () => rich.first,
      );
      expect(body.maxLines, 2, reason: g.why('maxLines 2'));
      expect(body.overflow, TextOverflow.ellipsis, reason: g.why('ellipsis'));
      expect(tester.takeException(), isNull, reason: g.why('no overflow'));
    } finally {
      await g.done();
    }
  });

  testWidgets('direction follows the line\'s own script, in both app '
      'languages', (tester) async {
    for (final Locale locale in const <Locale>[Locale('en'), Locale('ar')]) {
      final EndGame g = await _game(
        tester,
        'direction ${locale.languageCode}',
        locale: locale,
      );
      try {
        RichText body(int seat) {
          final Iterable<Element> es = find
              .descendant(of: lineFinder(seat), matching: find.byType(RichText))
              .evaluate();
          return es
              .map((Element e) => e.widget as RichText)
              .firstWhere(
                (RichText r) => r.text.toPlainText().trim().isNotEmpty,
              );
        }

        await _seatSays(g, 1, 'مرحبا يا صديقي');
        expect(
          body(1).textDirection,
          TextDirection.rtl,
          reason: g.why('an Arabic line is right to left'),
        );
        await g.s.pump(
          const Duration(seconds: 7),
          step: const Duration(milliseconds: 500),
        );
        await _seatSays(g, 1, 'good game everyone');
        expect(
          body(1).textDirection,
          TextDirection.ltr,
          reason: g.why('a Latin line is left to right'),
        );
      } finally {
        await g.done();
      }
    }
  });

  testWidgets('malformed say pushes draw nothing and break nothing', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'malformed say');
    try {
      for (final String raw in <String>[
        sayFrame(seat: 1, text: 12345),
        sayFrame(seat: 'one', text: 'hi'),
        sayFrame(seat: 9, text: 'hi'),
        sayFrame(seat: -1, text: 'hi'),
        sayFrame(seat: 1, text: ''),
        sayFrame(seat: null, text: null),
        c749Frame(type: 'say'),
      ]) {
        await pushRaw(g.tester, g.drive, raw);
        await g.s.pump(const Duration(milliseconds: 100));
        expect(
          chatLineSeats(tester),
          isEmpty,
          reason: g.why('no bubble for $raw, got ${chatLineSeats(tester)}'),
        );
      }
      expect(tester.takeException(), isNull);
      await _seatSays(g, 1, 'still works');
      expect(lineFinder(1), findsOneWidget, reason: g.why('later lines work'));
    } finally {
      await g.done();
    }
  });

  testWidgets('say frames are not state: the screen sends no resume', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'no resync');
    try {
      final int from = g.sentCount;
      await _seatSays(g, 1, 'one');
      await _seatSays(g, 1, 'two');
      expect(sentTypesSince(g.drive.transport, from), isEmpty);
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 9. Mute switch and hide.
  // =================================================================
  testWidgets('the sheet\'s own mute switch hides received typed lines', (
    tester,
  ) async {
    final EndGame g = await _game(tester, 'chat muted');
    try {
      await toggleMute(g);
      await _seatSays(g, 1, 'you cannot see this');
      expect(
        lineFinder(1),
        findsNothing,
        reason: g.why('_chatMuted hides every other seat\'s line'),
      );
      await toggleMute(g);
      await _seatSays(g, 1, 'now you can');
      expect(
        lineFinder(1),
        findsOneWidget,
        reason: g.why('unmuted, the next line shows'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('no row for yourself, a seat that only used chips, or a seat '
      'that never spoke; one row per other seat that typed', (tester) async {
    final EndGame g = await _game(tester, 'rows', players: 3);
    try {
      await g.emote(2, 'hi');
      await _open(g);
      for (final String who in <String>['Bob', 'Cara', 'Sam']) {
        expect(
          find.text('Hide $who'),
          findsNothing,
          reason: g.why('nobody has typed yet: ${_sheetText(tester)}'),
        );
      }
      expect(find.text('Report'), findsNothing, reason: g.why('no report yet'));
      await _close(g);
      await _seatSays(g, 1, 'hello');
      await _open(g);
      expect(find.text('Hide Bob'), findsOneWidget, reason: g.why('Bob typed'));
      expect(find.text('Report'), findsOneWidget, reason: g.why('one report'));
      expect(find.text('Hide Sam'), findsNothing, reason: g.why('not me'));
      expect(
        find.text('Hide Cara'),
        findsNothing,
        reason: g.why('Cara used a chip only'),
      );
      await _close(g);
      await _seatSays(g, 2, 'hi there');
      await _open(g);
      expect(find.text('Hide Bob'), findsOneWidget);
      expect(
        find.text('Hide Cara'),
        findsOneWidget,
        reason: g.why('Cara typed'),
      );
      expect(
        find.text('Report'),
        findsNWidgets(2),
        reason: g.why('two reports'),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await g.done();
    }
  });

  testWidgets('hide: the seat\'s next line is dropped on arrival, others '
      'still show, unhide brings it back', (tester) async {
    final EndGame g = await _game(tester, 'hide', players: 3);
    try {
      await _seatSays(g, 1, 'first from Bob');
      await _open(g);
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Hide Bob'),
        findsOneWidget,
        reason: g.why('the row stays so it can be undone'),
      );
      await _close(g);
      await g.s.pump(
        const Duration(seconds: 6),
        step: const Duration(milliseconds: 500),
      );
      await _seatSays(g, 1, 'second from Bob');
      expect(
        lineFinder(1),
        findsNothing,
        reason: g.why('a hidden seat\'s line is dropped on arrival'),
      );
      await _seatSays(g, 2, 'from Cara');
      expect(
        lineFinder(2),
        findsOneWidget,
        reason: g.why('another seat is unaffected'),
      );
      await g.s.pump(
        const Duration(seconds: 6),
        step: const Duration(milliseconds: 500),
      );
      await _open(g);
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 300));
      await _close(g);
      await _seatSays(g, 1, 'third from Bob');
      expect(
        lineFinder(1),
        findsOneWidget,
        reason: g.why('unhidden, his line shows again'),
      );
    } finally {
      await g.done();
    }
  });

  testWidgets('hide state is per room session: a fresh room screen starts with '
      'no rows and no hidden seat', (tester) async {
    final EndGame g = await _game(tester, 'session scope');
    try {
      await _seatSays(g, 1, 'before');
      await _open(g);
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await _close(g);
      await g.tester.pumpWidget(const SizedBox.shrink());
      await g.tester.pump();
      await mountGame(g.tester, g.drive);
      await _open(g);
      expect(
        find.text('Hide Bob'),
        findsNothing,
        reason: g.why('rows are cleared when the room screen leaves'),
      );
      await _close(g);
      await _seatSays(g, 1, 'after');
      expect(
        lineFinder(1),
        findsOneWidget,
        reason: g.why('a new screen starts with nobody hidden'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 10. Report.
  // =================================================================
  testWidgets('report opens a mailto with the seat name, the last line and '
      'the time, externally', (tester) async {
    final List<MethodCall> calls = _listenLaunches(tester);
    final EndGame g = await _game(tester, 'report');
    try {
      await _seatSays(g, 1, 'first line');
      await g.s.pump(
        const Duration(seconds: 6),
        step: const Duration(milliseconds: 500),
      );
      await _seatSays(g, 1, 'the last line');
      await _open(g);
      final Finder report = find.text('Report');
      expect(report, findsOneWidget, reason: g.why('report button'));
      final Finder target = find
          .ancestor(
            of: report,
            matching: find.byWidgetPredicate(
              (Widget w) => w is ButtonStyleButton || w is InkWell,
            ),
          )
          .first;
      expect(
        tester.getSize(target).height,
        greaterThanOrEqualTo(48),
        reason: g.why('Report is a 48 dp target'),
      );
      await g.tester.ensureVisible(report);
      await g.tester.tap(report);
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 100));
      final List<String> urls = <String>[];
      for (final MethodCall c in calls) {
        _collectUrls(c.arguments, urls);
      }
      final List<String> mails = urls
          .where((String u) => u.startsWith('mailto:'))
          .toList();
      expect(
        mails,
        hasLength(1),
        reason: g.why(
          'exactly one mailto launched, calls: '
          '${calls.map((MethodCall c) => '${c.method} ${c.arguments}').toList()}',
        ),
      );
      final Uri uri = Uri.parse(mails.single);
      expect(uri.scheme, 'mailto');
      expect(uri.path, 'support@mohamadfayad.com', reason: g.why('address'));
      final Map<String, String> q = Uri.splitQueryString(uri.query);
      expect(q['subject'], 'ProveFair Ludo report', reason: g.why('subject'));
      final String body = q['body'] ?? '';
      expect(
        body,
        contains('Bob'),
        reason: g.why('seat name in the body: $body'),
      );
      expect(
        body,
        contains('the last line'),
        reason: g.why('the last typed line from that seat: $body'),
      );
      expect(
        body,
        isNot(contains('first line')),
        reason: g.why('only the last line, not the one before: $body'),
      );
      expect(
        RegExp(r'\d{1,2}[:.]\d{2}|\d{4}-\d{2}-\d{2}').hasMatch(body),
        isTrue,
        reason: g.why('a time in the body: $body'),
      );
      for (final MethodCall c in calls) {
        final Object? a = c.arguments;
        if (a is Map && a.containsKey('useWebView')) {
          expect(
            a['useWebView'],
            isFalse,
            reason: g.why('external, not in-app'),
          );
        }
      }
    } finally {
      await g.done();
    }
  });

  testWidgets('a hidden seat can still be reported', (tester) async {
    final List<MethodCall> calls = _listenLaunches(tester);
    final EndGame g = await _game(tester, 'report hidden');
    try {
      await _seatSays(g, 1, 'rude line');
      await _open(g);
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await g.tester.tap(find.text('Report'));
      await g.tester.pump();
      final List<String> urls = <String>[];
      for (final MethodCall c in calls) {
        _collectUrls(c.arguments, urls);
      }
      expect(
        urls.where((String u) => u.startsWith('mailto:')),
        hasLength(1),
        reason: g.why('report works for a hidden seat'),
      );
      expect(
        Uri.decodeFull(urls.firstWhere((String u) => u.startsWith('mailto:'))),
        contains('rude line'),
      );
    } finally {
      await g.done();
    }
  });

  // =================================================================
  // 11. Privacy at run time.
  // =================================================================
  testWidgets('nothing typed or received reaches shared preferences or '
      'debugPrint, through admit, block, receive, hide and report', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'player_rules_agreed': true,
    });
    _listenLaunches(tester);
    final List<String> printed = <String>[];
    final DebugPrintCallback original = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      printed.add(message ?? '');
    };
    addTearDown(() => debugPrint = original);
    const String secret = 'qzjxv-secret-line';
    const String theirs = 'wkpmt-their-line';
    final EndGame g = await _game(tester, 'privacy');
    try {
      await _open(g);
      await _type(g, secret);
      int from = await _tapSend(g);
      await _serverError(
        g,
        from,
        'CHAT_BLOCKED',
        extra: <String, Object?>{'state': 'warned', 'until': null},
      );
      from = await _tapSend(g);
      await _serverAdmit(g, from, secret);
      await _seatSays(g, 1, theirs);
      await _open(g);
      await g.tester.tap(_hideSwitch());
      await g.tester.pump();
      await g.tester.tap(find.text('Report'));
      await g.tester.pump();
      await g.s.pump(const Duration(milliseconds: 300));
      final SharedPreferences prefs = await tester.runAsync(
        SharedPreferences.getInstance,
      ) as SharedPreferences;
      // The seed above is this test's own fixture, not something chat wrote.
      await tester.runAsync(() => prefs.remove('player_rules_agreed'));
      for (final String key in prefs.getKeys()) {
        expect(
          key.contains(secret) || key.contains(theirs),
          isFalse,
          reason: g.why('pref key "$key" holds chat text'),
        );
        final Object? v = prefs.get(key);
        expect(
          '$v'.contains(secret) || '$v'.contains(theirs),
          isFalse,
          reason: g.why('pref "$key" holds chat text'),
        );
      }
      expect(
        prefs.getKeys().where((String k) => k != 'install_id'),
        isEmpty,
        reason: g.why(
          'typed chat writes no preference of its own (install_id is the '
          'existing room connect key), found ${prefs.getKeys()}',
        ),
      );
      debugPrint = original;
      for (final String line in printed) {
        expect(
          line.contains(secret) || line.contains(theirs),
          isFalse,
          reason: g.why('debugPrint carried chat text: $line'),
        );
      }
    } finally {
      await g.done();
    }
  });
}
