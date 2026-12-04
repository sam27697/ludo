// Order 746t: proof for PROTOCOL section 41 (five more quick messages,
// X248), written from the section alone.
//
//   - client kQuickChatIds equals the server's emoteIds, in content and
//     order, read from the server's source text (the packages do not import
//     each other), and both equal the ids of section 41 rule 1;
//   - quickChatLine gives the rule 2 text for the five new ids in both
//     locales and null for near misses;
//   - the sheet shows seventeen chips and the mute row at 360x640 at text
//     scale 2.0 in both locales, without an overflow, and scrolls;
//   - the game screen ignores a push whose id is outside the set.
//
// The strings are typed from the section 41 table on purpose, not read from
// the ARB files the product writes.
//
// Every failure reason names the scenario so a red case replays from its
// message: the file, the locale and the scale are all in it.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/chat_bubble.dart' show EndCardChatBubble;
import 'package:ludo_client/src/quick_chat.dart';

import 'support/c468_harness.dart';
import 'support/end_card_chat_harness.dart' show loadAppFonts;
import 'support/roll_tray_harness.dart';

const List<String> _oldTwelve = <String>[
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
];

const List<(String, String, String)> _newFive = <(String, String, String)>[
  ('race_me', 'Catch me if you can', 'سبقيني لاحقك'),
  ('sparrow', 'Little bird!', 'عصفوور'),
  ('sakhnoo', 'Sakhnooo', 'سخنووو'),
  ('qalo', 'Tell him I\'m after him', 'قلو لاطيلك - قلو صاحيلك'),
  ('whose_are_you', 'Whose side are you on?', 'تبع مين انت ياعمي'),
];

List<String> get _seventeen => <String>[
  ..._oldTwelve,
  for (final (String, String, String) r in _newFive) r.$1,
];

/// The ids inside `const Set<String> emoteIds = <String>{ ... };` in the
/// server source, in source order.
List<String> _serverIds() {
  final List<File> candidates = <File>[
    File('../ludo_server/lib/src/emote.dart'),
    File('packages/ludo_server/lib/src/emote.dart'),
  ];
  final File file = candidates.firstWhere(
    (File f) => f.existsSync(),
    orElse: () => throw StateError(
      'c746: server emote.dart not found from ${Directory.current.path}',
    ),
  );
  final String src = file.readAsStringSync();
  final RegExpMatch? m = RegExp(r'emoteIds\s*=\s*<String>\{([^}]*)\}')
      .firstMatch(src);
  if (m == null) {
    throw StateError('c746: no emoteIds set literal in ${file.path}');
  }
  return RegExp(r"'([^']*)'")
      .allMatches(m.group(1)!)
      .map((RegExpMatch x) => x.group(1)!)
      .toList();
}

Future<void> _openSheet(
  WidgetTester tester, {
  required Locale locale,
  required double scale,
  List<String>? picks,
}) async {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    rollTrayHarness(
      Scaffold(
        body: Builder(
          builder: (BuildContext context) => Center(
            child: TextButton(
              key: const Key('c746-open'),
              onPressed: () => showQuickChatSheet(
                context,
                onPick: (String id) => picks?.add(id),
                muted: ValueNotifier<bool>(false),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      locale: locale,
      textScale: scale,
    ),
  );
  await tester.pump();
  await tester.tap(find.byKey(const Key('c746-open')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  // The bubble widths are only real with the app fonts, as in the other
  // chat width proofs.
  setUpAll(loadAppFonts);

  group('746 ids', () {
    test('the server set is the seventeen of section 41 rule 1, in order', () {
      expect(
        _serverIds(),
        _seventeen,
        reason:
            'c746 server emoteIds: expected the twelve then race_me, '
            'sparrow, sakhnoo, qalo, whose_are_you',
      );
    });

    test('client kQuickChatIds equals server emoteIds, content and order', () {
      final List<String> server = _serverIds();
      expect(
        kQuickChatIds,
        server,
        reason:
            'c746 parity: client kQuickChatIds $kQuickChatIds, server '
            'emoteIds $server; they must be the same seventeen ids in the '
            'same order',
      );
      expect(kQuickChatIds.length, 17, reason: 'c746: seventeen ids');
      expect(
        kQuickChatIds.toSet().length,
        17,
        reason: 'c746: no id repeated in $kQuickChatIds',
      );
      expect(kQuickChatIds.sublist(12), <String>[
        for (final (String, String, String) r in _newFive) r.$1,
      ], reason: 'c746: the five new ids come last, in rule 1 order');
    });
  });

  group('746 lines', () {
    for (final String code in const <String>['en', 'ar']) {
      final bool ar = code == 'ar';
      test('the five new ids give the rule 2 text in $code', () async {
        final AppLocalizations loc = await AppLocalizations.delegate.load(
          Locale(code),
        );
        for (final (String, String, String) r in _newFive) {
          expect(
            quickChatLine(loc, r.$1),
            ar ? r.$3 : r.$2,
            reason:
                'c746 quickChatLine($code, ${r.$1}) must be '
                '"${ar ? r.$3 : r.$2}"',
          );
        }
      });

      test('null for the near misses of the new ids in $code', () async {
        final AppLocalizations loc = await AppLocalizations.delegate.load(
          Locale(code),
        );
        for (final String bad in const <String>[
          'RACE_ME',
          'Race_me',
          'race-me',
          'raceme',
          'race_me ',
          ' sparrow',
          'Sparrow',
          'sakhnooo',
          'Qalo',
          'whoseareyou',
          'whose_are_you_',
          'chatRaceMe',
          'chatSparrow',
          '',
          'nope',
        ]) {
          expect(
            quickChatLine(loc, bad),
            isNull,
            reason: 'c746 quickChatLine($code, "$bad") must be null',
          );
        }
      });

      test(
        'every one of the seventeen has a non-empty line in $code',
        () async {
          final AppLocalizations loc = await AppLocalizations.delegate.load(
            Locale(code),
          );
          for (final String id in _seventeen) {
            final String? line = quickChatLine(loc, id);
            expect(
              line == null || line.trim().isEmpty,
              isFalse,
              reason: 'c746 quickChatLine($code, $id) is "$line"',
            );
          }
        },
      );
    }
  });

  group('746 sheet at 360x640', () {
    for (final String code in const <String>['en', 'ar']) {
      for (final double scale in const <double>[1.0, 2.0]) {
        testWidgets(
          'seventeen chips and the mute row, $code, text scale $scale, '
          'no overflow',
          (tester) async {
            final String scenario = '746 sheet $code scale $scale 360x640';
            await _openSheet(tester, locale: Locale(code), scale: scale);
            expect(
              find.byKey(const Key('quick-chat-sheet')),
              findsOneWidget,
              reason: '$scenario: the sheet is on screen',
            );
            final List<String> ids = <String>[
              for (final Element e
                  in find
                      .byWidgetPredicate(
                        (Widget w) =>
                            w.key is ValueKey<String> &&
                            (w.key! as ValueKey<String>).value.startsWith(
                              'quick-chat-',
                            ) &&
                            _seventeen.contains(
                              (w.key! as ValueKey<String>).value.substring(11),
                            ),
                      )
                      .evaluate())
                (e.widget.key! as ValueKey<String>).value.substring(11),
            ];
            expect(
              ids,
              _seventeen,
              reason: '$scenario: chips in the order of rule 1, got $ids',
            );
            final Finder mute = find.byKey(const Key('quick-chat-mute'));
            expect(
              mute,
              findsOneWidget,
              reason: '$scenario: the mute row is in the sheet',
            );
            expect(
              find.descendant(
                of: find.byKey(const Key('quick-chat-sheet')),
                matching: find.byType(Scrollable),
              ),
              findsWidgets,
              reason: '$scenario: the sheet scrolls',
            );
            await tester.ensureVisible(mute);
            await tester.pump();
            expect(
              tester.takeException(),
              isNull,
              reason: '$scenario: no overflow or other exception',
            );
            final Rect screen = Offset.zero & const Size(360, 640);
            final Rect r = tester.getRect(mute);
            expect(
              screen.contains(r.center),
              isTrue,
              reason: '$scenario: mute row at $r is reachable inside $screen',
            );
            for (final String id in _seventeen) {
              final Finder chip = find.byKey(Key('quick-chat-$id'));
              await tester.ensureVisible(chip);
              await tester.pump();
              final Rect c = tester.getRect(chip);
              expect(
                c.left >= -0.01 && c.right <= 360.01,
                isTrue,
                reason: '$scenario: chip $id at $c is wider than the screen',
              );
              expect(
                tester.takeException(),
                isNull,
                reason: '$scenario: exception after scrolling to chip $id',
              );
            }
          },
        );
      }
    }
  });

  group('746 sheet cap at 360x640', () {
    for (final String code in const <String>['en', 'ar']) {
      for (final double scale in const <double>[1.0, 2.0]) {
        final String scenario = '746 cap $code scale $scale 360x640';
        testWidgets('height cap, barrier, pinned mute row, last chip: '
            '$code scale $scale', (tester) async {
          final List<String> picks = <String>[];
          await _openSheet(
            tester,
            locale: Locale(code),
            scale: scale,
            picks: picks,
          );
          final Finder sheet = find.byKey(const Key('quick-chat-sheet'));
          final Rect box = tester.getRect(sheet);
          expect(
            box.height,
            lessThanOrEqualTo((scale <= 1.3 ? 0.7 : 0.9) * 640 + 0.5),
            reason:
                '$scenario: sheet $box is taller than the cap: 0.7 * 640 + '
                '0.5 at scale 1.0, 0.9 * 640 + 0.5 at scale 2.0',
          );
          final Finder mute = find.byKey(const Key('quick-chat-mute'));
          final Rect m = tester.getRect(mute);
          expect(
            (Offset.zero & const Size(360, 640)).contains(m.center) &&
                m.bottom <= 640.01 &&
                m.top >= box.top,
            isTrue,
            reason:
                '$scenario: mute row $m is not on screen inside the '
                'sheet $box without scrolling',
          );
          // The last chip is reachable by dragging the chips, then tapped.
          final Finder last = find.byKey(const Key('quick-chat-whose_are_you'));
          final Finder scroller = find.ancestor(
            of: find.byKey(const Key('quick-chat-hi')),
            matching: find.byType(Scrollable),
          );
          expect(
            scroller,
            findsWidgets,
            reason: '$scenario: no scrollable holds the chips',
          );
          final Finder drag = scroller.first;
          int drags = 0;
          while (drags < 40 &&
              !(tester.getRect(last).bottom <=
                      tester.getRect(drag).bottom + 0.5 &&
                  tester.getRect(last).top >= tester.getRect(drag).top - 0.5)) {
            await tester.drag(drag, const Offset(0, -80));
            await tester.pump();
            drags++;
          }
          expect(
            tester.getRect(last).bottom,
            lessThanOrEqualTo(tester.getRect(drag).bottom + 0.5),
            reason: '$scenario: last chip not reached after $drags drags',
          );
          expect(
            (Offset.zero & const Size(360, 640)).contains(
              tester.getRect(mute).center,
            ),
            isTrue,
            reason: '$scenario: mute row left the screen while scrolling',
          );
          expect(
            tester.getRect(drag).height,
            greaterThanOrEqualTo(48.0),
            reason:
                '$scenario: the chip viewport is only '
                '${tester.getRect(drag).height} dp tall, under one chip; '
                'the pinned rows leave no room for the chips (viewport '
                '${tester.getRect(drag)}, mute row $m, sheet $box)',
          );
          await tester.tap(last);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(picks, <String>[
            'whose_are_you',
          ], reason: '$scenario: tapping the last chip picked $picks');
        });

        testWidgets('barrier tap above the sheet closes it: $code '
            'scale $scale', (tester) async {
          final List<String> picks = <String>[];
          await _openSheet(
            tester,
            locale: Locale(code),
            scale: scale,
            picks: picks,
          );
          final Rect box = tester.getRect(
            find.byKey(const Key('quick-chat-sheet')),
          );
          expect(
            box.top,
            greaterThan(1.0),
            reason: '$scenario: no barrier above the sheet $box',
          );
          await tester.tapAt(Offset(180, box.top / 2));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(
            find.byKey(const Key('quick-chat-sheet')),
            findsNothing,
            reason:
                '$scenario: barrier tap at y=${box.top / 2} left the '
                'sheet open',
          );
          expect(picks, isEmpty, reason: '$scenario: barrier tap picked');
        });
      }
    }
  });

  group('746 no phrase ellipsizes at scale 1.0', () {
    for (final String code in const <String>['en', 'ar']) {
      testWidgets('all seventeen bubbles are narrower than their cap: $code', (
        tester,
      ) async {
        phoneSurface(tester);
        final RollTrayDrive drive = await connectPlaying(
          tester,
          turn: awaitRollTurn(2),
          seats: quadSeats(mySeat: 0),
          mySeat: 0,
          players: 4,
        );
        await mountGame(tester, drive, locale: Locale(code));
        final Scn s = Scn('746 natural width $code', tester, drive);
        for (final String id in _seventeen) {
          await s.pushEmote(2, id);
          await s.pump(const Duration(milliseconds: 400));
          final Finder bubble = find.byKey(const Key('end-card-chat-2'));
          expect(
            bubble,
            findsOneWidget,
            reason: '746 natural width $code $id: no bubble is up',
          );
          final double cap = tester.widget<EndCardChatBubble>(bubble).maxWidth;
          final double width = tester.getRect(bubble).width;
          expect(
            width,
            lessThan(cap),
            reason:
                '746 natural width $code $id: bubble is $width wide and the '
                'cap is $cap, so the line is cut with an ellipsis at scale 1.0',
          );
          await s.pump(const Duration(milliseconds: 2500));
        }
        await releaseGame(tester, drive);
      });
    }
  });

  group('746 game screen', () {
    testWidgets('a push with an id outside the set is ignored without an '
        'exception', (tester) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await connectPlaying(
        tester,
        turn: awaitRollTurn(2),
        seats: pairSeats(mySeat: 0),
        mySeat: 0,
        players: 2,
      );
      await mountGame(tester, drive);
      final Scn s = Scn('746 unknown push', tester, drive);
      for (final Object? bad in <Object?>[
        'RACE_ME',
        'whose_are_you_2',
        '',
        'nope',
        7,
        null,
      ]) {
        await s.pushEmote(2, bad);
        expect(
          find.byKey(const Key('end-card-chat-2')),
          findsNothing,
          reason: '746 unknown push: id $bad must show no line',
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '746 unknown push: id $bad must not throw',
        );
      }
      await s.pushEmote(2, 'sparrow');
      expect(
        find.byKey(const Key('end-card-chat-2')),
        findsOneWidget,
        reason: '746 unknown push: a known new id after the bad ones shows',
      );
      await releaseGame(tester, drive);
    });
  });
}
