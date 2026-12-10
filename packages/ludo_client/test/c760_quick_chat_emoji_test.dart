// Screen proof for order 760 (X251 part 2a): one emoji per quick phrase,
// wherever the line is shown as a preset. Written from
// work/ludo/orders/760-x251-emoji.md alone; the implementation is being
// written in another tree and has not been read.
//
// The table below is typed out from the order on purpose, as code point
// escapes: a test that read its expectation from the product's own map
// would prove nothing about the map.
//
// This file does not compile on a tree without kQuickChatEmoji,
// quickChatEmoji and the emoji parameters of SpeechChip, EndCardChatLine
// and EndCardChatBubble; that is the expected failing arm on the base.
//
// Every failure reason names the scenario, the locale and the id, and the
// game screen cases end with the frames and pumps that led there, so a red
// case replays from its message. Nothing here is random: the scenario name
// is the whole seed.
//
// Ambiguities in the order, reported and not invented around:
//   - "painted inside an ExcludeSemantics or as a span whose semantics are
//     excluded" is not directly testable from the tree; it is proved by
//     what TalkBack reads: the chip and bubble labels equal the plain line
//     (the chat bubble: chatSaid(name, line)), with no table glyph in them.
//   - Where the glyph is a span inside one RichText the position is read
//     from that paragraph; where it is its own widget the rect of the
//     RichText that paints it is used. Both are accepted.
//   - A bubble paints its emoji unless the line would not fit with it
//     (order 760b: the emoji yields before the line is cut); then the line
//     is shown whole, with no emoji and no ellipsis.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/chat_bubble.dart';
import 'package:ludo_client/src/quick_chat.dart';

import 'support/c468_harness.dart';
import 'support/end_card_chat_harness.dart';
import 'support/roll_tray_harness.dart';

/// (id, emoji) from the order's table, as escapes.
const List<(String, String)> kTable = <(String, String)>[
  ('hi', '\u{1F44B}'),
  ('good_luck', '\u{1F340}'),
  ('your_move', '\u{23F3}'),
  ('nice', '\u{1F44F}'),
  ('lucky', '\u{1F3B2}'),
  ('oops', '\u{1F62C}'),
  ('ha_ha', '\u{1F602}'),
  ('revenge', '\u{1F608}'),
  ('coming', '\u{1F3C3}'),
  ('back_home', '\u{1F3E0}'),
  ('no_way', '\u{1F631}'),
  ('good_game', '\u{1F91D}'),
  ('race_me', '\u{1F3C1}'),
  ('sparrow', '\u{1F426}'),
  ('sakhnoo', '\u{1F525}'),
  ('qalo', '\u{1F60F}'),
  ('whose_are_you', '\u{1F928}'),
];

const List<String> kIdsTyped = <String>[
  'hi',
  'good_luck',
  'your_move',
  'nice',
  'lucky',
  'oops',
  'ha_ha',
  'revenge',
  'coming',
  'back_home',
  'no_way',
  'good_game',
  'race_me',
  'sparrow',
  'sakhnoo',
  'qalo',
  'whose_are_you',
];

String emojiOf(String id) =>
    kTable.firstWhere(((String, String) row) => row.$1 == id).$2;

AppLocalizations locOf(String code) => lookupAppLocalizations(Locale(code));

/// Every glyph of the table found in [text].
List<String> tableGlyphsIn(String text) => <String>[
  for (final (String, String) row in kTable)
    if (text.contains(row.$2)) row.$2,
];

/// The RichText widgets under [root] that paint something.
List<Element> _rich(Finder root) => find
    .descendant(of: root, matching: find.byType(RichText))
    .evaluate()
    .toList();

String _plain(Element e) => (e.widget as RichText).text.toPlainText();

/// Whether [glyph] is painted somewhere under [root].
bool paints(Finder root, String glyph) =>
    _rich(root).any((Element e) => _plain(e).contains(glyph));

/// Centres, in global x, of the glyph and of the line text under [root].
/// Same paragraph: the selection boxes of each range. Separate widgets: the
/// rects of the paragraphs that hold them.
({double glyph, double line}) centres(
  WidgetTester tester,
  Finder root,
  String glyph,
  String line,
) {
  final List<Element> rich = _rich(root);
  for (final Element e in rich) {
    final String plain = _plain(e);
    final int g = plain.indexOf(glyph);
    final int l = plain.indexOf(line);
    if (g >= 0 && l >= 0) {
      final RenderParagraph p = e.renderObject! as RenderParagraph;
      double centre(int start, int length) {
        final List<TextBox> boxes = p.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: start + length),
        );
        expect(boxes, isNotEmpty, reason: 'no boxes for "$plain" at $start');
        final double left = boxes
            .map((TextBox b) => b.left)
            .reduce((double a, double b) => a < b ? a : b);
        final double right = boxes
            .map((TextBox b) => b.right)
            .reduce((double a, double b) => a > b ? a : b);
        return p.localToGlobal(Offset((left + right) / 2, 0)).dx;
      }

      return (glyph: centre(g, glyph.length), line: centre(l, line.length));
    }
  }
  Element? ge;
  Element? le;
  for (final Element e in rich) {
    final String plain = _plain(e);
    if (plain.contains(glyph)) {
      ge ??= e;
    } else if (plain.contains(line)) {
      le ??= e;
    }
  }
  expect(ge, isNotNull, reason: 'glyph "$glyph" not painted under the chip');
  expect(le, isNotNull, reason: 'line "$line" not painted under the chip');
  return (
    glyph: tester
        .getRect(find.byElementPredicate((Element x) => x == ge))
        .center
        .dx,
    line: tester
        .getRect(find.byElementPredicate((Element x) => x == le))
        .center
        .dx,
  );
}

/// The paragraph under [bubble] that paints [line].
RenderParagraph _lineParagraph(Finder bubble, String line) {
  final Element e = _rich(bubble)
      .firstWhere((Element x) => _plain(x).contains(line));
  return e.renderObject! as RenderParagraph;
}

/// Text room the bubble really gives its line: the width the painted
/// paragraph is laid out in, read from the render tree, never a constant.
double bubbleTextRoom(Finder bubble, String line) =>
    _lineParagraph(bubble, line).constraints.maxWidth;

/// Width of [t] in the style the bubble paints [line] in.
double textWidthLike(Finder bubble, String line, String t) {
  final Element e = _rich(bubble)
      .firstWhere((Element x) => _plain(x).contains(line));
  final RichText w = e.widget as RichText;
  final TextPainter tp = TextPainter(
    text: TextSpan(text: t, style: w.text.style),
    textDirection: w.textDirection ?? TextDirection.ltr,
  )..layout();
  return tp.width;
}

/// Whether `<emoji> <line>` is wider than the bubble's real text room
/// (order 760b: the emoji yields before the line is cut).
bool emojiCannotFit(Finder bubble, String glyph, String line) =>
    textWidthLike(bubble, line, '$glyph $line') > bubbleTextRoom(bubble, line);

/// Whether the bare line fits the bubble's real text room.
bool bareLineFits(Finder bubble, String line) =>
    textWidthLike(bubble, line, line) <= bubbleTextRoom(bubble, line);

/// The line under [bubble] is whole: not cut by an ellipsis or a line limit.
bool lineIsWhole(Finder bubble, String line) {
  for (final Element e in _rich(bubble)) {
    if (_plain(e).contains(line)) {
      final RenderParagraph p = e.renderObject! as RenderParagraph;
      return !p.didExceedMaxLines && !p.debugHasOverflowShader;
    }
  }
  return false;
}

Key _openKey() => const Key('c760-open-sheet');

Future<void> openSheet(WidgetTester tester, String code) async {
  phoneSurface(tester);
  await tester.pumpWidget(
    rollTrayHarness(
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: TextButton(
              key: _openKey(),
              onPressed: () => showQuickChatSheet(
                context,
                onPick: (String id) {},
                muted: ValueNotifier<bool>(false),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      locale: Locale(code),
    ),
  );
  await tester.pump();
  await tester.tap(find.byKey(_openKey()));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(
    find.byKey(kSheetKey),
    findsOneWidget,
    reason: 'c760 sheet $code: showQuickChatSheet puts quick-chat-sheet up',
  );
}

/// Mounts a lone [SpeechChip] in [code]'s locale.
Future<void> mountChip(
  WidgetTester tester,
  String code,
  Widget Function(BuildContext) build,
) async {
  phoneSurface(tester);
  await tester.pumpWidget(
    rollTrayHarness(
      Scaffold(
        body: Builder(builder: (BuildContext c) => Center(child: build(c))),
      ),
      locale: Locale(code),
    ),
  );
  await tester.pump();
}

void main() {
  group('the table', () {
    test('keys are exactly the seventeen ids, values are the order table', () {
      expect(
        kQuickChatEmoji.keys.toSet(),
        kIdsTyped.toSet(),
        reason: 'c760 table: keys must equal the quick chat ids as a set',
      );
      expect(kQuickChatIds, kIdsTyped, reason: 'c760: ids and order are fixed');
      expect(kQuickChatEmoji, hasLength(17), reason: 'c760 table: 17 entries');
      expect(
        kQuickChatEmoji.values.toSet(),
        hasLength(17),
        reason: 'c760 table: 17 distinct values',
      );
      for (final (String id, String glyph) in kTable) {
        final String? got = kQuickChatEmoji[id];
        expect(
          got?.runes.length,
          1,
          reason: 'c760 table $id: exactly one rune, got "$got"',
        );
        expect(
          got,
          glyph,
          reason:
              'c760 table $id: expected U+${glyph.runes.first.toRadixString(16)}, '
              'got ${got?.runes.map((int r) => r.toRadixString(16)).toList()}',
        );
        expect(
          quickChatEmoji(id),
          glyph,
          reason: 'c760 quickChatEmoji($id) must equal the table entry',
        );
      }
    });

    test('unknown ids have no emoji', () {
      for (final String id in <String>['', 'nope', 'HI', 'hi ', 'say']) {
        expect(
          quickChatEmoji(id),
          isNull,
          reason: 'c760 quickChatEmoji("$id") must be null for an unknown id',
        );
      }
    });

    test('quickChatLine stays the plain line', () {
      for (final String code in <String>['en', 'ar']) {
        final AppLocalizations loc = locOf(code);
        for (final String id in kIdsTyped) {
          final String? line = quickChatLine(loc, id);
          expect(line, isNotNull, reason: 'c760 $code $id: has a line');
          expect(
            tableGlyphsIn(line!),
            isEmpty,
            reason:
                'c760 $code $id: quickChatLine must stay plain, got "$line"',
          );
        }
      }
    });
  });

  group('the sheet', () {
    for (final String code in <String>['en', 'ar']) {
      testWidgets(
        'every chip paints its emoji and reads the plain line ($code)',
        (tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          try {
            await openSheet(tester, code);
            final AppLocalizations loc = locOf(code);
            for (final String id in kIdsTyped) {
              final Finder chip = find.byKey(Key('quick-chat-$id'));
              expect(
                chip,
                findsOneWidget,
                reason:
                    'c760 sheet $code $id: chip quick-chat-$id is in the tree',
              );
              await tester.ensureVisible(chip);
              await tester.pump();
              final String line = quickChatLine(loc, id)!;
              expect(
                paints(chip, emojiOf(id)),
                isTrue,
                reason:
                    'c760 sheet $code $id: expected the chip to paint '
                    'U+${emojiOf(id).runes.first.toRadixString(16)}; painted '
                    '"${_rich(chip).map(_plain).join('|')}"',
              );
              final String painted = _rich(chip).map(_plain).join('|');
              expect(
                tableGlyphsIn(painted),
                <String>[emojiOf(id)],
                reason:
                    'c760 sheet $code $id: only its own glyph, painted "$painted"',
              );
              expect(
                tester.getSemantics(chip).label,
                line,
                reason: 'c760 sheet $code $id: the label is the plain line',
              );
            }
          } finally {
            handle.dispose();
          }
        },
      );

      testWidgets('the emoji stands on the start side of the line ($code)', (
        tester,
      ) async {
        await openSheet(tester, code);
        final AppLocalizations loc = locOf(code);
        for (final String id in kIdsTyped) {
          final Finder chip = find.byKey(Key('quick-chat-$id'));
          await tester.ensureVisible(chip);
          await tester.pump();
          final String line = quickChatLine(loc, id)!;
          final c = centres(tester, chip, emojiOf(id), line);
          final bool atStart = code == 'ar'
              ? c.glyph > c.line
              : c.glyph < c.line;
          expect(
            atStart,
            isTrue,
            reason:
                'c760 sheet $code $id: the emoji must be at the start '
                '(${code == 'ar' ? 'right' : 'left'}) of the line; emoji '
                'centre ${c.glyph}, line centre ${c.line}',
          );
        }
      });
    }
  });

  group('SpeechChip', () {
    for (final String code in <String>['en', 'ar']) {
      testWidgets('naturalWidth grows with an emoji, same line ($code)', (
        tester,
      ) async {
        await mountChip(tester, code, (BuildContext context) {
          final AppLocalizations loc = AppLocalizations.of(context);
          for (final String id in kIdsTyped) {
            final String line = quickChatLine(loc, id)!;
            for (final bool compact in <bool>[false, true]) {
              final double plain = SpeechChip.naturalWidth(
                context,
                line,
                compact: compact,
              );
              final double withEmoji = SpeechChip.naturalWidth(
                context,
                line,
                compact: compact,
                emoji: emojiOf(id),
              );
              expect(
                withEmoji,
                greaterThan(plain),
                reason:
                    'c760 naturalWidth $code $id compact=$compact: with '
                    'emoji $withEmoji must exceed without $plain',
              );
              expect(
                SpeechChip.naturalWidth(
                  context,
                  line,
                  compact: compact,
                  emoji: null,
                ),
                plain,
                reason:
                    'c760 naturalWidth $code $id: a null emoji is the old width',
              );
            }
          }
          return const SizedBox.shrink();
        });
      });

      testWidgets(
        'a chip built with an emoji paints it, label unchanged ($code)',
        (tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          try {
            const Key k = Key('c760-lone-chip');
            await mountChip(
              tester,
              code,
              (BuildContext context) => SpeechChip(
                key: k,
                line: 'Plain line',
                emoji: emojiOf('hi'),
                onTap: () {},
              ),
            );
            expect(
              paints(find.byKey(k), emojiOf('hi')),
              isTrue,
              reason: 'c760 lone chip $code: paints the emoji it was given',
            );
            expect(
              tester.getSemantics(find.byKey(k)).label,
              'Plain line',
              reason: 'c760 lone chip $code: label stays the line',
            );
            final c = centres(
              tester,
              find.byKey(k),
              emojiOf('hi'),
              'Plain line',
            );
            expect(
              code == 'ar' ? c.glyph > c.line : c.glyph < c.line,
              isTrue,
              reason:
                  'c760 lone chip $code: emoji at the start, emoji '
                  '${c.glyph}, line ${c.line}',
            );
          } finally {
            handle.dispose();
          }
        },
      );
    }

    testWidgets('no emoji given paints no table glyph', (tester) async {
      const Key k = Key('c760-bare-chip');
      await mountChip(
        tester,
        'en',
        (BuildContext context) =>
            SpeechChip(key: k, line: 'Plain line', onTap: () {}),
      );
      final String painted = _rich(find.byKey(k)).map(_plain).join('|');
      expect(
        painted,
        'Plain line',
        reason: 'c760 bare chip: paints the line and nothing else',
      );
    });
  });

  group('the bubble, direct', () {
    for (final String code in <String>['en', 'ar']) {
      testWidgets(
        'EndCardChatBubble paints the emoji, label stays spoken ($code)',
        (tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          try {
            const String name = 'Bob';
            // Presets are shown in the receiver's locale, so the line in an
            // Arabic bubble is the Arabic one.
            final String line = quickChatLine(locOf(code), 'good_game')!;
            final String glyph = emojiOf('good_game');
            await mountChip(
              tester,
              code,
              (BuildContext context) => EndCardChatBubble(
                seat: 1,
                name: name,
                text: line,
                label: said(name, line),
                serial: 1,
                maxWidth: 320,
                emoji: glyph,
              ),
            );
            await tester.pump(const Duration(milliseconds: 400));
            final Finder bubble = find.byKey(chatLineKey(1));
            expect(
              paints(bubble, glyph),
              isTrue,
              reason: 'c760 bubble $code: paints the emoji it was given',
            );
            expect(
              tester.getSemantics(bubble).label,
              said(name, line),
              reason: 'c760 bubble $code: label is the spoken form, no emoji',
            );
            final c = centres(tester, bubble, glyph, line);
            expect(
              code == 'ar' ? c.glyph > c.line : c.glyph < c.line,
              isTrue,
              reason:
                  'c760 bubble $code: emoji at the start of the line, '
                  'emoji ${c.glyph}, line ${c.line}',
            );
          } finally {
            handle.dispose();
          }
        },
      );
    }

    testWidgets('EndCardChatBubble without an emoji paints no table glyph', (
      tester,
    ) async {
      await mountChip(
        tester,
        'en',
        (BuildContext context) => EndCardChatBubble(
          seat: 1,
          name: 'Bob',
          text: 'hello there',
          label: 'Bob: hello there',
          serial: 1,
          maxWidth: 320,
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tableGlyphsIn(textUnder(tester, find.byKey(chatLineKey(1)))),
        isEmpty,
        reason: 'c760 bubble without emoji: no glyph from the table',
      );
    });

    test('EndCardChatLine takes an optional emoji, default null', () {
      const EndCardChatLine bare = EndCardChatLine(
        seat: 1,
        name: 'Bob',
        text: 'x',
        serial: 1,
      );
      expect(
        bare.emoji,
        isNull,
        reason: 'c760: EndCardChatLine.emoji defaults null',
      );
      final EndCardChatLine with_ = EndCardChatLine(
        seat: 1,
        name: 'Bob',
        text: 'x',
        serial: 1,
        emoji: emojiOf('hi'),
      );
      expect(
        with_.emoji,
        emojiOf('hi'),
        reason: 'c760: EndCardChatLine keeps it',
      );
    });
  });

  group('the game screen', () {
    for (final String code in <String>['en', 'ar']) {
      testWidgets(
        'a received preset paints its emoji, label has none ($code)',
        (tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          try {
            final EndGame g = await openPlaying(
              tester,
              'c760 received preset $code',
              locale: Locale(code),
            );
            final AppLocalizations loc = locOf(code);
            for (final String id in kIdsTyped) {
              await g.emote(1, id);
              await g.at(400);
              final Finder bubble = find.byKey(chatLineKey(1));
              final String line = quickChatLine(loc, id)!;
              expect(
                bubble,
                findsOneWidget,
                reason: g.why('$id: end-card-chat-1 is on screen'),
              );
              final bool painted = paints(bubble, emojiOf(id));
              if (!painted) {
                // The emoji yields before the line is cut (order 760b): no
                // emoji is accepted only for a line that does not fit with
                // it, and then the line must be whole.
                expect(
                  emojiCannotFit(bubble, emojiOf(id), line),
                  isTrue,
                  reason: g.why(
                    '$id: the bubble has no emoji but "$line" fits with it '
                    'in ${bubbleTextRoom(bubble, line)} dp; painted '
                    '"${textUnder(tester, bubble)}"',
                  ),
                );
                // Ellipsized only when the bare line alone does not fit the
                // room the bubble really has.
                expect(
                  lineIsWhole(bubble, line) || !bareLineFits(bubble, line),
                  isTrue,
                  reason: g.why(
                    '$id: without its emoji the bare line fits the real room '
                    '${bubbleTextRoom(bubble, line)} dp (width '
                    '${textWidthLike(bubble, line, line)}) yet is ellipsized; '
                    'painted "${textUnder(tester, bubble)}"',
                  ),
                );
              }
              expect(
                tableGlyphsIn(textUnder(tester, bubble)),
                painted ? <String>[emojiOf(id)] : isEmpty,
                reason: g.why('$id: only its own glyph in the bubble'),
              );
              final String label = tester.getSemantics(bubble).label;
              expect(
                label,
                said('Bob', line),
                reason: g.why('$id: the label is the plain spoken form'),
              );
              expect(
                tableGlyphsIn(label),
                isEmpty,
                reason: g.why('$id: no emoji in the label "$label"'),
              );
              await g.at(1300);
            }
            await g.done();
          } finally {
            handle.dispose();
          }
        },
      );

      testWidgets('my own preset paints its emoji too ($code)', (tester) async {
        final EndGame g = await openPlaying(
          tester,
          'c760 own preset $code',
          locale: Locale(code),
        );
        await g.emote(0, 'sakhnoo');
        await g.at(400);
        expect(
          paints(find.byKey(chatLineKey(0)), emojiOf('sakhnoo')),
          isTrue,
          reason: g.why('own sakhnoo shows its emoji'),
        );
        await g.done();
      });

      testWidgets('a typed line shows no glyph from the table ($code)', (
        tester,
      ) async {
        final EndGame g = await openPlaying(
          tester,
          'c760 typed line $code',
          locale: Locale(code),
        );
        const String typed = 'hello there';
        await g.s.push('say', <String, Object?>{'seat': 1, 'text': typed});
        await g.s.pump(const Duration(milliseconds: 400));
        final Finder bubble = find.byKey(chatLineKey(1));
        expect(
          bubble,
          findsOneWidget,
          reason: g.why('fixture: the typed line is on screen'),
        );
        expect(
          textUnder(tester, bubble),
          contains(typed),
          reason: g.why('fixture: the bubble reads the typed text'),
        );
        expect(
          tableGlyphsIn(textUnder(tester, bubble)),
          isEmpty,
          reason: g.why(
            'a typed line never gets an emoji, painted '
            '"${textUnder(tester, bubble)}"',
          ),
        );
        await g.done();
      });
    }

    testWidgets('a typed line whose text is a preset line still has no emoji', (
      tester,
    ) async {
      final EndGame g = await openPlaying(tester, 'c760 typed lookalike');
      await g.s.push('say', <String, Object?>{'seat': 1, 'text': 'Good game'});
      await g.s.pump(const Duration(milliseconds: 400));
      expect(
        tableGlyphsIn(textUnder(tester, find.byKey(chatLineKey(1)))),
        isEmpty,
        reason: g.why('typed "Good game" is typed, not the preset: no emoji'),
      );
      await g.done();
    });
  });

  group('the end card quick replies', () {
    for (final String code in <String>['en', 'ar']) {
      for (final (String, EndKind, List<String>) variant
          in <(String, EndKind, List<String>)>[
            ('winner', EndKind.winner, kWinnerReplies),
            ('loser', EndKind.loser, kLoserReplies),
            ('ended', EndKind.ended, kEndedReplies),
          ]) {
        testWidgets('${variant.$1} chips paint emoji, label plain ($code)', (
          tester,
        ) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          try {
            final EndGame g = await openFinished(
              tester,
              'c760 end card ${variant.$1} $code',
              kind: variant.$2,
              locale: Locale(code),
            );
            final AppLocalizations loc = locOf(code);
            expect(
              replyIds(tester),
              variant.$3,
              reason: g.why(
                'fixture: the reply chips of the ${variant.$1} card',
              ),
            );
            for (final String id in variant.$3) {
              await tester.ensureVisible(find.byKey(replyKey(id)));
            }
            await tester.pump();
            final List<String> withGlyph = <String>[
              for (final String id in variant.$3)
                if (paints(find.byKey(replyKey(id)), emojiOf(id))) id,
            ];
            // All or none across the row (order 760b B3). None is accepted
            // only when the row with every emoji is wider than the Wrap's
            // room, both read from the rendered tree and the real chips.
            final bool none = withGlyph.isEmpty;
            if (withGlyph.isNotEmpty && withGlyph.length != variant.$3.length) {
              fail(
                g.why(
                  'the emoji is all or none across the row: painted on '
                  '$withGlyph of ${variant.$3}',
                ),
              );
            }
            if (none) {
              final BuildContext ctx = tester.element(
                find.byKey(replyKey(variant.$3.first)),
              );
              // The Wrap's room: the cap each chip is given by the Wrap.
              final double room = tester
                  .widget<ConstrainedBox>(
                    find
                        .ancestor(
                          of: find.byKey(replyKey(variant.$3.first)),
                          matching: find.byType(ConstrainedBox),
                        )
                        .first,
                  )
                  .constraints
                  .maxWidth;
              // 8 dp is the normal chip gap (kSpace2).
              double rowWith = 8.0 * (variant.$3.length - 1);
              for (final String id in variant.$3) {
                rowWith += SpeechChip.naturalWidth(
                  ctx,
                  quickChatLine(loc, id)!,
                  compact: false,
                  emoji: emojiOf(id),
                );
              }
              expect(
                rowWith,
                greaterThan(room),
                reason: g.why(
                  'no chip paints its emoji, but the row with every emoji '
                  '($rowWith dp) fits the Wrap room ($room dp): the emoji '
                  'may only drop when the row would not fit with it',
                ),
              );
            }
            for (final String id in variant.$3) {
              final Finder chip = find.byKey(replyKey(id));
              final String line = quickChatLine(loc, id)!;
              final String label = tester.getSemantics(chip).label;
              expect(
                label,
                line,
                reason: g.why('$id: label is the plain line'),
              );
              expect(
                tableGlyphsIn(label),
                isEmpty,
                reason: g.why('$id: no emoji in the label "$label"'),
              );
              if (!none) {
                final c = centres(tester, chip, emojiOf(id), line);
                expect(
                  code == 'ar' ? c.glyph > c.line : c.glyph < c.line,
                  isTrue,
                  reason: g.why(
                    '$id: emoji at the start side; emoji ${c.glyph}, '
                    'line ${c.line}',
                  ),
                );
              }
            }
            await g.done();
          } finally {
            handle.dispose();
          }
        });
      }
    }

    testWidgets('the replies still fit one row or wrap cleanly at 1.0 scale', (
      tester,
    ) async {
      final EndGame g = await openFinished(tester, 'c760 loser row');
      final List<Rect> rects = <Rect>[
        for (final String id in kLoserReplies)
          tester.getRect(find.byKey(replyKey(id))),
      ];
      for (final Rect r in rects) {
        expect(
          r.right,
          lessThanOrEqualTo(360.0 + 0.5),
          reason: g.why('a reply chip stays inside the 360 dp screen: $r'),
        );
        expect(
          r.left,
          greaterThanOrEqualTo(-0.5),
          reason: g.why('a reply chip stays inside the screen: $r'),
        );
      }
      await g.done();
    });
  });
}
