// Shared steps for driving home's three play buttons.
//
// `home-random-button` joins the waiting line in one tap.
// `home-friends-button` opens the friends sheet (`join-sheet`, tiles
// `friends-create-tile` and `join-code-tile`): the create tile goes on to the
// create sheet (`create-room-sheet`, tiles `create-open-tile` and
// `create-friends-tile`); the room code field and `join-room-button` live
// behind `join-code-tile`. `home-computer-button` opens the 2 or 4 player
// choice (`vs-computer-2`, `vs-computer-4`). The name is on the chip at the
// top (`home-name-chip`), changed in the name dialog (`home-name-dialog`,
// field `home-name-field`, button `home-name-save`). A play button tapped
// with no name opens that dialog first.
//
// Every wait below is on a condition (a widget found, gone, or at rest), in
// bounded 50 ms steps, never pumpAndSettle: the create path can land on a
// lobby whose connecting spinner never settles. Each wait fails with what it
// was waiting for and how long it waited.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';

const Key homeRandomButtonKey = Key('home-random-button');
const Key homeFriendsButtonKey = Key('home-friends-button');
const Key homeComputerButtonKey = Key('home-computer-button');
const Key createRoomSheetKey = Key('create-room-sheet');
const Key createOpenTileKey = Key('create-open-tile');
const Key createFriendsTileKey = Key('create-friends-tile');
const Key joinSheetKey = Key('join-sheet');
const Key friendsCreateTileKey = Key('friends-create-tile');
const Key joinCodeTileKey = Key('join-code-tile');
const Key roomCodeFieldKey = Key('room-code-field');
const Key joinRoomButtonKey = Key('join-room-button');
const Key homeNameChipKey = Key('home-name-chip');
const Key homeNameDialogKey = Key('home-name-dialog');
const Key homeNameFieldKey = Key('home-name-field');
const Key homeNameSaveKey = Key('home-name-save');
const Key homeNameCancelKey = Key('home-name-cancel');
const Key homeNameRequiredKey = Key('home-name-required');

const Duration _step = Duration(milliseconds: 50);
const int _maxSteps = 60; // 3 s of fake time

/// Pumps in [_step]s until [finder] finds at least one widget.
Future<void> pumpUntilFound(
  WidgetTester t,
  Finder finder, {
  required String what,
}) async {
  for (int i = 0; i < _maxSteps; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await t.pump(_step);
  }
  if (finder.evaluate().isNotEmpty) return;
  fail(
    'home_flow: waited ${_step.inMilliseconds * _maxSteps} ms for $what '
    '($finder) and it never appeared',
  );
}

/// Pumps in [_step]s until [finder] finds nothing.
Future<void> pumpUntilGone(
  WidgetTester t,
  Finder finder, {
  required String what,
}) async {
  for (int i = 0; i < _maxSteps; i++) {
    if (finder.evaluate().isEmpty) return;
    await t.pump(_step);
  }
  if (finder.evaluate().isEmpty) return;
  fail(
    'home_flow: waited ${_step.inMilliseconds * _maxSteps} ms for $what '
    '($finder) to go and it is still there',
  );
}

/// Pumps in [_step]s until the single widget at [finder] holds the same rect
/// over two consecutive frames: a sheet or a swapped content has finished
/// moving and a tap lands where the finder says.
Future<void> pumpUntilAtRest(
  WidgetTester t,
  Finder finder, {
  required String what,
}) async {
  await pumpUntilFound(t, finder, what: what);
  Rect last = t.getRect(finder.first);
  for (int i = 0; i < _maxSteps; i++) {
    await t.pump(_step);
    final Rect now = t.getRect(finder.first);
    if (now == last) return;
    last = now;
  }
  fail(
    'home_flow: $what ($finder) was still moving after '
    '${_step.inMilliseconds * _maxSteps} ms; last rect $last',
  );
}

/// The localised default name the old home prefilled and sent for an empty
/// field (`homeDefaultPlayerName`): "Player" in English, «لاعب» in Arabic.
/// Migrated tests type it so the frames they expect stay the same.
String oldDefaultName(String languageCode) =>
    languageCode == 'ar' ? 'لاعب' : 'Player';

/// Opens the name dialog from the chip at the top of home, unless it is
/// already up (a link or a play button opened it), and waits for its field.
Future<void> openNameDialog(WidgetTester t) async {
  if (find.byKey(homeNameFieldKey).evaluate().isEmpty) {
    final Finder chip = find.byKey(homeNameChipKey);
    expect(
      chip,
      findsOneWidget,
      reason: 'home_flow.openNameDialog: expected one home-name-chip on home',
    );
    await t.tap(chip);
    await t.pump();
  }
  await pumpUntilAtRest(
    t,
    find.byKey(homeNameFieldKey),
    what: 'home-name-field in the name dialog',
  );
}

/// Sets the player's name as a player would: the chip (or a dialog already
/// up), the name typed, Save. Waits for the dialog to leave; whatever a save
/// goes on to (a play action, a waiting link) is left to the caller's pumps.
///
/// For tests that used to create or join with an empty field and relied on
/// the localised default name: the new home sends nothing without a name, so
/// they set the name their expected frames already carry ("Player" in
/// English, «لاعب» in Arabic).
Future<void> enterName(WidgetTester t, String name) async {
  await openNameDialog(t);
  await t.enterText(find.byKey(homeNameFieldKey), name);
  await t.pump();
  await t.tap(find.byKey(homeNameSaveKey));
  await t.pump();
  await pumpUntilGone(
    t,
    find.byKey(homeNameDialogKey),
    what: 'home-name-dialog after Save with a name',
  );
}

/// Types [name] into the name dialog's field and submits it from the
/// keyboard (the `done` action). A room link that arrived with no name opens
/// the dialog and joins once this saves.
Future<void> submitName(WidgetTester t, String name) async {
  await openNameDialog(t);
  await t.enterText(find.byKey(homeNameFieldKey), name);
  await t.pump();
  await t.testTextInput.receiveAction(TextInputAction.done);
  await t.pump();
  await pumpUntilGone(
    t,
    find.byKey(homeNameDialogKey),
    what: 'home-name-dialog after the done action with a name',
  );
}

/// The name on home's chip, or empty while none is set (the chip then shows
/// its prompt).
String nameOnChip(WidgetTester t) {
  final Finder text = find.byKey(const Key('home-name-chip-text'));
  expect(text, findsOneWidget, reason: 'home_flow.nameOnChip: no name chip');
  final String shown = t.widget<Text>(text).data ?? '';
  final String prompt = AppLocalizations.of(t.element(text)).homeNameChipEmpty;
  return shown == prompt ? '' : shown;
}

/// Sets [oldDefaultName] for the locale home is showing.
Future<void> enterOldDefaultName(WidgetTester t) async {
  final Finder chip = find.byKey(homeNameChipKey);
  final Finder where = chip.evaluate().isNotEmpty
      ? chip
      : find.byKey(homeNameFieldKey);
  expect(
    where,
    findsOneWidget,
    reason: 'home_flow.enterOldDefaultName: expected the name chip or field',
  );
  final String languageCode = Localizations.localeOf(t.element(where))
      .languageCode;
  await enterName(t, oldDefaultName(languageCode));
}

/// Taps `home-friends-button`, waits for the friends sheet, taps
/// `friends-create-tile`, waits for the create sheet to come to rest, taps
/// the friends-only tile (or the open tile when [open]) and waits for the
/// sheet to leave. Whatever the tile starts (the create flow) is left to the
/// caller's own pumps, exactly as after the old one-tap Create.
Future<void> tapCreateRoom(WidgetTester t, {bool open = false}) async {
  final Finder button = find.byKey(homeFriendsButtonKey);
  expect(
    button,
    findsOneWidget,
    reason: 'home_flow.tapCreateRoom: expected one home-friends-button on home',
  );
  await t.ensureVisible(button);
  await t.pump();
  await t.tap(button);
  await t.pump();
  final Finder createTile = find.byKey(friendsCreateTileKey);
  await pumpUntilAtRest(
    t,
    createTile,
    what:
        'friends-create-tile in the friends sheet after tapping '
        'home-friends-button (an empty name opens the name dialog: did the '
        'test set a name first?)',
  );
  await t.tap(createTile);
  await t.pump();
  final Finder tile = find.byKey(
    open ? createOpenTileKey : createFriendsTileKey,
  );
  await pumpUntilAtRest(
    t,
    tile,
    what:
        '${open ? 'create-open-tile' : 'create-friends-tile'} in the create '
        'sheet after tapping friends-create-tile',
  );
  await t.tap(tile);
  await t.pump();
  await pumpUntilGone(
    t,
    find.byKey(createRoomSheetKey),
    what: 'create-room-sheet after a tile tap',
  );
}

/// Sends the system back gesture and waits for the sheet at [sheetKey] to
/// leave.
Future<void> backOutOfSheet(WidgetTester t, Key sheetKey) async {
  await t.binding.handlePopRoute();
  await t.pump();
  await pumpUntilGone(
    t,
    find.byKey(sheetKey),
    what: '$sheetKey after the system back',
  );
}

/// Taps `home-friends-button`, waits for the friends sheet, taps
/// `join-code-tile` and waits until `room-code-field` is in the sheet and at
/// rest.
Future<void> openCodeEntry(WidgetTester t) async {
  final Finder button = find.byKey(homeFriendsButtonKey);
  expect(
    button,
    findsOneWidget,
    reason: 'home_flow.openCodeEntry: expected one home-friends-button on home',
  );
  await t.ensureVisible(button);
  await t.pump();
  await t.tap(button);
  await t.pump();
  final Finder tile = find.byKey(joinCodeTileKey);
  await pumpUntilAtRest(
    t,
    tile,
    what:
        'join-code-tile in the friends sheet after tapping '
        'home-friends-button (an empty name opens the name dialog: did the '
        'test set a name first?)',
  );
  await t.tap(tile);
  await t.pump();
  await pumpUntilAtRest(
    t,
    find.byKey(roomCodeFieldKey),
    what: 'room-code-field in the join sheet after tapping join-code-tile',
  );
}
