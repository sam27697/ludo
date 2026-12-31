// Proof for the fewer taps home: three play buttons (Random game, Play with
// friends, Play the computer), the name on a chip at the top that opens a
// small rename dialog, and a play button tapped with no name asking for one
// and then carrying on into what was tapped.
//
// Every row runs in English and Arabic at 320x640 and at 412x915 over a real
// HomeScreen on the project's fake transport. Taps on a path are counted
// (doctrine P5) and the count is asserted, so a tap added to a path fails.
// A failure names the variant, the row and the command that reruns it.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/game_screen.dart';
import 'package:ludo_client/src/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c701_harness.dart';
import 'support/home_flow.dart';

const String _file = 'home_fewer_taps_test.dart';
const String _savedName = 'Nour';
const Map<String, Object> _savedNamePrefs = <String, Object>{
  'session.lastName': _savedName,
  'player_rules_agreed': true,
};
const Map<String, Object> _agreedPrefs = <String, Object>{
  'player_rules_agreed': true,
};

void row(
  String name,
  Future<void> Function(C701Rig rig) body, {
  List<C701Variant> variants = kVariants,
}) {
  for (final C701Variant v in variants) {
    final String full = '${v.id}: $name';
    testWidgets(full, (WidgetTester tester) async {
      final C701Rig rig = C701Rig(tester, v, file: _file, row: full);
      await runRow(rig, () => body(rig));
    });
  }
}

final List<C701Variant> _arabic = <C701Variant>[
  for (final C701Variant v in kVariants)
    if (v.lang == 'ar') v,
];

Future<String?> _storedName() async =>
    (await SharedPreferences.getInstance()).getString('session.lastName');

/// The computer room as a game that awaits the player's seed answers
/// `play_computer`: this player at seat 0, a bot in every other seat.
Map<String, Object?> _computerRoom(C701Rig r, int players) {
  final Map<String, Object?> room = r.roomJson(
    players: players,
    open: false,
    mySeat: 0,
  );
  room['seats'] = <Map<String, Object?>>[
    r.seatJson(0, r.defaultName),
    for (int s = 1; s < players; s++) r.seatJson(s, 'Bot $s'),
  ];
  return room;
}

/// Expects the name dialog up, with Save reading [save].
void _expectDialog(C701Rig r, String save, String when) {
  expect(
    find.byKey(homeNameDialogKey),
    findsOneWidget,
    reason: 'expected the name dialog $when. ${r.repro}',
  );
  expect(
    find.descendant(of: find.byKey(homeNameSaveKey), matching: find.text(save)),
    findsOneWidget,
    reason: 'expected Save to read "$save" $when. ${r.repro}',
  );
}

/// Types [name] into the open dialog and taps Save, counted as a tap.
Future<void> _saveName(C701Rig r, String name) async {
  await r.tester.enterText(find.byKey(homeNameFieldKey), name);
  await r.tester.pump();
  await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
  await pumpUntilGone(
    r.tester,
    find.byKey(homeNameDialogKey),
    what: 'the name dialog after Save. ${r.repro}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Random game', () {
    row('one tap sends find_game and shows the waiting line', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.enterQueue();
      final List<Map<String, Object?>> finds = r.sent('find_game');
      expect(
        finds,
        hasLength(1),
        reason: 'expected one find_game, got ${finds.length}. ${r.repro}',
      );
      final Map<String, Object?> d = finds.single['d']! as Map<String, Object?>;
      expect(
        d['name'],
        _savedName,
        reason: 'find_game must carry the saved name, got $d. ${r.repro}',
      );
      expect(
        find.byKey(joinSheetKey),
        findsNothing,
        reason: 'Random game must not go through a sheet. ${r.repro}',
      );
      expect(
        r.taps,
        1,
        reason: 'P5: Random game is one tap, took ${r.taps}. ${r.repro}',
      );
    });
  });

  group('Play the computer', () {
    for (final int n in <int>[2, 4]) {
      row('two taps start a $n-player computer game', (C701Rig r) async {
        await r.mount(prefs: _savedNamePrefs);
        await r.tap(
          find.byKey(homeComputerButtonKey),
          what: 'home-computer-button',
        );
        final Key pick = n == 2 ? vsComputerTwoKey : vsComputerFourKey;
        await pumpUntilAtRest(
          r.tester,
          find.byKey(pick),
          what: 'vs-computer-$n. ${r.repro}',
        );
        expect(
          find.byKey(vsComputerBackKey),
          findsNothing,
          reason:
              'opened from home the computer choice has no way back to a '
              'waiting line it never joined. ${r.repro}',
        );
        expect(
          r.sent('find_game'),
          isEmpty,
          reason: 'Play the computer must not join the line. ${r.repro}',
        );
        await r.tap(find.byKey(pick), what: 'vs-computer-$n');
        await r.waitUntil(
          () => r.sent('play_computer').isNotEmpty,
          'a play_computer after vs-computer-$n',
        );
        final List<Map<String, Object?>> plays = r.sent('play_computer');
        expect(
          plays,
          hasLength(1),
          reason: 'expected one play_computer, got ${plays.length}. ${r.repro}',
        );
        final Map<String, Object?> d =
            plays.single['d']! as Map<String, Object?>;
        expect(
          d['players'],
          n,
          reason: 'players must be $n, got $d. ${r.repro}',
        );
        expect(
          d['name'],
          _savedName,
          reason: 'play_computer must carry the saved name, got $d. ${r.repro}',
        );
        expect(
          r.taps,
          2,
          reason:
              'P5: Play the computer and a player count is two taps, took '
              '${r.taps}. ${r.repro}',
        );
        expect(
          find.byKey(const Key('queue-computer-starting')),
          findsOneWidget,
          reason:
              'after the pick the sheet must say the board is being set '
              'up. ${r.repro}',
        );

        await r.push('seat_assigned', <String, Object?>{
          'seat': 0,
          'seat_token': 'tok-fewer-taps-$n',
        });
        await r.push(
          'room',
          _computerRoom(r, n),
          re: r.idOfLast('play_computer'),
        );
        await r.tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(queueSheetKey),
          findsOneWidget,
          reason: 'the sheet must hold while the room is in LOBBY. ${r.repro}',
        );
        await r.push('game_started', <String, Object?>{
          'turn': 0,
          'game_id': '0123456789abcdef',
          'client_seeds': '0:seed-a|1:seed-b',
          'seq': 2,
        });
        await r.waitUntil(
          () => find.byType(GameScreen).evaluate().isNotEmpty,
          'the board after game_started',
        );
        await pumpUntilGone(
          r.tester,
          find.byKey(queueSheetKey),
          what: 'the computer sheet after game_started. ${r.repro}',
        );
      });
    }

    row('back before a pick closes the sheet and sends nothing', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.tap(
        find.byKey(homeComputerButtonKey),
        what: 'home-computer-button',
      );
      await pumpUntilAtRest(
        r.tester,
        find.byKey(vsComputerTwoKey),
        what: 'vs-computer-2. ${r.repro}',
      );
      await backOutOfSheet(r.tester, queueSheetKey);
      await r.tester.pump(const Duration(seconds: 1));
      expect(
        r.sent('play_computer'),
        isEmpty,
        reason: 'back must start no game. ${r.repro}',
      );
      expect(
        find.byKey(homeComputerButtonKey),
        findsOneWidget,
        reason: 'home must be back. ${r.repro}',
      );
    });
    row('a tap outside before a pick closes the sheet and keeps home', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.tap(
        find.byKey(homeComputerButtonKey),
        what: 'home-computer-button',
      );
      await pumpUntilAtRest(
        r.tester,
        find.byKey(vsComputerTwoKey),
        what: 'vs-computer-2. ${r.repro}',
      );
      await r.tester.tapAt(const Offset(4, 4));
      await r.tester.pump();
      await pumpUntilGone(
        r.tester,
        find.byKey(queueSheetKey),
        what: 'the computer sheet after a tap outside. ${r.repro}',
      );
      await r.tester.pump(const Duration(seconds: 1));
      expect(
        r.sent('play_computer'),
        isEmpty,
        reason: 'a tap outside must start no game. ${r.repro}',
      );
      expect(
        find.byKey(homeComputerButtonKey),
        findsOneWidget,
        reason:
            'closing the sheet must leave home up; the retired controller '
            'must not pop a second route. ${r.repro}',
      );
    });
  });

  group('Play with friends', () {
    row('one sheet offers create a room and join with a code', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.openJoinSheet();
      Finder inSheet(Finder f) =>
          find.descendant(of: find.byKey(joinSheetKey), matching: f);
      expect(
        inSheet(find.text(r.loc.friendsSheetTitle)),
        findsOneWidget,
        reason:
            'the sheet must be titled "${r.loc.friendsSheetTitle}". '
            '${r.repro}',
      );
      expect(
        inSheet(find.byKey(friendsCreateTileKey)),
        findsOneWidget,
        reason: 'the sheet must offer friends-create-tile. ${r.repro}',
      );
      expect(
        inSheet(find.byKey(joinCodeTileKey)),
        findsOneWidget,
        reason: 'the sheet must offer join-code-tile. ${r.repro}',
      );
      expect(
        find.descendant(
          of: find.byKey(friendsCreateTileKey),
          matching: find.text(r.loc.homeCreateRoomButton),
        ),
        findsOneWidget,
        reason:
            'the create tile must read "${r.loc.homeCreateRoomButton}". '
            '${r.repro}',
      );
      expect(
        r.transports,
        isEmpty,
        reason: 'opening the sheet must open no connection. ${r.repro}',
      );

      await r.tap(
        find.byKey(friendsCreateTileKey),
        what: 'friends-create-tile',
      );
      await pumpUntilFound(
        r.tester,
        find.byKey(createRoomSheetKey),
        what: 'the create sheet after friends-create-tile. ${r.repro}',
      );
      expect(
        find.byKey(createOpenTileKey),
        findsOneWidget,
        reason: 'the create sheet must keep its open tile. ${r.repro}',
      );
      expect(
        find.byKey(createFriendsTileKey),
        findsOneWidget,
        reason: 'the create sheet must keep its friends tile. ${r.repro}',
      );
    });

    row('the code tile swaps the sheet to the code entry', (C701Rig r) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.openCodeEntryCounted();
      expect(
        find.descendant(
          of: find.byKey(joinSheetKey),
          matching: find.byKey(roomCodeFieldKey),
        ),
        findsOneWidget,
        reason: 'the code field must be in the friends sheet. ${r.repro}',
      );
      expect(
        r.taps,
        2,
        reason:
            'P5: Play with friends and the code tile are two taps, took '
            '${r.taps}. ${r.repro}',
      );
    });
  });

  group('no name yet', () {
    row('Random game asks for a name, then joins the line with it', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _agreedPrefs);
      await r.tap(find.byKey(homeRandomButtonKey), what: 'home-random-button');
      await r.tester.pump(const Duration(milliseconds: 400));
      _expectDialog(r, r.loc.homeRenameSaveAndPlay, 'after Random game');
      expect(
        r.transports,
        isEmpty,
        reason: 'nothing may be sent before a name. ${r.repro}',
      );
      await _saveName(r, 'Karim');
      await pumpUntilFound(
        r.tester,
        find.byKey(queueSheetKey),
        what: 'the waiting line after the name was saved. ${r.repro}',
      );
      await r.waitUntil(
        () => r.sent('find_game').isNotEmpty,
        'a find_game after the name was saved',
      );
      final Map<String, Object?> d =
          r.sent('find_game').single['d']! as Map<String, Object?>;
      expect(
        d['name'],
        'Karim',
        reason: 'find_game must carry the saved name, got $d. ${r.repro}',
      );
      expect(
        await _storedName(),
        'Karim',
        reason: 'the name must be remembered. ${r.repro}',
      );
      expect(
        r.taps,
        2,
        reason:
            'P5: Random game then Save and play is two taps, took '
            '${r.taps}. ${r.repro}',
      );
    });

    row('Play with friends asks for a name, then opens its sheet', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _agreedPrefs);
      await r.tap(
        find.byKey(homeFriendsButtonKey),
        what: 'home-friends-button',
      );
      await r.tester.pump(const Duration(milliseconds: 400));
      _expectDialog(r, r.loc.homeRenameSaveAndPlay, 'after Play with friends');
      expect(
        find.byKey(joinSheetKey),
        findsNothing,
        reason: 'the sheet must wait for the name. ${r.repro}',
      );
      await _saveName(r, 'Karim');
      await pumpUntilFound(
        r.tester,
        find.byKey(joinSheetKey),
        what: 'the friends sheet after the name was saved. ${r.repro}',
      );
    });

    row('Play the computer asks for a name, then offers the player count', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _agreedPrefs);
      await r.tap(
        find.byKey(homeComputerButtonKey),
        what: 'home-computer-button',
      );
      await r.tester.pump(const Duration(milliseconds: 400));
      _expectDialog(r, r.loc.homeRenameSaveAndPlay, 'after Play the computer');
      await _saveName(r, 'Karim');
      await pumpUntilAtRest(
        r.tester,
        find.byKey(vsComputerFourKey),
        what: 'vs-computer-4 after the name was saved. ${r.repro}',
      );
      await r.tap(find.byKey(vsComputerFourKey), what: 'vs-computer-4');
      await r.waitUntil(
        () => r.sent('play_computer').isNotEmpty,
        'a play_computer after vs-computer-4',
      );
      final Map<String, Object?> d =
          r.sent('play_computer').single['d']! as Map<String, Object?>;
      expect(
        d['name'],
        'Karim',
        reason: 'play_computer must carry the saved name, got $d. ${r.repro}',
      );
    });

    row('Cancel goes back home and starts nothing', (C701Rig r) async {
      await r.mount();
      await r.tap(find.byKey(homeRandomButtonKey), what: 'home-random-button');
      await r.tester.pump(const Duration(milliseconds: 400));
      await r.tap(find.byKey(homeNameCancelKey), what: 'home-name-cancel');
      await pumpUntilGone(
        r.tester,
        find.byKey(homeNameDialogKey),
        what: 'the name dialog after Cancel. ${r.repro}',
      );
      await r.tester.pump(const Duration(seconds: 1));
      expect(
        find.byKey(queueSheetKey),
        findsNothing,
        reason: 'Cancel must not join the line. ${r.repro}',
      );
      expect(
        r.transports,
        isEmpty,
        reason: 'Cancel must open no connection. ${r.repro}',
      );
      expect(
        nameOnChip(r.tester),
        isEmpty,
        reason: 'Cancel must leave no name. ${r.repro}',
      );
    });
  });

  group('the name chip', () {
    row('shows the saved name and renames it, remembered across launches', (
      C701Rig r,
    ) async {
      final SemanticsHandle handle = r.tester.ensureSemantics();
      await r.mount(prefs: _savedNamePrefs);
      expect(
        nameOnChip(r.tester),
        _savedName,
        reason: 'the chip must show the saved name. ${r.repro}',
      );
      expect(
        r.tester.getSemantics(find.byKey(homeNameChipKey)),
        matchesSemantics(
          label: r.loc.homeNameChipLabel(_savedName),
          isButton: true,
          hasTapAction: true,
        ),
        reason: 'the chip must read its name and how to change it. ${r.repro}',
      );
      handle.dispose();

      await r.tap(find.byKey(homeNameChipKey), what: 'home-name-chip');
      await pumpUntilAtRest(
        r.tester,
        find.byKey(homeNameFieldKey),
        what: 'the name field in the dialog. ${r.repro}',
      );
      _expectDialog(r, r.loc.homeRenameSave, 'from the chip');
      await _saveName(r, 'Karim');
      expect(
        nameOnChip(r.tester),
        'Karim',
        reason: 'the chip must show the new name. ${r.repro}',
      );
      expect(
        await _storedName(),
        'Karim',
        reason: 'the new name must be remembered. ${r.repro}',
      );
      expect(
        r.transports,
        isEmpty,
        reason: 'a rename alone must open no connection. ${r.repro}',
      );
      expect(
        find.byKey(queueSheetKey),
        findsNothing,
        reason: 'a rename alone must start nothing. ${r.repro}',
      );

      await r.mount(keepPrefs: true);
      expect(
        nameOnChip(r.tester),
        'Karim',
        reason:
            'the new name must be on the chip after a relaunch. '
            '${r.repro}',
      );
    });

    row('a refused rename keeps the old name', (C701Rig r) async {
      await r.mount(prefs: _savedNamePrefs);
      await r.tap(find.byKey(homeNameChipKey), what: 'home-name-chip');
      await r.tester.pump(const Duration(milliseconds: 400));
      await r.tester.enterText(find.byKey(homeNameFieldKey), '   ');
      await r.tap(find.byKey(homeNameSaveKey), what: 'home-name-save');
      await r.tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(homeNameRequiredKey),
        findsOneWidget,
        reason: 'an empty name must show home-name-required. ${r.repro}',
      );
      await r.tap(find.byKey(homeNameCancelKey), what: 'home-name-cancel');
      await pumpUntilGone(
        r.tester,
        find.byKey(homeNameDialogKey),
        what: 'the name dialog after Cancel. ${r.repro}',
      );
      expect(
        nameOnChip(r.tester),
        _savedName,
        reason: 'the old name must stay. ${r.repro}',
      );
      expect(
        await _storedName(),
        _savedName,
        reason: 'the stored name must stay. ${r.repro}',
      );
    });
  });

  group('Arabic', () {
    row('the home is right to left, in Arabic, with nothing overflowing', (
      C701Rig r,
    ) async {
      await r.mount(prefs: _savedNamePrefs);
      expect(
        Directionality.of(r.tester.element(find.byType(HomeScreen))),
        TextDirection.rtl,
        reason: 'the Arabic home must lay out right to left. ${r.repro}',
      );
      for (final (Key key, String label) in <(Key, String)>[
        (homeRandomButtonKey, 'لعبة عشوائية'),
        (homeFriendsButtonKey, 'العب مع أصحابك'),
        (homeComputerButtonKey, 'العب ضد الكومبيوتر'),
      ]) {
        expect(
          find.descendant(of: find.byKey(key), matching: find.text(label)),
          findsOneWidget,
          reason: '$key must read "$label". ${r.repro}',
        );
      }
      final Rect icon = r.tester.getRect(
        find.descendant(
          of: find.byKey(homeComputerButtonKey),
          matching: find.byIcon(Icons.smart_toy_rounded),
        ),
      );
      final Rect word = r.tester.getRect(
        find.descendant(
          of: find.byKey(homeComputerButtonKey),
          matching: find.text('العب ضد الكومبيوتر'),
        ),
      );
      expect(
        icon.left >= word.right - 0.5,
        isTrue,
        reason:
            'in Arabic the computer icon leads on the right of its words; '
            'icon $icon, words $word. ${r.repro}',
      );
      final Rect avatar = r.tester.getRect(
        find.descendant(
          of: find.byKey(homeNameChipKey),
          matching: find.byType(CircleAvatar),
        ),
      );
      final Rect name = r.tester.getRect(
        find.byKey(const Key('home-name-chip-text')),
      );
      expect(
        avatar.left >= name.right - 0.5,
        isTrue,
        reason:
            'in Arabic the avatar leads on the right of the name; avatar '
            '$avatar, name $name. ${r.repro}',
      );
      r.expectNoOverflow(
        'the Arabic home',
        keys: <Key>[
          homeNameChipKey,
          homeRandomButtonKey,
          homeFriendsButtonKey,
          homeComputerButtonKey,
        ],
      );

      await r.tap(find.byKey(homeNameChipKey), what: 'home-name-chip');
      await r.tester.pump(const Duration(milliseconds: 400));
      expect(
        find.descendant(
          of: find.byKey(homeNameDialogKey),
          matching: find.text('احفظ'),
        ),
        findsOneWidget,
        reason: 'the Arabic dialog must say احفظ on Save. ${r.repro}',
      );
      r.expectNoOverflow(
        'the Arabic name dialog',
        keys: <Key>[homeNameFieldKey, homeNameSaveKey, homeNameCancelKey],
      );
    }, variants: _arabic);
  });
}
