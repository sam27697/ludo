// The screen a player looks at while a game is being played: the board with
// everyone's tokens where the server says they are, whose turn it is, a die
// under the board that rolls when tapped, tokens on the board that move when
// tapped, and an honest end-of-game state. Nothing here decides a rule,
// rolls a die, or advances a turn on its own; every frame this screen draws
// comes straight from RoomController, and tapping the die or a token sends
// the intention and waits for the server's own reply to change anything.
//
// Unique-legal exception, still not a rule: when the server names exactly
// one legal token, that token glows for 1.5 seconds and then this screen
// sends that one move if the player does not tap it first. There is no
// Undo: with one legal token, waiting out the hold and letting the turn
// timer expire both lead to that same move, so an Undo cancelled nothing a
// player could actually avoid.
//
// Not wired into navigation by this order. Nothing routes to this screen
// yet; it is built and proved standing alone, constructed directly with a
// controller.

import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show BoxParentData, RenderBox, RenderShiftedBox;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import 'account.dart' show accountService;
import 'board.dart';
import 'board_effects.dart';
import 'capture_gloat.dart';
import 'capture_sticker.dart';
import 'chat_bubble.dart'
    show EndCardChatBubble, EndCardChatLine, kChatMinDwell;
import 'dead_mark.dart' show deadBadgeRect;
import 'die_cube.dart';
import 'die_mark.dart';
import 'message_log.dart';
import 'end_card.dart';
import 'end_card_account.dart';
import 'fair_check.dart'
    show EndCardFairSource, debugFairSourceOverride, wholeGameFrames;
import 'feedback.dart';
import 'game_corner.dart';
import 'game_die.dart';
import 'game_stats.dart';
import 'hint_button.dart';
import 'home_brand.dart' show HomePressSink;
import 'home_style.dart';
import 'lobby_closing_banner.dart';
import 'mic_hardware.dart';
import 'lobby_screen.dart'
    show
        kFriendJoinedLineHold,
        lobbyErrorMessage,
        seatLabelsFor,
        shareRoomInvite;
import 'move_hint.dart';
import 'net/connection.dart';
import 'net/frame.dart';
import 'net/quick_catalog.dart' show isCustomQuickId;
import 'net/room_controller.dart';
import 'net/snapshot.dart';
import 'no_move_reason.dart';
import 'phrase_sounds.dart';
import 'quick_chat.dart';
import 'rematch_series.dart';
import 'room_closed_view.dart';
import 'refusal_mark.dart';
import 'roll_tray.dart';
import 'safe_cue.dart';
import 'seat_die.dart';
import 'seat_names.dart' show seatShownName;
import 'seat_mark.dart';
import 'session_memory.dart';
import 'sound_toggle.dart';
import 'spoken_line.dart';
import 'stuck_home_tracker.dart';
import 'system_bars.dart';
import 'table_entrance.dart';
import 'theme.dart';
import 'update_required_view.dart';
import 'token_face_picker.dart';
import 'typed_chat.dart';
import 'turn_order.dart';
import 'verify_link.dart';
import 'voice_consent.dart';
import 'voice_engine.dart';
import 'voice_engine_webrtc.dart';
import 'voice_mic.dart';
import 'voice_session.dart';
import 'net/voice_state.dart';
import 'waiting_line.dart';

/// Distinct [Navigator.pop] result from the finished-board next-table
/// button, a forced removal from the room, or a resume the server refused
/// because the room or the seat is gone (C-447 D4). The corner leave control
/// pops with no result, so the screen that pushed this route can leave()
/// and dispose the old controller without opening another table.
///
/// C-529 D3: [roomClosedHost] and [roomClosedGuest] are what a lobby route
/// pops with when its room was reaped while the player was away; the two
/// differ only in which line Home shows (the host is told to make a new room,
/// everyone else to ask for a new link).
enum GameScreenResult {
  newTable,
  removed,
  gameGone,
  roomClosedHost,
  roomClosedGuest,

  /// Section 38: the lobby route leaves so Home opens a fresh private room
  /// ([lobbyNewRoom]) or a fresh open one ([lobbyNewOpenRoom]), or so Home
  /// opens the waiting line ([lobbyJoinAnother]).
  lobbyNewRoom,
  lobbyNewOpenRoom,
  lobbyJoinAnother,

  /// Section 43 item 5: a create or join was refused `ALREADY_IN_ROOM`. Home
  /// resumes the stored seat when it names that room, otherwise says so.
  alreadyInRoom,
}

/// C-653 D1: how long the face of a roll of mine stays on my die from the
/// `rolled` frame's arrival, whatever frames follow and whether or not
/// motion is reduced. Presentation only: the controller already holds the
/// truth, and nothing here delays a frame or a cue.
const Duration kOwnRollHold = Duration(milliseconds: 900);

/// C-708: how long a kick retire of my own seat waits for the `kicked` frame
/// the server sends right behind it before the table goes home without it.
const Duration _ownKickRetireWait = Duration(milliseconds: 600);

/// C-432 D4: what a snapshot's own-seat `timer_steps` asks of the C-426 D3
/// notice. `none` is an older server's absent field, a seat that is not in
/// the snapshot, or a LOBBY snapshot.
enum _TimerStepsAction { arm, drop, none }

/// C-462 D2/D4: the picker open on one of my tokens, and the turn it
/// opened against. A rebuild closes it when any D4 condition fails.
class _OpenFacePick {
  const _OpenFacePick({
    required this.token,
    required this.k,
    required this.queue,
    required this.faces,
  });

  final int token;
  final int k;
  final List<int> queue;
  final List<int> faces;
}

/// C-471 D4: the marker this screen is showing, and the turn it belongs
/// to. [namesFace] is true when D1's candidates held more than one face.
class _ActiveHint {
  const _ActiveHint({
    required this.move,
    required this.gameId,
    required this.k,
    required this.seat,
    required this.namesFace,
  });

  final MoveHint move;
  final String gameId;
  final int k;
  final int seat;
  final bool namesFace;
}

/// Safety-net fallback duration for held landing cues, contract C-268 rule 4e.
const Duration kLandingCueFallback = Duration(milliseconds: 2000);

/// How long the safe-landing pill stays fully up, contract C-384 S5.
const Duration kSafeCueHold = Duration(milliseconds: 1400);

/// Fade after [kSafeCueHold] before the pill leaves the tree, contract
/// C-384 S5. Skipped when animations are disabled.
const Duration kSafeCueFade = Duration(milliseconds: 200);

/// C-592 D2: how long the "your seat moved" line stays in the notice slot.
const Duration kSeatMovedHold = Duration(milliseconds: 4000);

/// C-592 D2: the colour word each seat's `gameSeatMoved` line is built from,
/// seat 0..3 in the order of [LudoColors.seats].
const Map<int, String> kSeatColourWords = <int, String>{
  0: 'red',
  1: 'green',
  2: 'yellow',
  3: 'blue',
};

/// Dwell time after winning move lands before end card, contract C-270 rule 4a.
const Duration kEndCardDwell = Duration(milliseconds: 600);

/// Upper bound on end-card hold before forcing release, contract C-270 rule 4c.
const Duration kEndCardHoldLimit = Duration(milliseconds: 2500);

class GameScreen extends StatefulWidget {
  const GameScreen({
    super.key,
    required this.controller,
    this.fromLobby = false,
    this.phraseRandom,
    this.voiceClientEnabled = kVoiceClientEnabled,
    this.voiceEngine,
    this.microphonePresent,
    this.shareInviteText,
    this.shareResult,
  });

  final RoomController controller;

  /// C-554 D2: true only when [RoomRoute] mounted this screen by switching
  /// away from the lobby, so the first board it shows is a new game arriving.
  /// A plain mount onto a game in progress leaves it false. Read once, on
  /// mount.
  final bool fromLobby;

  /// X251: the source of the pick among a phrase's sound bites; a test seeds
  /// it. Null means an unseeded [math.Random].
  final math.Random? phraseRandom;

  /// X250 (order 766): shows the microphone button and the speaker's rows.
  /// Ships as [kVoiceClientEnabled]; a test passes its own value. The per-player
  /// mute, the ask sheet and the report rows do not depend on it: they
  /// follow the server's `voice_state` alone.
  final bool voiceClientEnabled;

  /// Optional test hook for the rematch-lobby invite button, passed straight
  /// into [shareRoomInvite].
  final Future<void> Function(String text)? shareInviteText;

  /// Optional test hook for the end card's share action (text + result PNG).
  final ShareResultCallback? shareResult;

  /// X250 (order 767): the microphone and peer connections. Null makes the
  /// real one ([WebRtcVoiceEngine]) the first time the mic button is drawn;
  /// a widget test passes a fake. The screen owns and disposes either.
  final VoiceEngine? voiceEngine;

  /// Order 775: whether the device has a microphone. Null reads the platform
  /// through [readMicrophonePresent]. Asked once, when the screen mounts.
  final Future<bool> Function()? microphonePresent;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen> with WidgetsBindingObserver {
  late final math.Random _random = widget.phraseRandom ?? math.Random();

  /// C-624 D4: the polite live region every spoken line also goes to, beside
  /// its announcement event.
  final SpokenLineController _spokenLine = SpokenLineController();

  // The turn countdown's own local clock. docs/PROTOCOL.md section 6:
  // TurnState.deadlineMs is milliseconds remaining as measured on the
  // server at the moment the frame carrying it was sent, never an
  // absolute time, so this widget owns counting the rest of it down
  // itself: _countdownRemaining starts at the whole seconds the
  // last fresh reading carried and a once-a-second Timer.periodic ticks
  // it down from there, rather than reading a wall clock. Deliberately
  // not built on DateTime.now(): flutter_test's fake time only fakes
  // Timer, not DateTime, so a countdown that measured elapsed wall time
  // would read as barely-elapsed real time under every widget test that
  // pumps a virtual clock forward, this package's own suite included.
  // _countdownSeat, _countdownDeadlineMs and _countdownK are the raw
  // `(seat, deadlineMs, k)` triple the current countdown was last
  // started from.
  Timer? _countdownTimer;
  int? _countdownSeat;
  int? _countdownDeadlineMs;
  int? _countdownK;
  // C-632 D1: the remaining whole seconds live in one notifier, so a tick
  // that does not reach zero rebuilds only the countdown block (D4), never
  // the whole screen.
  final ValueNotifier<int> _countdownRemaining = ValueNotifier<int>(0);

  // C-554 D2/D3: a new game arrives through [TableEntrance] and is announced
  // once. `_entranceFromLobby` is the mount-time ask from RoomRoute, held
  // until the first build that shows the playing board. `_endCardGameId` is
  // the game this State last showed an end card for, so a different playing
  // game after it is the rematch board. `_entranceGameId` is the game the
  // entrance last ran for, so one game never runs it twice.
  bool _entranceFromLobby = false;
  String? _endCardGameId;
  String? _entranceGameId;
  bool _entranceShowing = false;
  int _entranceSerial = 0;

  // C-554 D4: what the end card showed after the last controller change, so
  // the next change can be told from the state the card first appeared in.
  // Null while the card is not on screen with the connection up.
  _EndCardSeen? _endSeen;

  // Client-side unique-legal hold. Armed once per await_move decision
  // (this seat, turn.k, and the queue) when exactly one token is legal.
  // Several spends of one roll queue share a k; a new queue arms again.
  // With no roll queue the queue is empty, so this is once per turn.k.
  // Cancelled by a manual token press, or the turn leaving that
  // unique-legal awaitMove. controller.move is not called until the hold
  // elapses without cancel. The duration itself is board.dart's own public
  // `kAutoMoveHold` (C-417 D2): the board's countdown arc and this timer
  // count from the same constant, so the arc reaching empty and the move
  // actually being sent coincide within a frame.
  Timer? _autoMoveTimer;

  // C-408 D8 (run 99): bounds D7's wait for a walk the board, for
  // whatever reason, never lands or snaps away (two `moved` frames of one
  // token coalesced into one build, or a refused `moved` whose resync
  // leaves the token where it was). Armed in `_syncAutoMove` the same
  // moment `_autoMoveAwaitingWalk` is set, from the legs `_travellingLegs`
  // counts at that moment (D8's formula). Cancelled wherever the 1500 ms
  // hold itself starts (`_startAutoMoveTimer`, the one path a landing or a
  // snap also goes through) or the decision drops (`_clearPendingHold`,
  // `_resetForNewGame`, dispose).
  Timer? _autoMoveCeilingTimer;
  int? _pendingAutoMoveToken;
  int? _autoMoveHandledK;
  List<int>? _autoMoveHandledQueue;

  // K8 (order 365, C-362 Part B): the face the auto-move hold's single
  // legal entry would spend, alongside the token above. Null under the
  // `legal.length == 1` fallback for a server with no roll queue.
  int? _pendingAutoMoveFace;

  // C-408 D7 (run 98): how many travelling legs this screen has taken off
  // a `moved` frame (seat, token) and not yet seen land, through either
  // `_onBoardMoveLanded` or the snap path `_onBoardTravelReset`. Keyed the
  // same way board.dart keys its own override map, `'$seat-$token'`. A
  // token whose count is back at zero is drawn at its truth, board.dart's
  // own D1/D2; this screen never reads the board's drawn position
  // directly, only this count built from the frames it already handed
  // the board.
  final Map<String, int> _travellingLegs = <String, int>{};

  // C-408 D7: true from the moment `_syncAutoMove` would have started the
  // 1500 ms hold while the held token's own walk was still travelling
  // (per `_travellingLegs`), until that walk lands or is snapped away.
  // The decision stays latched in `_autoMoveHandledK`/
  // `_autoMoveHandledQueue` the whole time; only the timer's own start is
  // delayed, so the glow is on screen for the full 1500 ms before the
  // move is sent.
  bool _autoMoveAwaitingWalk = false;

  // docs/PROTOCOL.md section 21 (C-362 Part B), order 365, K9/K10: the
  // roll queue's own bookkeeping, kept here because the model clears
  // `TurnState.queue` back to its placeholder `[]` on `moved` and
  // `turn_passed` (A4, 21.3 ruling 1) and this screen is what has to
  // rebuild a dead-ending turn's unspent faces across that gap.
  //
  // `_lastKnownQueue`: the queue this screen last confirmed real (read
  // off a `turn` frame, or a `rolled` that did not end the turn) for a
  // given seat -- "the queue the client held for that seat before the
  // roll [or move]", K9's own phrase.
  final Map<int, List<int>> _lastKnownQueue = <int, List<int>>{};

  // A `rolled`- or `moved`-dead candidate, banked the moment this screen
  // sees the turn might be about to die on dead faces, resolved into D
  // (K9) the instant `turn_passed` names why, or dropped if anything else
  // arrives first.
  int? _deadCandidateSeat;
  List<int>? _deadCandidateQueueBefore;
  int? _deadCandidateFace;
  bool _deadCandidateFromMove = false;

  // K1c/K9: the tray's own dead-faces hold. Deliberately not seat-gated
  // the way the die's own `_noMoveVisible` hold below is (C-236 rule 4
  // kept that mechanism, and its gating, exactly as it was): K1's own
  // closing line is "every player sees every seat's tray", so this one
  // arms for whichever seat's turn died, for every viewer.
  int? _trayDeadSeat;
  List<int>? _trayDeadFaces;
  Timer? _trayDeadTimer;

  // C-586 D1: the watcher's own dead-end hold. Armed for another seat's dead
  // end (any seat, when this device has none) for `_noMoveHold`; carries the
  // seat, the server's reason and whether exactly one face was dead (the one
  // case the seat's die wears the badge). Never a cue: the watcher's channel
  // is sight and TalkBack.
  int? _watchDeadSeat;
  String? _watchDeadReason;
  bool _watchDeadSingle = false;
  Timer? _watchDeadTimer;

  // C-592 D4: the one dead face a single-face hold was armed for. While the
  // hold is armed the seat's die wears this face, so the badge never sits on
  // an idle, faceless die when the face memory is dropped under it.
  int? _watchDeadFace;

  // C-592 D2: the seat whose "your seat moved" line is up in the notice slot,
  // for [kSeatMovedHold] from the arrival that announced it. Sight and
  // TalkBack only: no cue exists for it.
  int? _seatMovedNoticeSeat;
  Timer? _seatMovedTimer;

  // C-589 D1: a watcher dead end whose seat still has a throw in the air or
  // waiting. Held here, with no line, no badge and no announcement, until
  // that seat's throw leaves its tumble; then armed as above.
  int? _pendingWatchSeat;
  String? _pendingWatchReason;
  bool _pendingWatchSingle = false;
  int? _pendingWatchFace;

  // C-462 D2/D4: the open face picker, or null. Closed by the checks in
  // [_syncFacePick] on every rebuild, and by the tap rules in D2 and D3.
  _OpenFacePick? _facePick;

  // C-471 D5: the id read from `session.hintUsedGame`, and the id this
  // screen has spent. The spent id is set in the tap, before the store
  // write returns, so a second tap in the same frame cannot spend again.
  String? _storedHintGameId;
  String? _spentHintGameId;

  // C-471 D5: false until the stored id has been read, on success or
  // failure. Until then the control is waiting and a tap spends nothing.
  bool _hintStoreRead = false;

  // C-471 D4: the marker up right now. Cleared when a move is sent, and
  // when the turn stops being this seat's await-move at this k.
  _ActiveHint? _shownHint;

  // The one guard both move paths (the hold's own timer and a token tap)
  // share. At most one move is in flight for one decision: this seat,
  // await_move, this turn.k, and this queue. A second tap before that
  // request has finished sends nothing. The same holds after a refusal:
  // the next two taps, before the new request finishes, still send one.
  //
  // The guard belongs to the `controller.move` call that set it. When
  // that call finishes, the guard drops, whichever way the call ended:
  // the reply came back, the server refused and the refusal was
  // swallowed, or the socket died under the request. The finish drops
  // the guard only when `_moveGuardSerial` is still that call's number.
  // An accepted move's `moved` and `turn` can arrive before its reply,
  // and the next spend may already be in flight; a late finish of the
  // older call must leave the newer guard in place.
  //
  // The guard also drops when the live turn stops being the decision the
  // move was sent for. A `moved` for my seat does that (the reducer
  // leaves await_move), and so does a new queue, a new phase, or another
  // seat's turn. The next decision may then send once, from a tap or
  // from the one-legal-move hold, even when turn.k is unchanged. With no
  // roll queue the queue is empty, so one await_move of that k stays
  // blocked until the request finishes or the decision ends.
  //
  // The hold's own latch (`_autoMoveHandledK`) is separate. A refusal
  // does not clear it, so the hold does not send that decision again.
  // A tap still can.
  int? _moveSentForK;
  List<int>? _moveSentForQueue;
  int _moveSendSerial = 0;
  int? _moveGuardSerial;

  // C-422 D4: the token index `_sendMove` last put on the wire, tap path
  // and hold path alike; drawn lifted on the board (`Board.sentToken`)
  // until the guard above drops, by the same three routes. Never set or
  // cleared on its own -- it rides on the guard, it does not add a new
  // one.
  int? _moveSentToken;

  // C-742: the walk the mover's own tap started before the server answered.
  // `from` is the token's progress in the snapshot at the tap, `to` where its
  // legal move ends (geometry only), `k` the turn it was sent for. The board
  // is handed the token at `to` while this holds ([_tokensForBoard]); it
  // rides on the move guard and clears on the same routes, and the moment
  // truth shows the token off `from` or the turn is no longer `k`.
  ({int token, int from, int to, int k})? _localWalk;

  // C-742: the same walk as seen by the landing cues. `landed` flips when the
  // board reports the local walk's last step, so a `moved` that comes in
  // after it can play its landing cues on the frame instead of waiting for a
  // landing that will not come again. Not cleared when truth arrives (that
  // is what it is for); cleared by the `moved` it answers, a newer walk or
  // a snap.
  ({int token, int to, bool landed})? _ownWalkLanding;

  // The die's "waiting for my roll result" state. Set together with the
  // turn.k a rolling tap was sent under; cleared when the snapshot shows my
  // seat with a later k and a non-null value (the roll landed), when the
  // turn stops being mine, or by the 4s no-answer timer below. While this
  // is set the die tumbles; once it clears (by any of those three routes)
  // the die shows whatever `turn.value` it is given, tumble or not.
  int? _rollWaitK;
  Timer? _rollNoAnswerTimer;
  bool _rollNoAnswer = false;
  static const Duration _rollNoAnswerDelay = Duration(seconds: 4);

  // C-377: throws queued off `recentRolls` after this screen is up. The
  // baseline is whatever the room already held at mount, so the first
  // build never throws for a roll it did not see arrive. A list that is
  // not an append (a resync, a new game) replaces the baseline and throws
  // nothing.
  List<(int k, int face)> _seenRolls = const <(int k, int face)>[];
  _QueuedThrow? _activeThrow;
  final List<_QueuedThrow> _throwQueue = <_QueuedThrow>[];
  bool _throwHurry = false;

  /// True while the active throw is still travelling. The seat die of that
  /// seat stays off the board until the throw lands (C-465 D2). With no
  /// seat of my own, it still hides the face on the die under the board
  /// (C-377 D2).
  bool _throwConcealsFace = false;

  /// Last face this screen saw each other seat roll. Written when that
  /// seat's throw lands, never when it is queued, and from `turn.value`
  /// once no throw of that seat is queued or up (C-465 D2). Shown on the
  /// seat die once their turn has passed, until their next turn begins.
  /// A resync that replaces `recentRolls` drops the map, then the seat
  /// holding the turn records `turn.value` again.
  final Map<int, int> _rememberedSeatFaces = <int, int>{};

  /// The turn seat [_syncSeatFaceMemory] last applied, so a change to a
  /// new seat is that seat's turn beginning.
  int? _faceMemoryTurnSeat;

  // C-236 rule 2: one subscription to controller.frames for the life of
  // this screen, feeding every frame's cues to the one FeedbackService
  // above this tree. C-236 rules 4, 4a and 4b: the
  // no-move beat it also drives. Armed by a `rolled` for my seat with an
  // empty `legal`; holds `game-die-no-move-mark` and `game-no-move-notice`
  // up for exactly `_noMoveHold` from that `rolled`, whatever the turn
  // banner does underneath it in the meantime, and ends early when a
  // newer `rolled` carrying a value -- for any seat now, since the die is
  // shared and a fresh roll anywhere must take it back, not only mine --
  // lands. `_noMoveFace` is the face that armed `rolled` carried; it is
  // what the die shows for the whole hold, in my own seat colour, even
  // once the next seat's turn has cleared `turn.value` underneath it.
  StreamSubscription<Frame>? _frameSub;
  static const Duration _noMoveHold = Duration(milliseconds: 1500);
  Timer? _noMoveTimer;
  bool _noMoveVisible = false;
  int? _noMoveFace;
  // C-653 D1-D4: the face of my own latest roll, held on my die for
  // `kOwnRollHold` from the `rolled` frame. `_ownRollAgain` is D3's mark (a
  // six that owes another roll); `_ownRollPop` is raised once per hold so the
  // die plays D4's landing pop. A newer `rolled` of mine restarts the hold.
  Timer? _ownRollHoldTimer;
  final GlobalKey _gameDieKey = GlobalKey(debugLabel: 'game-die-widget');

  /// C-667 D1 r2: the board, the roll tray and the hint control keep their
  /// State when a large screen turns between portrait and landscape and the
  /// play area is laid out differently (a walk in flight, the tray's tiles,
  /// the bulb's pulse). The die has its own key above.
  final GlobalKey _boardHostKey = GlobalKey(debugLabel: 'game-board-host');
  final GlobalKey _rollTrayHostKey = GlobalKey(debugLabel: 'game-tray-host');
  final GlobalKey _hintButtonHostKey = GlobalKey(debugLabel: 'game-hint-host');
  int? _ownRollHoldFace;
  bool _ownRollAgain = false;
  int _ownRollPop = 0;
  int _ownSixFlare = 0;
  // C-474 D1: why the armed notice has no move. Fixed when the notice arms
  // and untouched while it is up, even when a snapshot lands under it.
  NoMoveReason _noMoveReason = NoMoveReason.plain;

  // C-568 D1/D2: why a seat is to roll again, per seat. Set by a live frame
  // that leaves the seat owing a roll, cleared by that seat's next `rolled`,
  // a `turn` naming another seat, `game_over`, a new game and every snapshot
  // (a reason the screen did not see happen is not shown).
  final Map<int, _ExtraRoll> _extraRoll = <int, _ExtraRoll>{};

  // C-426 (order 428, docs/PROTOCOL.md section 22): a `rolled` or `moved`
  // whose raw data carries `by == "timer"` exactly. Mine
  // (`_timerPlayedMineVisible`) has no timer of its own -- D3's three
  // clearing events (my own play tap that sends, game over, this screen
  // leaving) are each handled at their own call site, not by a hold here.
  // Another seat's (`_timerPlayedOtherName`) is a plain 2500ms hold,
  // re-armed by the next qualifying frame naming that seat.
  bool _timerPlayedMineVisible = false;
  String? _timerPlayedOtherName;
  Timer? _timerPlayedOtherTimer;
  static const Duration _timerPlayedOtherHold = Duration(milliseconds: 2500);

  // C-432 D4 (order 434, docs/PROTOCOL.md section 23): the same
  // `_timerPlayedMineVisible` is also armed from my own seat's
  // `timer_steps` in a PLAYING snapshot. The one the controller already
  // held when this screen mounted cannot be announced from `initState`
  // (no inherited widget is readable there), so it sets this flag and
  // `didChangeDependencies` announces it once.
  bool _announceMountTimerPlayed = false;

  // C-293 rule 3: the last `turn` frame in gameTranscript when this screen
  // mounted, if any. Tied to mount time so the initial your_turn cue cannot
  // play a second time through _onFrame.
  Frame? _mountTurnFrame;
  bool _checkedMountTurnCue = false;

  // C-442 D4: the `turn.k` this screen last played `yourTurn` for, from a
  // live `turn` frame, the mount check, or a snapshot. A snapshot of my
  // `await_roll` plays the cue only for a k that is not this one, so a turn
  // is announced once however many times the room is replaced under it.
  int? _yourTurnPlayedK;

  // C-657 (PROTOCOL 29 rule 5): the turn gate. A `turn` frame that passes the
  // turn in a 2026-11 room starts the next seat's turn only once the last
  // move has landed. While `_gateSeat` is set the seat's die is not pulsing
  // (and for my seat not tappable), `your_turn` has not fired and the
  // countdown is drawn full with no timer behind it. It opens at the earlier
  // of (a) the board's moves landed, every capture flight over and the
  // no-move holds over, plus half a second (`_gateSettleTimer`), and (b)
  // `grace_ms` after the frame (`_gateGraceTimer`); a `rolled` of that seat
  // opens it at once. A snapshot gate (`_gateGraceOnly`) has (b) alone:
  // nothing is animating after a resume.
  int? _gateSeat;
  bool _gateGraceOnly = false;
  // C-660 M3: the seat whose turn just ended, for the banner of the seat the
  // gate is held for. Null when the gate came from a snapshot or a mount:
  // no turn ended on this screen.
  int? _gatePreviousSeat;
  // True when `your_turn` is owed at the opening: decided when the gate
  // shuts, from what the same frame would have played without a gate.
  bool _gateCuePending = false;
  Timer? _gateGraceTimer;
  Timer? _gateSettleTimer;
  Timer? _gateCeilingTimer;

  // C-657: the seat of the last `turn` this screen saw (a `turn` frame, a
  // snapshot, or the room it mounted onto), null before a game's first turn.
  // A `turn` frame naming another seat is the turn passing.
  int? _lastTurnSeat;

  // The turn (seat and `k`) whose gate has opened. A snapshot of that same
  // turn that still carries the remaining grace (a resume, a reconnect) does
  // not shut the gate again: the turn has begun and its die is live.
  int? _gateOpenedSeat;
  int? _gateOpenedK;

  // C-657: capture flights the board plays after the mover's last step. The
  // board reports the landing of the step, not of the flight, so the flight
  // is counted here from the landing for its own duration. `_captureLegs`
  // holds, per `'$seat-$token'`, the `moved` frames that captured and have
  // not landed yet.
  final Map<String, int> _captureLegs = <String, int>{};
  final Set<Timer> _flightTimers = <Timer>{};

  // C-590 D4: the turn seat this screen last weighed for the "you're next"
  // line. A new seat is a turn change; the same seat again is an extra roll
  // or a replay of a turn already weighed.
  int? _nextSeenSeat;

  // C-656 (PROTOCOL 28): one notice at a time in the below-die slot for the
  // events the 2026-11 ruleset adds (a yard release, a place, a seat out, a
  // refused removal). The newest replaces the one up, each holds 2500 ms.
  _RulesetNotice? _rulesetNotice;

  /// True once an answer (a decline or a take) has gone out for the offer now
  /// pending, so one offer never sends both. Cleared when the request ends
  /// with the offer still pending, when the link drops, on a snapshot, when
  /// the offer is gone and for a new game.
  bool _offerAnswered = false;

  /// A banked-six notice of my turn that has not been shown yet.
  bool _bankedPending = false;
  Timer? _rulesetNoticeTimer;
  static const Duration _rulesetNoticeHold = Duration(milliseconds: 2500);

  // C-656 S6: the host's remove sheet, with the seat it is about, so a frame
  // that reconnects that seat can close it.
  Route<void>? _kickSheetRoute;
  int? _kickSheetSeat;

  // C-518 D1: the route of the quick-message sheet this screen opened, so
  // my turn can close it and nothing else. Never the leave confirm, the face
  // picker, or a sheet another screen opened.
  Route<void>? _chatSheetRoute;

  // C-540 D3: the other two sheets this route opens, tracked the same way so
  // one helper closes all three. The leave confirm hands over its route from
  // its builder; the end card hands over the fair-hint sheet's.
  Route<void>? _leaveConfirmRoute;
  Route<void>? _fairHintRoute;

  // C-540 D3 item 3: the phase the last controller notification saw, so only
  // the step out of `connected` closes the sheets. A sheet opened while the
  // link is already down (the fair hint on an offline end card) stays.
  late RoomPhase _lastPhase;

  // C-540 D5: latched the moment this route begins to leave, for any reason.
  // While set the connection-lost card is not drawn and not announced unless
  // it was already up when the leave began ([_lostCardUpAtLeave]), and a
  // second Leave or New table tap does nothing (D6).
  //
  // C-544 D1: the same latch for the end card. One that was not the offline
  // variant when the leave began stays the variant the player last saw, so
  // the ack that closes the socket never swaps in the "no connection" line
  // and its Play again ([_offlineEndCardUpAtLeave]).
  bool _leaving = false;
  bool _lostCardUpAtLeave = false;
  bool _offlineEndCardUpAtLeave = false;

  // C-442 D5: the `game_id` of the last room this screen saw PLAYING and
  // whose `game_over` it has not received. A FINISHED snapshot naming this
  // same game is a game that ended while the screen was not listening.
  // Cleared by the `game_over` this screen does receive, and once the
  // snapshot's own cue has been played.
  String? _playingGameId;

  // C-246 rule 5: the `game_id` every per-game thing below is currently
  // reckoned against. Set from whatever the controller already held at
  // mount (a resume straight into a playing or finished room carries one),
  // then from every `game_started` this screen's own subscription sees. A
  // `game_started` naming a different `game_id` is a rematch's second game
  // starting: every per-game thing this screen holds is dropped before the
  // new id is recorded, in `_resetForNewGame`.
  String? _currentGameId;

  // C-246 rule 3: true while this device's own `rematch` request is open,
  // so a second tap sends nothing. Reset once the request settles, success
  // or failure alike -- `RoomController.rematch` never throws, so the
  // `await` below always resumes.
  bool _rematchInFlight = false;

  /// True after the last rematch tap was refused with `MAINTENANCE`; the end
  /// card words it. Cleared on the next tap.
  bool _rematchRefused = false;
  // Set as the first line of dispose(). _onRematchTap's own setState guard
  // reads this alongside `mounted`, synchronously true from the top of
  // dispose() rather than depending on the framework's own unmount
  // bookkeeping.
  bool _screenDisposed = false;

  // C-268 rules 3 to 5: landing cues (capturedOther, capturedMe, home) held
  // until the token lands on the board, flushed on travel reset or game-over,
  // falling back to kLandingCueFallback if no landing arrives. Dropped on
  // dispose and _resetForNewGame.
  final List<_PendingLandingCues> _pendingLandingCues = <_PendingLandingCues>[];

  // C-468 D5: one gloat on the capturer's yard. Pending entries wait for
  // the same three releases as the landing cues above. The sound timer
  // belongs to the captured seat; a replace or a removal before it fires
  // cancels it.
  BoardGloat? _gloat;
  int _gloatSerial = 0;
  Timer? _gloatSoundTimer;
  Timer? _gloatLifeTimer;
  // C-579 D2: pending until the face's own exit begins, on its normal
  // schedule or because its seat rolled. True from then on.
  Timer? _gloatExitTimer;
  bool _gloatExiting = false;

  // Stuck at home: the count of passed turns per seat with every token in
  // the yard, and the sticker that shows it. Decoration only.
  late final StuckHomeTracker _stuckHome = StuckHomeTracker(
    onChanged: _scheduleGloatRebuild,
  );

  // C-579 D5: the turn banner's text on the last build whose turn was not
  // the controller's settling placeholder.
  String? _heldBannerText;
  final List<_PendingGloat> _pendingGloats = <_PendingGloat>[];

  // C-478 D5, C-500 D1: quick messages. The screen holds one line, the
  // newest, born from the server's `emote` frame only (mine included, no
  // optimistic draw) on its own [kChatBubbleLife] timer. It is drawn in the
  // header band on every body, and the room leaving PLAYING does not take it
  // down. A resync, a dropped link, a new game or the screen going clears it,
  // the way it clears the gloat. [_chatMuted] is owned here and bound both
  // ways to the sheet's switch.
  // C-596: a line up for less than [kChatMinDwell] makes the next accepted
  // line wait, one per seat, in arrival order. One timer ([_chatDwell]) hands
  // over; [_chatDwellOpen] is true from a line's showing until it fires.
  _ChatEntry? _chat;

  /// The last [kMessageLogLines] lines that went up, oldest first, for the
  /// table's message log. Cleared with the bubbles (a resync, a resume, a
  /// new game).
  final List<({String id, String? text, int seat})> _logEntries =
      <({String id, String? text, int seat})>[];
  int _chatSerial = 0;
  final List<_WaitingChat> _chatWaiting = <_WaitingChat>[];
  Timer? _chatDwell;
  bool _chatDwellOpen = false;
  final ValueNotifier<bool> _chatMuted = ValueNotifier<bool>(false);
  // X249: typed lines. Memory only, gone with the screen.
  final TypedChatState _typed = TypedChatState();

  /// Who sat in each seat at the last snapshot, to see an occupant change.
  final Map<int, String> _seatOccupants = <int, String>{};
  // C-520 D1: the device keeps the whole cadence. [_chatAdmitted] holds the
  // instants this seat's sends came back acknowledged, oldest first, the
  // newest [kQuickChatPerWindow] only, read from clock.now(). One timer sits
  // on [quickChatRestsUntil]; the button and the end card chips rest while
  // [_chatRestUntil] is set.
  final List<DateTime> _chatAdmitted = <DateTime>[];
  DateTime? _chatForcedUntil;
  DateTime? _chatRestUntil;
  Duration _chatRestSpan = Duration.zero;
  int _chatRestSerial = 0;
  Timer? _chatCoolTimer;
  bool get _chatCooling => _chatRestUntil != null;

  // C-520 D3: the chat button's own refusal. Motion on, a 300 ms shake keyed
  // by [_chatShakeSerial]; motion off, a [RefusalMark] for 300 ms.
  int _chatShakeSerial = 0;
  bool _chatRefusalMark = false;
  Timer? _chatRefusalTimer;

  // C-384: at most one safe-landing pill. Held like a landing cue until
  // the mover's onMoveLanded (or kLandingCueFallback, or a travel snap),
  // except under reduced motion, where it shows on the moved frame.
  // A newer qualifying move drops the one still waiting and, once it
  // shows, replaces the pill that is up. [_safeCueLandingsToIgnore]
  // counts landings of moves we already replaced, so an earlier move
  // cannot reveal the newer cue. [_safeCueEpoch] drops a snap-reveal
  // that a later clear or a newer move has superseded.
  _PendingSafeCue? _pendingSafeCue;
  int _safeCueLandingsToIgnore = 0;
  int _safeCueEpoch = 0;
  int _safeCueGeneration = 0;
  SafeCue? _safeCue;
  Timer? _safeCueHoldTimer;
  Timer? _safeCueFadeTimer;

  // C-270: moves currently in travel, and the end-card hold entered when
  // game_over arrives while travel is still in flight.
  int _travelCount = 0;
  bool _isEndHeld = false;

  /// C-529 D3: set once a NO_SUCH_ROOM on a PLAYING room has started popping
  /// this route, so a second notification cannot pop twice.
  bool _roomGonePopHandled = false;

  /// C-533 D1: set once a `player_left` naming this seat has started leaving
  /// the route, so a second such frame does nothing.
  bool _removedLeaveHandled = false;

  /// C-708 (PROTOCOL 33 item 8): armed by a `seat_retired` that removes my
  /// own seat for a kick. The `kicked` that follows on the same socket takes
  /// the table home with the kick's own notice; when it never comes, this
  /// takes it home as a removed seat.
  Timer? _ownKickRetireTimer;
  final List<FeedbackCue> _heldGameOverCues = <FeedbackCue>[];
  Timer? _endHoldDwellTimer;
  Timer? _endHoldLimitTimer;

  // C-605 D1: the seat that sat down at the rematch table, for the line the
  // end card shows above its ready chips. [_rematchJoinSerial] counts joins,
  // so a second join restarts the line's entrance as well as its hold.
  EndCardJoin? _rematchJoin;
  int _rematchJoinSerial = 0;
  Timer? _rematchJoinTimer;

  // C-272 rule 4: true while the leave confirmation sheet is open, so a
  // second tap on the corner leave icon does not open a second sheet.
  bool _isLeaveConfirmOpen = false;

  // C-337 rule 3: true once this screen has announced the connection-lost
  // body for the entrance it is currently in, so a rebuild while it stays
  // up never repeats it. Dropped back to false the moment the body stops
  // showing, so the next entrance is announced again.
  bool _announcedConnectionLost = false;

  // C-304: stats fetched from the server's game_log when local gameTranscript
  // is incomplete, and request guards.
  GameStats? _fetchedStats;
  String? _fetchedStatsGameId;
  int _gameLogRequestsCount = 0;
  bool _gameLogFailedSocketDown = false;
  bool _gameLogFetchInFlight = false;
  // C-445 D3: the game the last game_log request was made for, so a snapshot
  // naming that same game does not forget the request already made for it.
  String? _gameLogTargetId;
  // C-704: that request itself, so the end card's fair check waits on it
  // rather than sending a second game_log.
  Future<List<Frame>>? _gameLogRequest;

  @override
  void initState() {
    super.initState();
    _readMicPresent();
    _entranceFromLobby = widget.fromLobby;
    _currentGameId = widget.controller.room?.gameId;
    _lastPhase = widget.controller.phase;
    _notePlayingGame();
    final RoomSnapshot? mountRoom = widget.controller.room;
    if (mountRoom != null &&
        _timerStepsAction(mountRoom) == _TimerStepsAction.arm) {
      _timerPlayedMineVisible = true;
      _announceMountTimerPlayed = true;
    }
    _mountTurnFrame = _lastTurnFrame(widget.controller.gameTranscript);
    // C-442 D4': the turn the screen mounts onto counts as shown, so a
    // later snapshot of the same `k` plays nothing.
    final TurnState? shownTurn = mountRoom?.turn;
    _lastTurnSeat = shownTurn?.seat;
    // C-657 G6: a mount inside a grace opens the gate `grace_ms` after the
    // snapshot. The turn still counts as shown at mount whatever the gate
    // does (C-442 D4'): a later snapshot of the same `k` plays nothing, and
    // the mount's own `your_turn` is held for the opening by
    // `_checkMountTurnCue`.
    _shutMountGate(mountRoom);
    if (shownTurn != null &&
        shownTurn.seat == widget.controller.seat &&
        shownTurn.phase == TurnPhase.awaitRoll) {
      _yourTurnPlayedK = shownTurn.k;
    }
    // C-590 D4: the turn the screen mounts onto counts as announced, but
    // C-612 D1: only when this device's record shows the game past its first
    // turn (a `rolled` frame). A fresh game from the lobby leaves it null, so
    // its first turn is weighed like the first turn after a rematch.
    if (shownTurn != null &&
        mountRoom?.state == RoomState.playing &&
        _hasRolledFrame(widget.controller.gameTranscript)) {
      _nextSeenSeat = shownTurn.seat;
    }
    _seenRolls = List<(int k, int face)>.of(
      widget.controller.room?.recentRolls ?? const <(int k, int face)>[],
    );
    _syncSeatFaceMemory();
    widget.controller.addListener(_onControllerChanged);
    _chatMuted.addListener(_onChatMutedChanged);
    _typed.addListener(_onTypedChanged);
    _forgetChangedOccupants();
    _frameSub = widget.controller.frames.listen(_onFrame);
    WidgetsBinding.instance.addObserver(this);
    // K9: this screen can mount straight into a turn already mid-queue
    // (a resumed app, a reconnect) with no `turn` or `rolled` frame of
    // its own to have called `_rememberQueue` from. The queue the room
    // snapshot already carries is just as much "the queue the client
    // held for that seat" as one read off a frame, so seed it the same
    // way; the very next `turn` frame for this seat overwrites it as
    // usual.
    final TurnState? mountTurn = widget.controller.room?.turn;
    if (mountTurn != null) {
      _rememberQueue(mountTurn.seat, mountTurn.queue);
    }
    _syncCountdown();
    unawaited(_loadHintUsed());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeFetchGameLog();
      // C-540 D1: mounted onto a controller that was already refused.
      if (mounted) {
        _leaveIfSeatRefused();
      }
      // C-612 D2: no frame follows a fresh mount until the next turn, so the
      // first turn's "you're next" is weighed once the first frame is laid
      // out. A seat already weighed (a resume, or a frame that got here
      // first) says nothing.
      final RoomSnapshot? shownRoom = widget.controller.room;
      if (mounted && shownRoom != null) {
        _announceYouAreNext(shownRoom);
      }
    });
  }

  /// C-471 D5. A missing or unreadable store leaves the hint unused.
  Future<void> _loadHintUsed() async {
    String? stored;
    try {
      stored = await SessionMemory.hintUsedGameId();
    } on Object {
      stored = null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _storedHintGameId = stored;
      _hintStoreRead = true;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // C-554 D3: the new game is announced ahead of any turn cue or line the
    // same mount produces.
    _syncEntrance();
    _syncEndCardAnnouncements();
    if (_announceMountTimerPlayed) {
      _announceMountTimerPlayed = false;
      _announce(AppLocalizations.of(context).gameTimerPlayedMine);
    }
    _checkMountTurnCue();
    _releaseMoveGuard();
    _syncAutoMove();
    _syncConnectionLostAnnouncement();
    _syncUpdateRequiredAnnouncement();
  }

  @override
  void dispose() {
    _logTimer?.cancel();
    _screenDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _voiceSession?.removeListener(_onVoiceSessionChanged);
    _voiceSession?.dispose();
    _voiceSession = null;
    _micLineTimer?.cancel();
    _spokenLine.dispose();
    _countdownTimer?.cancel();
    _countdownRemaining.dispose();
    _ownKickRetireTimer?.cancel();
    _cancelGateTimers();
    _cancelFlights();
    _autoMoveTimer?.cancel();
    _autoMoveCeilingTimer?.cancel();
    _rollNoAnswerTimer?.cancel();
    _noMoveTimer?.cancel();
    _ownRollHoldTimer?.cancel();
    _timerPlayedOtherTimer?.cancel();
    _rulesetNoticeTimer?.cancel();
    _trayDeadTimer?.cancel();
    _watchDeadTimer?.cancel();
    _seatMovedTimer?.cancel();
    _dropPendingWatchDead();
    _dropPendingLandingCues();
    _clearSafeCue();
    _endHoldDwellTimer?.cancel();
    _endHoldLimitTimer?.cancel();
    _rematchJoinTimer?.cancel();
    _heldGameOverCues.clear();
    _isEndHeld = false;
    _mountTurnFrame = null;
    _frameSub?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    // C-468 D5: disposing before the 250 ms cancels the captured seat's sound.
    _removeGloat();
    _stuckHome.dispose();
    _chatCoolTimer?.cancel();
    _chatRefusalTimer?.cancel();
    _clearChatBubbles();
    _chatMuted.removeListener(_onChatMutedChanged);
    _typed.removeListener(_onTypedChanged);
    _typed.holdDraft('');
    // Not disposed either: an open sheet can still be listening.
    // Not disposed: an open quick messages sheet can still write the switch.
    super.dispose();
  }

  /// C-236 rule 2: every cue `cuesForFrame` derives for this frame, played
  /// in list order, synchronously, through the one `FeedbackService`
  /// `FeedbackScope.of` finds. This is the only place a cue is played for a
  /// frame; the derivation is `cuesForFrame`'s and only its.
  ///
  /// Also arms or drops the no-move hold (rule 4, amended 4a/4b): a
  /// `rolled` naming my seat with an empty `legal` arms it with the face
  /// that `rolled` carried. Any other `rolled` that carries a value --
  /// another seat's roll included, since the die is shared -- drops an
  /// earlier hold; a `rolled` with no readable `value` changes nothing,
  /// there being no new face to take the die's place.
  void _onFrame(Frame frame) {
    // C-478 D5.4: a quick message is chatter. It changes no state here, owes
    // no cue and reaches none of the bookkeeping below.
    if (frame.type == 'emote') {
      _onEmoteFrame(frame);
      return;
    }
    // X249: a typed line is chatter too, and never reaches the bookkeeping.
    if (frame.type == 'say') {
      _onSayFrame(frame);
      return;
    }
    // C-708 (section 35 item 5): my roll was played when my die landed on the
    // face its `pre` carried. The server's `rolled` that confirms it changes
    // nothing on screen and plays nothing; one that differs is resynced by
    // the controller, and the snapshot it brings is what is drawn.
    if (frame.type == 'rolled' && widget.controller.isPreEcho(frame)) {
      return;
    }
    // C-540 D3 items 1 and 2: the new screen (the end card with its cue, or
    // the new board) must not arrive under a scrim, so this runs ahead of
    // every cue and announcement the frame owes.
    if (frame.type == 'game_over' || frame.type == 'game_started') {
      // C-657: a game that ends or begins owes no gate. The first turn after
      // `game_started` has no seat before it to pass from (G1).
      _closeGate();
      if (frame.type == 'game_started') {
        _lastTurnSeat = null;
      }
      _closeOwnSheets();
      _closeSheetRoute(_kickSheetRoute);
      _kickSheetRoute = null;
      _dropRulesetNotice();
    }
    // C-246 rule 5: a `game_started` naming a game this screen has not
    // already recorded is the next game after a rematch (or the very
    // first game, handled the same way since `_currentGameId` starts
    // null). Every per-game thing this screen holds is dropped before
    // this frame itself becomes the new list's first entry, so game two's
    // stats never carry a single frame of game one's.
    if (frame.type == 'game_started') {
      final String? gameId = _stringAt(frame.data, 'game_id');
      if (gameId != null && gameId != _currentGameId) {
        _resetForNewGame();
        _currentGameId = gameId;
      }
    }
    // C-445 D3: a snapshot (a `room` frame, C-442's meaning) of a PLAYING or
    // FINISHED game this screen has not recorded is the next game seen from
    // a phone that was away through the rematch, which never gets that
    // game's `game_started`. It starts the new game exactly as that frame
    // would, ahead of the re-base `_onSnapshotFrame` runs below, so the
    // re-base and the per-turn memory begin from the new game.
    if (frame.type == 'room') {
      RoomSnapshot? snapshot;
      try {
        snapshot = RoomSnapshot.fromJson(frame.data);
      } on SnapshotFormatException {
        snapshot = null;
      }
      final String? gameId = snapshot?.gameId;
      if (snapshot != null &&
          gameId != null &&
          snapshot.state != RoomState.lobby &&
          gameId != _currentGameId) {
        // The controller applies a snapshot before this screen sees its
        // frame, so the end card may already have asked for this game's
        // log; that request, its answer and its count belong to the game
        // the snapshot names and survive the reset.
        final bool keepLogFetch = _gameLogTargetId == gameId;
        final GameStats? keptStats = _fetchedStats;
        final String? keptStatsGameId = _fetchedStatsGameId;
        final int keptRequests = _gameLogRequestsCount;
        final bool keptFailed = _gameLogFailedSocketDown;
        final bool keptInFlight = _gameLogFetchInFlight;
        _resetForNewGame();
        _currentGameId = gameId;
        if (keepLogFetch) {
          _gameLogTargetId = gameId;
          _fetchedStats = keptStats;
          _fetchedStatsGameId = keptStatsGameId;
          _gameLogRequestsCount = keptRequests;
          _gameLogFailedSocketDown = keptFailed;
          _gameLogFetchInFlight = keptInFlight;
        }
      }
    }

    List<FeedbackCue> cues = cuesForFrame(
      frame,
      mySeat: widget.controller.seat,
    );
    // C-657 G1, G2: a `turn` that passes the turn shuts the gate and holds
    // its `your_turn` back until the gate opens (G4).
    if (frame.type == 'turn') {
      cues = _gateTurnFrame(frame, cues);
    }
    // C-657 G7: a `rolled` of the seat the gate is held for opens it at
    // once, ahead of the cues this `rolled` plays, and is shown as today.
    if (frame.type == 'rolled' &&
        _gateSeat != null &&
        _intAt(frame.data, 'seat') == _gateSeat &&
        !widget.controller.hasDesynced) {
      _openGate();
    }
    // C-568 D3: read ahead of `_trackRollQueue`, which is what moves the
    // queue this screen last knew for the seat.
    final bool thirdSix = _isThirdSix(frame);
    // docs/PROTOCOL.md section 21 (C-362 Part B), order 365, K9/K10: must
    // run ahead of every use of `cues` below, since a 6 (or a bonus roll)
    // that still owes another roll makes `cuesForFrame` answer `noMove`
    // for this same `rolled` -- correct for an old server's genuine dead
    // roll, wrong here.
    final bool owesRoll = _trackRollQueue(frame);
    if (owesRoll) {
      cues = cues
          .where((FeedbackCue cue) => cue != FeedbackCue.noMove)
          .toList();
    }
    _trackExtraRoll(frame, owesRoll: owesRoll);
    _armOwnRollHold(
      frame,
      owesRoll: owesRoll,
      isDead: thirdSix || cues.contains(FeedbackCue.noMove),
    );
    // C-474 D3.3: the announcement below plays before the notice arms, so
    // the reason is taken first and both read the same one.
    if (frame.type == 'rolled' && cues.contains(FeedbackCue.noMove)) {
      _resolveNoMoveReason(_intAt(frame.data, 'value'), thirdSix: thirdSix);
    }
    if (frame.type == 'turn' && cues.contains(FeedbackCue.yourTurn)) {
      final TurnState? liveTurn = widget.controller.room?.turn;
      if (liveTurn != null && liveTurn.seat == widget.controller.seat) {
        _yourTurnPlayedK = liveTurn.k;
      }
    }
    if (frame.type == 'turn') {
      final RoomSnapshot? liveRoom = widget.controller.room;
      if (liveRoom != null) {
        _announceYouAreNext(liveRoom);
      }
    }
    if (frame.type == 'game_over') {
      _playingGameId = null;
    }
    final FeedbackService feedback = FeedbackScope.of(context);
    final int? from = _intAt(frame.data, 'from');
    final int? to = _intAt(frame.data, 'to');
    final int? moverSeat = _intAt(frame.data, 'seat');
    final int? moverToken = _intAt(frame.data, 'token');
    final int? victimSeat = frame.type == 'moved'
        ? _capturedVictimSeat(frame.data)
        : null;
    final bool isTravellingMove =
        frame.type == 'moved' &&
        moverSeat != null &&
        moverToken != null &&
        from != null &&
        to != null &&
        from != to;
    if (isTravellingMove) {
      _travelCount++;
      _markLegTravelling(moverSeat, moverToken);
      if (victimSeat != null) {
        final String key = _travelKey(moverSeat, moverToken);
        _captureLegs[key] = (_captureLegs[key] ?? 0) + 1;
      }
    }

    final bool zeroTravel =
        frame.type == 'moved' && from != null && to != null && from == to;

    // C-426 D3/D4 (order 428, docs/PROTOCOL.md section 22): the raw
    // `rolled` / `moved` data this screen already switches on above
    // carries `by: "timer"` exactly on a frame the turn expiry produced.
    // D6: no cue, no haptic, no sound changes for this -- every cue this
    // frame derived above already played (or will play, below) exactly
    // as it would have without `by`.
    if ((frame.type == 'rolled' || frame.type == 'moved') &&
        _stringAt(frame.data, 'by') == 'timer') {
      _onTimerPlayedFrame(moverSeat);
    }
    if (frame.type == 'game_over') {
      _dropTimerPlayedNoticesOnGameOver();
    }
    if (frame.type == 'room') {
      _onSnapshotFrame(frame);
    }

    final int? ownSeatForEnter = widget.controller.seat;
    final bool myTokenEntered =
        frame.type == 'moved' &&
        !widget.controller.hasDesynced &&
        ownSeatForEnter != null &&
        moverSeat == ownSeatForEnter &&
        moverToken != null &&
        from == -1 &&
        to == 0;
    if (myTokenEntered) {
      cues = <FeedbackCue>[...cues, FeedbackCue.enter];
    }

    if (frame.type == 'game_over' && _travelCount > 0) {
      _isEndHeld = true;
      _heldGameOverCues.addAll(cues);
      _endHoldLimitTimer?.cancel();
      _endHoldLimitTimer = Timer(kEndCardHoldLimit, _releaseEndHold);
      _clearPendingHold();
      if (mounted) {
        setState(() {});
      }
    } else if (frame.type == 'moved' &&
        !zeroTravel &&
        moverSeat != null &&
        moverToken != null) {
      final List<FeedbackCue> immediateCues = <FeedbackCue>[];
      final List<FeedbackCue> landingCues = <FeedbackCue>[];
      for (final FeedbackCue cue in cues) {
        if (_isLandingCue(cue)) {
          landingCues.add(cue);
        } else {
          immediateCues.add(cue);
        }
      }
      for (final FeedbackCue cue in immediateCues) {
        _playCue(feedback, cue);
      }
      if (landingCues.isNotEmpty) {
        _holdLandingCues(
          moverSeat,
          moverToken,
          landingCues,
          victimSeat: victimSeat,
        );
      }
    } else {
      if (frame.type == 'game_over') {
        _flushPendingLandingCues();
        _maybeFetchGameLog();
      }
      for (final FeedbackCue cue in cues) {
        _playCue(feedback, cue, moverSeat: moverSeat, victimSeat: victimSeat);
      }
    }
    if (frame.type == 'player_joined' &&
        cues.contains(FeedbackCue.friendJoined)) {
      _onRematchJoin(frame);
    }
    // C-468 D4: my own roll that left neither canMove nor noMove after the
    // queue filter. Those two clips are themselves the landing.
    _maybePlayOwnDieLand(frame, cues);
    // X-A11Y-1: my own die landing on a six (live roll, not dead/voided).
    _maybePlayOwnSix(frame, cues, thirdSix: thirdSix);
    // C-468 D5: a live moved with a capture. A snapshot never reaches
    // this, and a resync's ignored frames are skipped inside.
    if (frame.type == 'moved') {
      _considerGloat(frame);
    }
    // C-579 D1: the capturer's bonus roll is the event, the face is
    // decoration around it.
    if (frame.type == 'rolled') {
      _yieldGloatToRoll(frame);
    }
    if (frame.type == 'game_over') {
      // Still in the air: the landing may still start one. Already down:
      // the end card takes the board, so nothing pending may start later.
      _removeGloat(pending: _travelCount == 0);
    }
    _stuckHome.onFrame(
      type: frame.type,
      data: frame.data,
      room: widget.controller.room,
      desynced: widget.controller.hasDesynced,
    );
    // C-377 D5: a move or a passed turn while a throw is travelling
    // shortens that throw. It does not play a cue of its own (D9).
    if (frame.type == 'moved' || frame.type == 'turn_passed') {
      _hurryActiveThrow();
    }
    if (frame.type == 'rolled') {
      // C-699: once this device's own throw is in play, no other seat's
      // watcher dead line is shown, now or later (a showing one is dropped,
      // a pending one for a throw still in the air is discarded).
      final int? ownSeat = widget.controller.seat;
      if (ownSeat != null &&
          !cues.contains(FeedbackCue.noMove) &&
          _intAt(frame.data, 'seat') == ownSeat &&
          _intAt(frame.data, 'value') != null) {
        _dropPendingWatchDead();
        _dropWatchDead();
      }
      if (cues.contains(FeedbackCue.noMove)) {
        _armNoMoveHold(_intAt(frame.data, 'value'), thirdSix: thirdSix);
      } else if (_intAt(frame.data, 'value') != null) {
        _dropNoMoveHold();
        _dropTrayDead();
      }
    }

    // C-246 rule 6, C-316 rule 3: a seat removed by a host-forced start receives
    // a `player_left` naming its own seat and nothing further from the room
    // (docs/PROTOCOL.md section 16.9 rule 1). Leaves with
    // GameScreenResult.removed through the route, not a bare pop, so a sheet
    // above the table (C-533 D1) is dismissed with it.
    if (frame.type == 'player_left') {
      final int? seatValue = _intAt(frame.data, 'seat');
      if (seatValue != null &&
          seatValue == widget.controller.seat &&
          !_removedLeaveHandled &&
          !_staysOnEndCard(seatValue)) {
        _removedLeaveHandled = true;
        _clearSafeCue();
        _leaveGameRoute(GameScreenResult.removed);
      }
    }

    _onRulesetFrame(frame);

    if (frame.type == 'game_over') {
      _clearSafeCue();
    } else {
      _considerSafeCue(frame);
    }
    _landOwnWalkedMove(frame);
  }

  /// C-742: a `moved` of my own token whose local walk already landed on the
  /// frame's `to`. The board has nothing left to walk, so no landing will be
  /// reported for it: the landing is taken here, on the frame, which plays the
  /// held landing cues, starts the gloat and the capture flight wait.
  void _landOwnWalkedMove(Frame frame) {
    if (frame.type != 'moved') {
      return;
    }
    final own = _ownWalkLanding;
    final int? seat = _intAt(frame.data, 'seat');
    final int? token = _intAt(frame.data, 'token');
    if (own == null ||
        seat == null ||
        seat != widget.controller.seat ||
        token != own.token) {
      return;
    }
    _ownWalkLanding = null;
    if (own.landed && _intAt(frame.data, 'to') == own.to) {
      _onBoardMoveLanded(seat, own.token);
    }
  }

  static bool _isLandingCue(FeedbackCue cue) =>
      cue == FeedbackCue.capturedOther ||
      cue == FeedbackCue.capturedMe ||
      cue == FeedbackCue.captureSeen ||
      cue == FeedbackCue.home ||
      cue == FeedbackCue.enter;

  /// The seat of the first entry of a `moved` frame's `captured` list, the
  /// victim a capture line names (C-588 D3); null when there is none.
  static int? _capturedVictimSeat(Map<String, Object?> data) {
    final Object? captured = data['captured'];
    if (captured is! List || captured.isEmpty) {
      return null;
    }
    final Object? first = captured.first;
    if (first is! Map) {
      return null;
    }
    final Object? seat = first['seat'];
    return seat is int ? seat : null;
  }

  void _playCues(List<FeedbackCue> cues, {int? moverSeat, int? victimSeat}) {
    if (!mounted || cues.isEmpty) {
      return;
    }
    final FeedbackService feedback = FeedbackScope.of(context);
    for (final FeedbackCue cue in cues) {
      _playCue(feedback, cue, moverSeat: moverSeat, victimSeat: victimSeat);
    }
  }

  /// C-605 D1: another seat sat down while the end card is up, so the card
  /// says who, for [kFriendJoinedLineHold], and a screen reader hears the same
  /// text once. The cue itself was played by the caller exactly as before
  /// (D2); outside the end card nothing is shown or spoken. The name is the
  /// live room's label for the seat, the frame's own name when the room has
  /// not taken the seat yet.
  void _onRematchJoin(Frame frame) {
    if (!mounted || !_endCardOnScreen()) {
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    if (seat == null || seat < 0 || seat >= LudoColors.seats.length) {
      return;
    }
    final String name = _seatNameFor(seat) ?? _joinedSeatName(frame, seat);
    if (name.isEmpty) {
      return;
    }
    _rematchJoinTimer?.cancel();
    _rematchJoinTimer = Timer(kFriendJoinedLineHold, () {
      if (!mounted) {
        return;
      }
      setState(() => _rematchJoin = null);
    });
    setState(() {
      _rematchJoinSerial += 1;
      _rematchJoin = EndCardJoin(
        seat: seat,
        name: name,
        serial: _rematchJoinSerial,
      );
    });
    _announce(AppLocalizations.of(context).lobbyFriendJoined(name));
  }

  /// C-708: the name a `player_joined` the room has not taken yet is shown
  /// by. A computer seat (the frame carries `bot`) is its character's name in
  /// the app's language, through the one name rule, never the wire's English
  /// name; a person is the name they sent.
  String _joinedSeatName(Frame frame, int seat) {
    final String? wireName = _stringAt(frame.data, 'name');
    // No name on the frame: the empty name, which the caller skips.
    final String noName = wireName ?? '';
    if (wireName == null) {
      return noName;
    }
    final int? botValue = _intAt(frame.data, 'bot');
    final int? bot = botValue != null && botValue >= 1 && botValue <= 6
        ? botValue
        : null;
    return seatShownName(
      AppLocalizations.of(context),
      SeatState(
        seat: seat,
        name: wireName,
        connected: true,
        tokens: const <int>[-1, -1, -1, -1],
        clientSeed: null,
        seedOrigin: null,
        via: bot != null ? SeatVia.bot : SeatVia.unknown,
        bot: bot,
      ),
    );
  }

  /// C-337 rule 1: the one place a cue is both played through the feedback
  /// service and, when it is felt, announced to a screen reader in the same
  /// synchronous call. Every place on this screen that plays a cue -- the
  /// two loops in [_onFrame], [_playCues] (landing cues released on
  /// landing, on the fallback timer, or with the end-card hold), and the
  /// mount-time `yourTurn` in [_checkMountTurnCue] -- calls this and only
  /// this, so rule 1 holds by construction rather than by each site
  /// remembering to add its own announcement.
  void _playCue(
    FeedbackService feedback,
    FeedbackCue cue, {
    RoomSnapshot? snapshot,
    int? moverSeat,
    int? victimSeat,
  }) {
    feedback.play(cue);
    if (cue == FeedbackCue.yourTurn) {
      // C-518 D1, C-540 D3: my turn closes the sheets I opened, silently.
      _closeOwnSheets();
    }
    final String? message = _announcementFor(
      cue,
      snapshot: snapshot,
      moverSeat: moverSeat,
      victimSeat: victimSeat,
    );
    if (message != null) {
      _announce(message);
    }
  }

  /// C-518 D1, C-540 D3. Closes the sheets this screen opened (the
  /// quick-message sheet, the leave confirm and the end card's fair-hint
  /// sheet), whichever are still up. Only each sheet's own route is closed:
  /// on top it pops with its exit motion, under a dialog it is removed in
  /// place, and a route that already left is left alone.
  void _closeOwnSheets() {
    _closeSheetRoute(_chatSheetRoute);
    _chatSheetRoute = null;
    _closeSheetRoute(_leaveConfirmRoute);
    _leaveConfirmRoute = null;
    _closeSheetRoute(_fairHintRoute);
    _fairHintRoute = null;
  }

  void _closeSheetRoute(Route<void>? route) {
    if (route == null || !route.isActive) {
      return;
    }
    final NavigatorState? navigator = route.navigator;
    if (navigator == null) {
      return;
    }
    if (route.isCurrent) {
      navigator.pop();
    } else {
      navigator.removeRoute(route);
    }
  }

  /// Rule 1's table. Rule 2: `canMove`, `step`, `invalidTap` and `tap` are
  /// not felt-event words for a screen reader -- the die and the legal
  /// tokens already carry labels -- and answer null here, which [_playCue]
  /// takes as "nothing to announce", never an empty string sent to
  /// [SemanticsService]. `tap` itself is never played through [_playCue]
  /// (C-422 D2/D3 play it straight off the die and token tap handlers, in
  /// the tap's own frame, not through the frame-driven table rule 1
  /// covers); the case below exists only so this switch stays exhaustive.
  /// `dieLand` and `gloat` are sound only and answer null (C-468 D4, D5).
  ///
  /// C-588 D3: the three capture lines name the other party, read off the
  /// same seat labels the banner uses. A name that cannot be resolved falls
  /// back to the unnamed line, and `captureSeen` then says nothing.
  String? _announcementFor(
    FeedbackCue cue, {
    RoomSnapshot? snapshot,
    int? moverSeat,
    int? victimSeat,
  }) {
    final AppLocalizations loc = AppLocalizations.of(context);
    switch (cue) {
      case FeedbackCue.yourTurn:
        return loc.gameYourTurnStale;
      case FeedbackCue.noMove:
        // C-474 D3.3: the same line the notice shows.
        return _noMoveLine(loc, _noMoveReason);
      case FeedbackCue.capturedOther:
        final String? victim = _seatNameFor(victimSeat);
        return victim == null
            ? loc.announceCapturedOther
            : loc.announceCapturedOtherNamed(victim);
      case FeedbackCue.capturedMe:
        final String? mover = _seatNameFor(moverSeat);
        return mover == null
            ? loc.announceCapturedMe
            : loc.announceCapturedMeNamed(mover);
      case FeedbackCue.captureSeen:
        final String? capturer = _seatNameFor(moverSeat);
        final String? struck = _seatNameFor(victimSeat);
        if (capturer == null || struck == null) {
          return null;
        }
        return loc.announceCaptureSeen(capturer, struck);
      case FeedbackCue.home:
        return loc.announceHome;
      case FeedbackCue.win:
        return loc.gameOverYouWin;
      case FeedbackCue.gameOver:
        return _gameOverAnnouncement(loc, snapshot: snapshot);
      case FeedbackCue.canMove:
      case FeedbackCue.step:
      case FeedbackCue.invalidTap:
      case FeedbackCue.tap:
      case FeedbackCue.dieLand:
      case FeedbackCue.gloat:
      case FeedbackCue.friendJoined:
      case FeedbackCue.voiceAsk:
      case FeedbackCue.voiceAccepted:
      case FeedbackCue.voiceDeclined:
      case FeedbackCue.voiceOn:
      case FeedbackCue.voiceOff:
      case FeedbackCue.enter:
      case FeedbackCue.six:
      case FeedbackCue.timerLow:
      case FeedbackCue.knock:
      case FeedbackCue.startAsked:
      case FeedbackCue.chatRefused:
        return null;
    }
  }

  /// The banner's display name for [seat] in the room the controller holds,
  /// or null when [seat] is null or no longer in the room.
  String? _seatNameFor(int? seat) {
    final RoomSnapshot? room = widget.controller.room;
    if (seat == null || room == null) {
      return null;
    }
    return seatLabelsFor(context, room.seats)[seat];
  }

  /// Rule 1's `gameOver` row: the winner's name, read off the room the same
  /// way [_gameOverBody] itself resolves it, or [AppLocalizations.gameOverEnded]
  /// when the winning seat cannot be named (no winner sent, or a winner
  /// naming a seat no longer in the room).
  ///
  /// C-442 D5: a snapshot that is being played for is not yet the room the
  /// controller holds when its frame reaches this screen, so the caller
  /// hands it in and the winner is read off it.
  String _gameOverAnnouncement(AppLocalizations loc, {RoomSnapshot? snapshot}) {
    final RoomSnapshot? room = snapshot ?? widget.controller.room;
    final int? winner = room?.winner;
    if (room != null && winner != null) {
      final Map<int, String> names = seatLabelsFor(context, room.seats);
      for (final SeatState seatState in room.seats) {
        if (seatState.seat == winner) {
          return loc.gameOverPlayerWins(names[seatState.seat]!);
        }
      }
    }
    return loc.gameOverEnded;
  }

  /// The one call to [SemanticsService.sendAnnouncement] every announcement
  /// on this screen -- a felt cue, the die's no-answer line, the
  /// connection-lost body -- goes through, the same shape
  /// [_announceAutoMove] already uses.
  void _announce(String message) {
    if (!mounted || message.isEmpty) {
      return;
    }
    SemanticsService.sendAnnouncement(
      View.of(context),
      message,
      Directionality.of(context),
    );
    _spokenLine.speak(message);
  }

  /// C-590 D4: speaks "You're next" once when a turn change makes my seat
  /// the one after the current seat at a table of three or more. Sight and
  /// speech only: no cue, no haptic, no sound. A turn of the seat already
  /// weighed (an extra roll, a replay of the same turn) says nothing.
  void _announceYouAreNext(RoomSnapshot room) {
    final TurnState? turn = room.turn;
    final int? mySeat = widget.controller.seat;
    if (turn == null ||
        turn.settling ||
        room.state != RoomState.playing ||
        mySeat == null) {
      return;
    }
    // C-660 M5: a turn still behind the gate is weighed at the opening.
    if (_gateShutFor(turn)) {
      return;
    }
    final bool newSeat = _nextSeenSeat != turn.seat;
    _nextSeenSeat = turn.seat;
    if (!newSeat) {
      return;
    }
    final List<int> inPlay = _seatsInPlayOf(room);
    if (inPlay.toSet().length < 3 ||
        nextSeatInPlay(inPlay, turn.seat) != mySeat) {
      return;
    }
    _announce(AppLocalizations.of(context).gameYouAreNextAnnounce);
  }

  /// C-656 S1, S2, S5: what the ruleset's own frames owe the screen, after
  /// the controller has reduced them. A notice for each, and for my first
  /// place the `win` cue; nothing else plays here (the release `rolled`
  /// already derives `canMove`, the last token's `moved` already played
  /// `home`). A frame the controller did not apply (a resync dropped it)
  /// changed nothing underneath, so it shows nothing.
  void _onRulesetFrame(Frame frame) {
    if (!mounted) {
      return;
    }
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null || controller.hasDesynced) {
      return;
    }
    final int? mySeat = controller.seat;
    if (frame.type == 'sixes_granted') {
      _onSixesGranted(frame, room, mySeat);
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    if (seat == null) {
      return;
    }
    final String name = _seatNameFor(seat) ?? '';
    switch (frame.type) {
      case 'release_declined':
        _showRulesetNotice(
          _RulesetNotice(_RulesetNoticeKind.releaseDeclined, name: name),
        );
      case 'turn':
        final TurnState? turn = room.turn;
        // The banked six is shown when the turn begins: here when no gate is
        // held for it, otherwise at the opening (see _releaseGate).
        if (turn != null && seat == mySeat && turn.seat == seat) {
          _bankedPending = (turn.banked ?? 0) > 0;
          // Shown now unless a gate is held and another notice is still up:
          // that one is not cut short, this one waits for the opening.
          if (!_gateShutFor(turn) || _rulesetNotice == null) {
            _showBankedNotice(turn);
          }
        }
      case 'rolled':
        final Object? legal = frame.data['legal'];
        final TurnState? turn = room.turn;
        if (frame.data['release'] != true ||
            legal is! List ||
            legal.isEmpty ||
            turn == null ||
            turn.seat != seat ||
            !turn.release) {
          return;
        }
        if (turn.offer) {
          // The offer line is drawn from the turn for as long as the answer
          // is pending; it is read out once, here.
          _announce(
            _offerLine(AppLocalizations.of(context), turn, mySeat, name),
          );
          return;
        }
        _showRulesetNotice(
          seat == mySeat
              ? const _RulesetNotice(_RulesetNoticeKind.releaseMine)
              : _RulesetNotice(_RulesetNoticeKind.releaseOther, name: name),
        );
      case 'seat_finished':
        final int? place = _intAt(frame.data, 'place');
        if (place == null || !room.placings.contains(seat)) {
          return;
        }
        final bool mine = seat == mySeat;
        // My first place is the one place that is felt: the win cue speaks
        // for itself, so the notice is not read out a second time.
        _showRulesetNotice(
          mine
              ? _RulesetNotice(_RulesetNoticeKind.finishedMine, place: place)
              : _RulesetNotice(
                  _RulesetNoticeKind.finishedOther,
                  name: name,
                  place: place,
                ),
          announce: !(mine && place == 1),
        );
        if (mine && place == 1) {
          _playCue(FeedbackScope.of(context), FeedbackCue.win);
        }
      case 'seat_retired':
        if (!room.retired.contains(seat)) {
          return;
        }
        final _RulesetNoticeKind kind;
        switch (_stringAt(frame.data, 'reason')) {
          case 'absent':
            kind = _RulesetNoticeKind.retiredAbsent;
          case 'kicked':
            kind = _RulesetNoticeKind.retiredKicked;
          default:
            kind = _RulesetNoticeKind.retiredLeft;
        }
        _showRulesetNotice(_RulesetNotice(kind, name: name));
    }
  }

  /// PROTOCOL 30 rule 3: the seat whose release was taken is the one holding
  /// the turn when the grant arrives (the frame names only the seats granted).
  void _onSixesGranted(Frame frame, RoomSnapshot room, int? mySeat) {
    final TurnState? turn = room.turn;
    final Object? seatsRaw = frame.data['seats'];
    if (turn == null || seatsRaw is! List) {
      return;
    }
    final String name = _seatNameFor(turn.seat) ?? '';
    final bool granted = mySeat != null && seatsRaw.contains(mySeat);
    _showRulesetNotice(
      _RulesetNotice(
        granted
            ? _RulesetNoticeKind.releaseTakenGranted
            : _RulesetNoticeKind.releaseTakenOthers,
        name: name,
      ),
    );
  }

  void _showBankedNotice(TurnState turn) {
    if (_bankedPending &&
        _isSharedRuleset(widget.controller.room?.rules.ruleset) &&
        (turn.banked ?? 0) > 0 &&
        turn.phase == TurnPhase.awaitRoll) {
      _bankedPending = false;
      _showRulesetNotice(
        const _RulesetNotice(_RulesetNoticeKind.releaseBanked),
      );
    }
  }

  /// The words of the offer for whoever reads them: mine, or another seat's.
  String _offerLine(
    AppLocalizations loc,
    TurnState turn,
    int? mySeat,
    String name,
  ) {
    return turn.seat == mySeat
        ? loc.gameReleaseOfferNotice
        : loc.gameReleaseOfferOther(name);
  }

  void _showRulesetNotice(_RulesetNotice notice, {bool announce = true}) {
    if (!mounted) {
      return;
    }
    _rulesetNoticeTimer?.cancel();
    _rulesetNoticeTimer = Timer(_rulesetNoticeHold, _dropRulesetNotice);
    setState(() => _rulesetNotice = notice);
    if (announce) {
      _announce(_rulesetNoticeLine(AppLocalizations.of(context), notice));
    }
  }

  void _dropRulesetNotice() {
    _rulesetNoticeTimer?.cancel();
    _rulesetNoticeTimer = null;
    if (!mounted || _rulesetNotice == null) {
      _rulesetNotice = null;
      return;
    }
    setState(() => _rulesetNotice = null);
  }

  /// The words of [notice] in the ambient locale. The place word comes from
  /// `placeWord`, the same one the board badge and the end card speak.
  String _rulesetNoticeLine(AppLocalizations loc, _RulesetNotice notice) {
    final int place = notice.place ?? 0;
    switch (notice.kind) {
      case _RulesetNoticeKind.releaseMine:
        return loc.gameReleaseNoticeMine;
      case _RulesetNoticeKind.releaseOther:
        return loc.gameReleaseNoticeOther(notice.name);
      case _RulesetNoticeKind.releaseDeclined:
        return loc.gameReleaseDeclinedOther(notice.name);
      case _RulesetNoticeKind.releaseTakenOthers:
        return loc.gameReleaseTakenOthers(notice.name);
      case _RulesetNoticeKind.releaseTakenGranted:
        return loc.gameReleaseTakenGranted(notice.name);
      case _RulesetNoticeKind.releaseBanked:
        return loc.gameReleaseBanked;
      case _RulesetNoticeKind.finishedMine:
        return loc.gameSeatFinishedMine(placeWord(loc, place));
      case _RulesetNoticeKind.finishedOther:
        return loc.gameSeatFinishedOther(notice.name, placeWord(loc, place));
      case _RulesetNoticeKind.retiredLeft:
        return loc.gameSeatRetiredLeft(notice.name);
      case _RulesetNoticeKind.retiredAbsent:
        return loc.gameSeatRetiredAbsent(notice.name);
      case _RulesetNoticeKind.retiredKicked:
        return loc.gameSeatRetiredKicked(notice.name);
      case _RulesetNoticeKind.kickBack:
        return loc.gameKickRefusedBack(notice.name);
      case _RulesetNoticeKind.kickFailed:
        return loc.gameKickFailed(notice.name);
    }
  }

  /// C-656 S5: my own `player_left` after `game_over` does not take me off
  /// the end card while my seat is among the retired ones: the server frees
  /// the seat, the card stays until I choose New table or leave. Read off
  /// the finished game the card is drawn from, and off the live room.
  bool _staysOnEndCard(int mySeat) {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null || room.state != RoomState.finished) {
      return false;
    }
    return room.retired.contains(mySeat) ||
        (controller.lastFinished?.retired.contains(mySeat) ?? false);
  }

  /// C-656 S6, C-708 (PROTOCOL 33 item 8): the host may remove any seat still
  /// in play other than their own, in a 2026-11 game that is under way: away
  /// or connected, a person or a computer. A finished or a retired seat is
  /// not in play.
  bool _kickEligible(RoomSnapshot room, int seat) {
    final RoomController controller = widget.controller;
    if (!controller.isHost ||
        _seatLost ||
        _isEndHeld ||
        room.state != RoomState.playing ||
        !_playsRuleset11(room.rules.ruleset) ||
        seat == controller.seat) {
      return false;
    }
    return _seatsInPlayOf(room).contains(seat);
  }

  /// The seats the host may tap to remove right now.
  Set<int> _kickSeatsOf(RoomSnapshot room) {
    return <int>{
      for (final SeatState s in room.seats)
        if (_kickEligible(room, s.seat)) s.seat,
    };
  }

  /// Whether [seat] is connected in [room]; a computer seat counts as present.
  bool _seatPresentIn(RoomSnapshot room, int seat) {
    for (final SeatState s in room.seats) {
      if (s.seat == seat) {
        return s.bot != null || s.connected;
      }
    }
    return false;
  }

  /// C-656 S6: the host tapped a seat it may remove. A small sheet in the
  /// board's own colours asks once; Remove sends `kick`, Wait only closes it.
  void _onAwayTap(int seat) {
    final RoomSnapshot? room = widget.controller.room;
    if (!mounted || room == null || _kickSheetRoute != null) {
      return;
    }
    if (!_kickEligible(room, seat)) {
      return;
    }
    final String name = _seatNameFor(seat) ?? '';
    FeedbackScope.of(context).play(FeedbackCue.tap);
    _kickSheetSeat = seat;
    showKickSheet(
      context,
      seat: seat,
      name: name,
      computer: _isComputerSeat(room, seat),
      seatPresent: _seatPresentIn(room, seat),
      onRoute: (Route<bool> route) => _kickSheetRoute = route,
    ).then((bool? remove) {
      _kickSheetRoute = null;
      _kickSheetSeat = null;
      if (remove == true && mounted) {
        unawaited(_removeSeat(seat, name));
      }
    });
  }

  Future<void> _removeSeat(int seat, String name) async {
    final String? code = await widget.controller.kick(seat);
    if (!mounted || code == null) {
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    _showRulesetNotice(
      _RulesetNotice(
        // An older server still refuses a seat whose phone is up; the
        // server of section 33 item 8 never sends this code.
        code == 'NOT_ABSENT'
            ? _RulesetNoticeKind.kickBack
            : _RulesetNoticeKind.kickFailed,
        name: name,
      ),
    );
  }

  /// A frame that reconnects the seat the remove sheet is about, or takes it
  /// out of the game another way, closes the sheet under the host's finger.
  void _syncKickSheet() {
    final int? seat = _kickSheetSeat;
    if (seat == null) {
      return;
    }
    final RoomSnapshot? room = widget.controller.room;
    if (room == null || !_kickEligible(room, seat)) {
      _closeSheetRoute(_kickSheetRoute);
    }
  }

  /// C-293 rule 3: plays `your_turn` once at mount if the last `turn` frame
  /// in `gameTranscript` at mount named my seat and the room still shows my
  /// turn awaiting a roll. Guarded to run once.
  void _checkMountTurnCue() {
    if (_checkedMountTurnCue) {
      return;
    }
    _checkedMountTurnCue = true;
    final Frame? mountTurn = _mountTurnFrame;
    if (mountTurn == null) {
      return;
    }
    final int? mySeat = widget.controller.seat;
    if (mySeat == null || _intAt(mountTurn.data, 'seat') != mySeat) {
      return;
    }
    final TurnState? turn = widget.controller.room?.turn;
    if (turn == null ||
        turn.seat != mySeat ||
        turn.phase != TurnPhase.awaitRoll) {
      return;
    }
    // C-657 G4: a mount inside a grace plays it when the gate opens.
    if (_gateSeat == turn.seat) {
      _gateCuePending = true;
      return;
    }
    _yourTurnPlayedK = turn.k;
    _playCue(FeedbackScope.of(context), FeedbackCue.yourTurn);
  }

  // == C-657 (PROTOCOL 29 rule 5): the turn gate ==

  /// The rulesets that play the 2026-11 table: the turn gate, the retire on
  /// leave, the host's remove. `2026-12` plays everything `2026-11` does
  /// (PROTOCOL 30 rule 1).
  static bool _playsRuleset11(String? ruleset) =>
      ruleset == '2026-11' || ruleset == '2026-12';

  /// PROTOCOL 30: the shared release is on in this room.
  static bool _isSharedRuleset(String? ruleset) => ruleset == '2026-12';

  /// Sam's half second (PROTOCOL 29 rule 2): the beat after the last move has
  /// landed. Reduced motion shortens the board's steps, never this.
  static const Duration _gateHalfSecond = Duration(milliseconds: 500);

  /// True while the gate is held for [turn]'s seat: that seat's turn has been
  /// told and has not begun.
  bool _gateShutFor(TurnState? turn) {
    final int? gate = _gateSeat;
    return gate != null && turn != null && turn.seat == gate;
  }

  /// C-660 M4: true while the new seat's turn has not begun for this screen:
  /// the gate is shut for it, or the controller already shows a turn that
  /// passed to another seat whose `turn` frame (or snapshot) this screen has
  /// not weighed yet. The controller notifies before the frame reaches
  /// [_onFrame], so a listener that acts on the turn (the auto-move hold)
  /// would otherwise start for a turn the gate is about to hold.
  bool _turnNotBegun(RoomSnapshot? room) {
    final TurnState? turn = room?.turn;
    if (room == null || turn == null) {
      return false;
    }
    if (_gateShutFor(turn)) {
      return true;
    }
    final int? last = _lastTurnSeat;
    return last != null &&
        last != turn.seat &&
        room.state == RoomState.playing &&
        _playsRuleset11(room.rules.ruleset) &&
        !widget.controller.hasDesynced;
  }

  /// Weighs the auto-move hold again after this screen has decided whether
  /// the frame it just read shut the gate.
  void _resyncAutoMove() {
    if (mounted && !_screenDisposed) {
      setState(_syncAutoMove);
    }
  }

  /// G1: a `turn` frame names another seat than the last turn did, in a
  /// 2026-11 room. Anything else (a same-seat turn, the first turn after
  /// `game_started`, any 2026-10 frame) leaves today's behaviour as it was.
  /// Returns [cues] without `your_turn` when the gate shut: G4 plays it at
  /// the opening.
  List<FeedbackCue> _gateTurnFrame(Frame frame, List<FeedbackCue> cues) {
    final int? seat = _intAt(frame.data, 'seat');
    final int? previous = _lastTurnSeat;
    // Only a frame the reducer accepted names the seat the next pass is
    // measured from; a seatless one leaves what was known.
    if (seat != null) {
      _lastTurnSeat = seat;
    }
    _closeGate();
    final RoomSnapshot? room = widget.controller.room;
    if (seat == null ||
        previous == null ||
        seat == previous ||
        room == null ||
        room.state != RoomState.playing ||
        !_playsRuleset11(room.rules.ruleset) ||
        widget.controller.hasDesynced) {
      _resyncAutoMove();
      return cues;
    }
    _shutGate(
      seat: seat,
      graceMs: _intAt(frame.data, 'grace_ms'),
      graceOnly: false,
      cue: cues.contains(FeedbackCue.yourTurn),
      previousSeat: previous,
    );
    return cues
        .where((FeedbackCue cue) => cue != FeedbackCue.yourTurn)
        .toList();
  }

  /// G6: a snapshot whose turn carries `grace_ms` shuts the gate for exactly
  /// that long. Returns true when it did, so [_rebaseFromSnapshot] leaves the
  /// `your_turn` to the opening. A snapshot with no grace ends any gate: it
  /// replaces what the gate was waiting for.
  bool _gateSnapshot(RoomSnapshot room) {
    final TurnState? turn = room.turn;
    _lastTurnSeat = turn?.seat;
    final int? grace = turn?.graceMs;
    if (turn == null ||
        room.state != RoomState.playing ||
        !_playsRuleset11(room.rules.ruleset) ||
        grace == null ||
        grace <= 0) {
      _closeGate();
      return false;
    }
    if (_gateSeat == null &&
        turn.seat == _gateOpenedSeat &&
        turn.k == _gateOpenedK) {
      return false;
    }
    _shutGate(
      seat: turn.seat,
      graceMs: grace,
      graceOnly: true,
      cue:
          turn.seat == widget.controller.seat &&
          turn.phase == TurnPhase.awaitRoll &&
          _yourTurnPlayedK != turn.k,
    );
    return true;
  }

  /// G6 at mount: the room this screen opens onto is inside a grace.
  bool _shutMountGate(RoomSnapshot? room) {
    final TurnState? turn = room?.turn;
    final int? grace = turn?.graceMs;
    if (room == null ||
        turn == null ||
        room.state != RoomState.playing ||
        !_playsRuleset11(room.rules.ruleset) ||
        grace == null ||
        grace <= 0) {
      return false;
    }
    _shutGate(
      seat: turn.seat,
      graceMs: grace,
      graceOnly: true,
      cue: false,
      initial: true,
    );
    return true;
  }

  void _shutGate({
    required int seat,
    required int? graceMs,
    required bool graceOnly,
    required bool cue,
    bool initial = false,
    int? previousSeat,
  }) {
    _cancelGateTimers();
    _gateSeat = seat;
    _gatePreviousSeat = previousSeat;
    _gateGraceOnly = graceOnly;
    _gateCuePending = cue;
    // (b): never later than `grace_ms` after the frame.
    if (graceMs != null && graceMs > 0) {
      _gateGraceTimer = Timer(Duration(milliseconds: graceMs), _openGate);
    } else if (!graceOnly) {
      _armGateCeiling();
    }
    if (initial) {
      return;
    }
    // The ring is drawn full and still: the segment counts from the opening.
    _countdownSeat = null;
    _syncCountdown();
    if (mounted) {
      // C-660 M4: a hold the controller's notification armed ahead of this
      // frame goes with the shut gate.
      setState(_syncAutoMove);
    }
    _gateCheck();
  }

  /// The gate opens: G4's three things happen now and once. The die pulse
  /// and the opponent's die follow the gate on the next build, `your_turn`
  /// plays here, the countdown starts here from the segment's full budget.
  void _openGate() => _releaseGate(play: true);

  /// The gate ends without a turn beginning (a snapshot or a new game
  /// replaced the turn, the link dropped): nothing is played for it.
  void _closeGate() => _releaseGate(play: false);

  void _releaseGate({required bool play}) {
    final int? seat = _gateSeat;
    if (seat == null) {
      return;
    }
    final bool cue = play && _gateCuePending;
    _cancelGateTimers();
    _gateSeat = null;
    _gatePreviousSeat = null;
    _gateGraceOnly = false;
    _gateCuePending = false;
    if (!mounted || _screenDisposed) {
      return;
    }
    setState(() {
      _countdownSeat = null;
      _syncCountdown();
      // C-660 M4, M5: the new seat's hold starts at the opening.
      if (play) {
        _syncAutoMove();
      }
    });
    if (!play) {
      return;
    }
    final TurnState? turn = widget.controller.room?.turn;
    if (turn != null && turn.seat == seat) {
      _gateOpenedSeat = seat;
      _gateOpenedK = turn.k;
    }
    if (turn != null &&
        turn.seat == seat &&
        seat == widget.controller.seat &&
        turn.phase == TurnPhase.awaitRoll) {
      _yourTurnPlayedK = turn.k;
    }
    if (cue && seat == widget.controller.seat) {
      _playCue(FeedbackScope.of(context), FeedbackCue.yourTurn);
    }
    if (turn != null && turn.seat == seat && seat == widget.controller.seat) {
      _showBankedNotice(turn);
    }
    // C-660 M5: "You're next" is spoken when the turn begins, not when it
    // was told.
    final RoomSnapshot? room = widget.controller.room;
    if (room != null) {
      _announceYouAreNext(room);
    }
  }

  /// The gate's own timers only. A capture flight in the air is the board's
  /// and outlives any gate (G3a): it is cancelled in dispose, on a travel
  /// reset and on a game or link reset, nowhere else.
  void _cancelGateTimers() {
    _gateGraceTimer?.cancel();
    _gateGraceTimer = null;
    _gateSettleTimer?.cancel();
    _gateSettleTimer = null;
    _gateCeilingTimer?.cancel();
    _gateCeilingTimer = null;
  }

  void _cancelFlights() {
    for (final Timer timer in _flightTimers) {
      timer.cancel();
    }
    _flightTimers.clear();
  }

  /// (a): nothing the previous move or dead end put on the board is still
  /// playing. The no-move holds are the ones this screen arms for any seat's
  /// dead end; the throw of a watched dead end counts through its pending
  /// hold.
  bool get _gateSettled =>
      _travelCount == 0 &&
      _flightTimers.isEmpty &&
      !(_noMoveTimer?.isActive ?? false) &&
      !(_trayDeadTimer?.isActive ?? false) &&
      !(_watchDeadTimer?.isActive ?? false) &&
      _pendingWatchSeat == null;

  /// Called wherever one of the things [_gateSettled] reads may have ended.
  /// Starts the half second once everything has; the timer looks again when
  /// it fires, so a hold armed in the meantime keeps the gate shut.
  void _gateCheck() {
    if (_gateSeat == null ||
        _gateGraceOnly ||
        _screenDisposed ||
        (_gateSettleTimer?.isActive ?? false) ||
        !_gateSettled) {
      return;
    }
    _gateSettleTimer = Timer(_gateHalfSecond, _onGateSettled);
  }

  void _onGateSettled() {
    _gateSettleTimer = null;
    if (_gateSeat == null || !_gateSettled) {
      return;
    }
    _openGate();
  }

  /// With no `grace_ms` on the frame (a) is the only way in, so a landing
  /// the board never reports (the case C-408 D8 bounds for the auto-move
  /// hold) must not keep a seat out of its turn for good. The bound is that
  /// one's worst case per leg, plus the no-move hold, the landing-cue
  /// fallback and the half second.
  void _armGateCeiling() {
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final Duration step = reduced
        ? kTokenStepDurationReduced
        : kTokenStepDuration;
    final Duration flight = reduced
        ? kCaptureFlightDurationReduced
        : kCaptureFlightDuration;
    final Duration perLeg = step * 6 + flight;
    _gateCeilingTimer = Timer(
      perLeg * _travelCount +
          _noMoveHold +
          kLandingCueFallback +
          _gateHalfSecond,
      _openGate,
    );
  }

  /// The board reports the last step of a move landing, then plays the
  /// captured token's flight home. That flight is waited for here, for its
  /// own duration, from the landing.
  void _noteCaptureLanded(int seat, int token) {
    final String key = _travelKey(seat, token);
    final int legs = _captureLegs[key] ?? 0;
    if (legs <= 0) {
      return;
    }
    if (legs == 1) {
      _captureLegs.remove(key);
    } else {
      _captureLegs[key] = legs - 1;
    }
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    late final Timer timer;
    timer = Timer(
      reduced ? kCaptureFlightDurationReduced : kCaptureFlightDuration,
      () {
        _flightTimers.remove(timer);
        _gateCheck();
      },
    );
    _flightTimers.add(timer);
  }

  static bool _hasRolledFrame(List<Frame> transcript) {
    for (final Frame frame in transcript) {
      if (frame.type == 'rolled') {
        return true;
      }
    }
    return false;
  }

  static Frame? _lastTurnFrame(List<Frame> transcript) {
    for (int i = transcript.length - 1; i >= 0; i--) {
      if (transcript[i].type == 'turn') {
        return transcript[i];
      }
    }
    return null;
  }

  void _holdLandingCues(
    int seat,
    int token,
    List<FeedbackCue> cues, {
    int? victimSeat,
  }) {
    final _PendingLandingCues entry = _PendingLandingCues(
      seat: seat,
      token: token,
      cues: cues,
      victimSeat: victimSeat,
    );
    entry.fallbackTimer = Timer(kLandingCueFallback, () {
      _onLandingCueFallback(entry);
    });
    _pendingLandingCues.add(entry);
  }

  void _onLandingCueFallback(_PendingLandingCues entry) {
    if (!_pendingLandingCues.remove(entry)) {
      return;
    }
    entry.fallbackTimer?.cancel();
    entry.fallbackTimer = null;
    _playCues(entry.cues, moverSeat: entry.seat, victimSeat: entry.victimSeat);
  }

  void _onBoardMoveLanded(int seat, int token) {
    final own = _ownWalkLanding;
    if (own != null &&
        own.token == token &&
        seat == widget.controller.seat &&
        !own.landed) {
      _ownWalkLanding = (token: own.token, to: own.to, landed: true);
    }
    _markLegLanded(seat, token);
    _maybeStartAutoMoveAfterWalk(seat, token);
    if (_travelCount > 0) {
      _travelCount--;
    }
    _noteCaptureLanded(seat, token);
    final int index = _pendingLandingCues.indexWhere(
      (entry) => entry.seat == seat && entry.token == token,
    );
    if (index != -1) {
      final _PendingLandingCues entry = _pendingLandingCues.removeAt(index);
      entry.fallbackTimer?.cancel();
      entry.fallbackTimer = null;
      _playCues(
        entry.cues,
        moverSeat: entry.seat,
        victimSeat: entry.victimSeat,
      );
    }
    // C-468 D5: the same landing that releases the cues starts the gloat.
    _releaseGloatForLanding(seat, token);
    if (_isEndHeld && _travelCount == 0 && _endHoldDwellTimer == null) {
      _endHoldDwellTimer = Timer(kEndCardDwell, _releaseEndHold);
    }
    _onSafeCueLanded(seat, token);
    _gateCheck();
  }

  void _onBoardTravelReset() {
    _ownWalkLanding = null;
    _travelCount = 0;
    _safeCueLandingsToIgnore = 0;
    // C-657: a snap draws every token at truth at once, so no flight is
    // left to wait for.
    _captureLegs.clear();
    _cancelFlights();
    _gateCheck();
    // C-468 D5: a snap is one of the three releases. The board calls this
    // from its own update, so the face is applied on the next frame.
    _flushPendingGloats();
    // C-408 D7: a snap draws every token at truth at once (C-252 rule 2),
    // so every leg this screen was still waiting on has, in effect,
    // landed. Drop the bookkeeping and let a hold still waiting on one of
    // them start now.
    _travellingLegs.clear();
    if (_autoMoveAwaitingWalk) {
      _startAutoMoveTimer();
    }
    if (_isEndHeld) {
      _dropPendingSafeCue();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isEndHeld) {
          return;
        }
        _releaseEndHold();
      });
    } else {
      _flushPendingLandingCues();
      _revealPendingSafeCueAfterFrame();
    }
  }

  void _releaseEndHold() {
    if (!_isEndHeld) {
      return;
    }
    _isEndHeld = false;
    _endHoldDwellTimer?.cancel();
    _endHoldDwellTimer = null;
    _endHoldLimitTimer?.cancel();
    _endHoldLimitTimer = null;
    // C-468 D5: the end card replaces the playing board.
    _removeGloat();
    _flushPendingLandingCues();
    final List<FeedbackCue> cues = List<FeedbackCue>.from(_heldGameOverCues);
    _heldGameOverCues.clear();
    _playCues(cues);
    if (mounted) {
      setState(() {});
    }
    _syncEndCardAnnouncements();
    _maybeFetchGameLog();
  }

  void _flushPendingLandingCues() {
    if (_pendingLandingCues.isEmpty) {
      return;
    }
    final List<_PendingLandingCues> entries = List<_PendingLandingCues>.from(
      _pendingLandingCues,
    );
    _pendingLandingCues.clear();
    for (final _PendingLandingCues entry in entries) {
      entry.fallbackTimer?.cancel();
      entry.fallbackTimer = null;
      _playCues(
        entry.cues,
        moverSeat: entry.seat,
        victimSeat: entry.victimSeat,
      );
    }
  }

  void _dropPendingLandingCues() {
    for (final _PendingLandingCues entry in _pendingLandingCues) {
      entry.fallbackTimer?.cancel();
      entry.fallbackTimer = null;
    }
    _pendingLandingCues.clear();
  }

  /// C-468 D4. A `rolled` for my seat whose cues, after the queue filter,
  /// hold neither `canMove` nor `noMove`. The 6 that still owes a roll and
  /// has nothing to move is the case that used to land in silence.
  void _maybePlayOwnDieLand(Frame frame, List<FeedbackCue> cues) {
    if (frame.type != 'rolled' || widget.controller.hasDesynced) {
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    final int? mySeat = widget.controller.seat;
    if (seat == null || mySeat == null || seat != mySeat) {
      return;
    }
    if (cues.contains(FeedbackCue.canMove) ||
        cues.contains(FeedbackCue.noMove)) {
      return;
    }
    _playCue(FeedbackScope.of(context), FeedbackCue.dieLand);
  }

  /// X-A11Y-1: my own die landed on a six on a live roll (neither a dead
  /// no-move roll nor a voided third six). Plays on my device only.
  void _maybePlayOwnSix(
    Frame frame,
    List<FeedbackCue> cues, {
    required bool thirdSix,
  }) {
    if (frame.type != 'rolled' || widget.controller.hasDesynced || thirdSix) {
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    final int? mySeat = widget.controller.seat;
    if (seat == null || mySeat == null || seat != mySeat) {
      return;
    }
    if (_intAt(frame.data, 'value') != 6) {
      return;
    }
    if (cues.contains(FeedbackCue.noMove)) {
      return;
    }
    _playCue(FeedbackScope.of(context), FeedbackCue.six);
  }

  /// C-468 D4. One sound per throw. A hurried throw still lands once.
  void _playDieLandOnce(_QueuedThrow thrown) {
    if (thrown.dieLandPlayed || !mounted || _screenDisposed) {
      return;
    }
    thrown.dieLandPlayed = true;
    _playCue(FeedbackScope.of(context), FeedbackCue.dieLand);
  }

  /// C-468 D5. A live `moved` whose `captured` list is non-empty. Empty,
  /// missing, a snapshot and a frame ignored by a resync do not start one.
  void _considerGloat(Frame frame) {
    if (widget.controller.hasDesynced) {
      return;
    }
    final Object? captured = frame.data['captured'];
    if (captured is! List || captured.isEmpty) {
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    final int? token = _intAt(frame.data, 'token');
    if (seat == null || token == null || seat < 0 || seat > 3) {
      return;
    }
    final List<int> capturedSeats = <int>[];
    for (final Object? entry in captured) {
      if (entry is Map) {
        final Object? entrySeat = entry['seat'];
        if (entrySeat is int) {
          capturedSeats.add(entrySeat);
        }
      }
    }
    _holdGloat(
      seat,
      token,
      capturedSeats,
      stickerSeed: captureStickerSeed(
        seat: seat,
        token: token,
        from: _intAt(frame.data, 'from'),
        to: _intAt(frame.data, 'to'),
        capturedSeats: capturedSeats,
      ),
    );
  }

  void _holdGloat(
    int seat,
    int token,
    List<int> capturedSeats, {
    required int stickerSeed,
  }) {
    final _PendingGloat pending = _PendingGloat(
      seat: seat,
      token: token,
      capturedSeats: capturedSeats,
      stickerSeed: stickerSeed,
    );
    pending.fallbackTimer = Timer(kLandingCueFallback, () {
      if (!_pendingGloats.remove(pending)) {
        return;
      }
      pending.fallbackTimer = null;
      _beginGloat(pending);
    });
    _pendingGloats.add(pending);
  }

  void _releaseGloatForLanding(int seat, int token) {
    final int index = _pendingGloats.indexWhere(
      (entry) => entry.seat == seat && entry.token == token,
    );
    if (index == -1) {
      return;
    }
    final _PendingGloat pending = _pendingGloats.removeAt(index);
    pending.fallbackTimer?.cancel();
    pending.fallbackTimer = null;
    _beginGloat(pending);
  }

  void _flushPendingGloats() {
    if (_pendingGloats.isEmpty) {
      return;
    }
    final List<_PendingGloat> entries = List<_PendingGloat>.of(_pendingGloats);
    _pendingGloats.clear();
    for (final _PendingGloat entry in entries) {
      entry.fallbackTimer?.cancel();
      entry.fallbackTimer = null;
      _beginGloat(entry);
    }
  }

  void _dropPendingGloats() {
    for (final _PendingGloat entry in _pendingGloats) {
      entry.fallbackTimer?.cancel();
      entry.fallbackTimer = null;
    }
    _pendingGloats.clear();
  }

  /// Starts the face and, when this screen's seat was captured, the sound
  /// 250 ms later. A gloat already up is replaced, and its sound goes with
  /// it if the 250 ms had not elapsed. C-468 D5.
  void _beginGloat(_PendingGloat pending) {
    _gloatSoundTimer?.cancel();
    _gloatSoundTimer = null;
    _gloatLifeTimer?.cancel();
    _gloatLifeTimer = null;
    _gloatExitTimer?.cancel();
    _gloatExitTimer = null;
    _gloatExiting = false;
    _gloatSerial++;
    final int serial = _gloatSerial;
    final int seat = pending.seat;
    _gloat = BoardGloat(
      seat: seat,
      serial: serial,
      captured: pending.capturedSeats,
      stickerSeed: pending.stickerSeed,
    );
    _scheduleGloatRebuild();
    final int? mySeat = widget.controller.seat;
    if (mySeat != null &&
        mySeat != seat &&
        pending.capturedSeats.contains(mySeat)) {
      _gloatSoundTimer = Timer(kCaptureGloatSoundDelay, () {
        _gloatSoundTimer = null;
        if (!mounted || _screenDisposed || _gloat?.serial != serial) {
          return;
        }
        _playCue(FeedbackScope.of(context), FeedbackCue.gloat);
      });
    }
    _gloatExitTimer = Timer(kCaptureGloatLife - kCaptureGloatExit, () {
      _gloatExitTimer = null;
      if (_gloat?.serial == serial) {
        _gloatExiting = true;
      }
    });
    _gloatLifeTimer = Timer(kCaptureGloatLife, () {
      _gloatLifeTimer = null;
      if (_gloat?.serial != serial) {
        return;
      }
      _gloat = null;
      _scheduleGloatRebuild();
    });
  }

  /// C-579 D1 to D3. A `rolled` the controller applied, for the seat whose
  /// face is up, starts the face's own exit now instead of at 1350 ms. The
  /// frame counts when the live turn already carries it (seat, `k` and
  /// value), the same read [_trackRollQueue] makes. A face already leaving
  /// keeps its schedule. The sound timer and the pending queue are not
  /// touched.
  void _yieldGloatToRoll(Frame frame) {
    final BoardGloat? up = _gloat;
    if (up == null || _gloatLifeTimer == null || _gloatExiting) {
      return;
    }
    final TurnState? liveTurn = widget.controller.room?.turn;
    final int? seat = _intAt(frame.data, 'seat');
    if (widget.controller.hasDesynced ||
        seat == null ||
        seat != up.seat ||
        liveTurn == null ||
        liveTurn.seat != seat ||
        liveTurn.k != _intAt(frame.data, 'k') ||
        liveTurn.value != _intAt(frame.data, 'value')) {
      return;
    }
    _gloatExiting = true;
    _gloatExitTimer?.cancel();
    _gloatExitTimer = null;
    _gloatLifeTimer?.cancel();
    final int serial = up.serial;
    _gloat = up.yielded();
    _gloatLifeTimer = Timer(kCaptureGloatExit, () {
      _gloatLifeTimer = null;
      if (_gloat?.serial != serial) {
        return;
      }
      _gloat = null;
      _scheduleGloatRebuild();
    });
    _scheduleGloatRebuild();
  }

  /// The board reports a snap from inside its own update, so a setState
  /// here has to wait until that frame is done. Same pattern as the
  /// auto-move banner. C-468 D5.
  void _scheduleGloatRebuild() {
    if (!mounted || _screenDisposed) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_screenDisposed) {
          setState(() {});
        }
      });
      return;
    }
    setState(() {});
  }

  /// Game over, resync, a new game, dispose. Cancels the sound when the
  /// 250 ms has not elapsed. [pending] false leaves a gloat that is still
  /// waiting for its landing. C-468 D5.
  void _removeGloat({bool pending = true}) {
    _gloatSoundTimer?.cancel();
    _gloatSoundTimer = null;
    _gloatLifeTimer?.cancel();
    _gloatLifeTimer = null;
    _gloatExitTimer?.cancel();
    _gloatExitTimer = null;
    _gloatExiting = false;
    if (pending) {
      _dropPendingGloats();
    }
    if (_gloat == null) {
      return;
    }
    _gloat = null;
    _scheduleGloatRebuild();
  }

  /// C-478 D5.4 and C-500 D1 to D3. An `emote` push shows a line when the
  /// room is PLAYING, FINISHED or a rematch LOBBY, the seat is known, the id
  /// is one of the twelve and the player has not hidden the others (mine are
  /// never hidden). Anything else shows nothing and says nothing. A line that
  /// is shown replaces the one up, from any seat, and starts its life over; a
  /// line that is not shown never removes the one up. C-596 D1: a line up for
  /// less than [kChatMinDwell] is not replaced; the newcomer waits its turn.
  void _onEmoteFrame(Frame frame) {
    final RoomSnapshot? room = widget.controller.room;
    final int? seat = _intAt(frame.data, 'seat');
    final String? id = _stringAt(frame.data, 'emote');
    if (room == null || seat == null || id == null) {
      return;
    }
    final bool afterGame =
        room.state == RoomState.finished ||
        (room.state == RoomState.lobby && room.rematch != null);
    if (room.state != RoomState.playing && !afterGame) {
      return;
    }
    // A seat that left after the game still says good game: the end card and
    // the held end also know the seats of the game they are showing.
    final bool known =
        room.seats.any((SeatState s) => s.seat == seat) ||
        (afterGame &&
            (widget.controller.lastFinished?.seats.any(
                  (SeatState s) => s.seat == seat,
                ) ??
                false));
    // X305: a custom line shows when its push carried the words.
    final bool line =
        kQuickChatIds.contains(id) ||
        (isCustomQuickId(id) && widget.controller.quickCustom(id) != null);
    if (!known || !line) {
      return;
    }
    if (_chatMuted.value && seat != widget.controller.seat) {
      return;
    }
    // Order 752 item 6: "Hide" hides the seat's quick messages too.
    if (seat != widget.controller.seat && _typed.isHidden(seat)) {
      return;
    }
    if (_chat != null && _chatDwellOpen) {
      // C-596 D2: one waiting line per seat, the newer at the back.
      _chatWaiting.removeWhere((_WaitingChat w) => w.seat == seat);
      _chatWaiting.add(_WaitingChat(id: id, seat: seat));
      return;
    }
    _showChat(id, seat, room);
  }

  /// X249, docs/PROTOCOL.md section 42 rule 9. A `say` push shows the line as
  /// received, under the same conditions and through the same queue as a quick
  /// message. The last line per other seat is kept in memory for Report. A
  /// line from a hidden seat is dropped on arrival, and so is any other
  /// seat's line while the others are hidden.
  void _onSayFrame(Frame frame) {
    final RoomSnapshot? room = widget.controller.room;
    final int? seat = _intAt(frame.data, 'seat');
    final String? text = _stringAt(frame.data, 'text');
    if (room == null || seat == null || text == null || text.isEmpty) {
      return;
    }
    // Order 752 item 1: a typed line is drawn only while its controls (hide,
    // report, the chat button) exist: the chat button's own condition.
    if (!_showsChatButton(widget.controller, room)) {
      return;
    }
    if (!_chatSeatKnown(seat)) {
      return;
    }
    final bool mine = seat == widget.controller.seat;
    if (!mine) {
      _typed.noteLine(seat, text, clock.now());
      if (_typed.isHidden(seat) || _chatMuted.value) {
        return;
      }
    }
    if (_chat != null && _chatDwellOpen) {
      _chatWaiting.removeWhere((_WaitingChat w) => w.seat == seat);
      _chatWaiting.add(_WaitingChat(id: '', seat: seat, text: text));
      return;
    }
    _showChat('', seat, room, text: text);
  }

  /// Order 752 item 1. The room left play, or the link or the seat went: a
  /// typed line that is up or waiting goes at once. Quick messages stay.
  void _dropTypedLinesWithoutControls() {
    if (_showsChatButton(widget.controller, widget.controller.room)) {
      return;
    }
    _chatWaiting.removeWhere((_WaitingChat w) => w.text != null);
    final _ChatEntry? up = _chat;
    if (up != null && up.text != null) {
      up.timer.cancel();
      _chat = null;
      _chatDwell?.cancel();
      _chatDwell = null;
      _chatDwellOpen = false;
      _handOverChat();
      _scheduleGloatRebuild();
    }
  }

  /// Order 752 item 7. Hide follows the person: when a seat empties or a
  /// different name sits in it, its hide flag goes.
  void _forgetChangedOccupants() {
    final RoomSnapshot? room = widget.controller.room;
    if (room == null) {
      return;
    }
    final Map<int, String> now = <int, String>{
      for (final SeatState s in room.seats) s.seat: s.name,
    };
    for (final MapEntry<int, String> before in _seatOccupants.entries) {
      if (now[before.key] != before.value) {
        _typed.forgetSeat(before.key);
      }
    }
    _seatOccupants
      ..clear()
      ..addAll(now);
  }

  /// A seat was hidden: its line that is up or waiting goes.
  void _onTypedChanged() {
    final Set<int> hidden = _typed.hiddenSeats;
    if (hidden.isNotEmpty) {
      _chatWaiting.removeWhere((_WaitingChat w) => hidden.contains(w.seat));
      final _ChatEntry? up = _chat;
      if (up != null && hidden.contains(up.seat)) {
        up.timer.cancel();
        _chat = null;
        _chatDwell?.cancel();
        _chatDwell = null;
        _chatDwellOpen = false;
        _handOverChat();
      }
    }
    if (_syncVoice()) {
      setState(() {});
    }
    _scheduleGloatRebuild();
  }

  // == Voice consent (X250, order 766) ===================================
  //
  // No audio. The per-player mute on each human opponent's seat hides that
  // player's typed lines through [_typed] and, when the server has sent a
  // `voice_state` for this room, also sends `voice_mute`. The listener's
  // ask sheet comes from the server's `voice_ask` and waits while it is my
  // turn. Without a `voice_state` none of the voice parts is drawn.

  /// The ask on screen now, by speaker seat.
  int? _voiceAskSeat;

  /// Asks whose cue already played, so a sheet held back by my turn and
  /// shown again does not chime twice.
  final Set<int> _voiceAskCued = <int>{};

  /// The last `voice_state` the speaker's cues were weighed against.
  VoiceState? _voiceSeenState;

  /// Seats reported for their voice from this screen.
  final Set<int> _voiceReported = <int>{};

  /// True while it is my own turn in a game being played: the ask waits.
  bool get _voiceMyTurnNow {
    final RoomSnapshot? room = widget.controller.room;
    final int? me = widget.controller.seat;
    return room != null &&
        me != null &&
        room.state == RoomState.playing &&
        room.turn?.seat == me;
  }

  /// The other human seats of [room], in seat order: never mine, never a
  /// computer seat.
  List<int> _voiceHumanOpponents(RoomSnapshot room) {
    final int? me = widget.controller.seat;
    return <int>[
      for (final SeatState s in room.seats)
        if (s.seat != me && s.bot == null) s.seat,
    ]..sort();
  }

  /// Brings [_voiceAskSeat] in line with the controller and plays the
  /// speaker's cues. Returns true when what is drawn changed.
  bool _syncVoice() {
    final RoomController controller = widget.controller;
    final VoiceState? state = controller.voiceState;
    final int? me = controller.seat;
    final VoiceState? seen = _voiceSeenState;
    _voiceSeenState = state;
    if (state != null && me != null && seen != null) {
      final FeedbackService feedback = FeedbackScope.of(context);
      for (final (int from, int to) in state.pairs.keys) {
        if (from != me) {
          continue;
        }
        final VoicePairState now = state.pair(me, to);
        if (now == seen.pair(me, to)) {
          continue;
        }
        if (now == VoicePairState.accepted) {
          feedback.play(FeedbackCue.voiceAccepted);
        } else if (now == VoicePairState.declined) {
          feedback.play(FeedbackCue.voiceDeclined);
        }
      }
    }
    int? next;
    if (state != null && me != null && !_voiceMyTurnNow) {
      for (final int from in controller.pendingVoiceAsks) {
        if (!_typed.isHidden(from) && _typedSeatName(from) != null) {
          next = from;
          break;
        }
      }
    }
    if (next == _voiceAskSeat) {
      return false;
    }
    _voiceAskSeat = next;
    if (next != null && _voiceAskCued.add(next)) {
      FeedbackScope.of(context).play(FeedbackCue.voiceAsk);
    }
    return true;
  }

  void _voiceRefresh() {
    if (!mounted) {
      return;
    }
    if (_syncVoice()) {
      setState(() {});
    }
  }

  /// The seat's mute button. Hides or shows that player's typed lines, and
  /// tells the server when this room has voice.
  void _toggleSeatMute(int seat) {
    final bool hide = !_typed.isHidden(seat);
    _typed.setHidden(seat, hide);
    if (hide) {
      _voiceSession?.closeFrom(seat);
    }
    if (widget.controller.voiceState != null) {
      unawaited(widget.controller.sendVoiceMute(seat, on: hide));
    }
    setState(() {});
  }

  void _onVoiceAllow(int seat) {
    unawaited(widget.controller.sendVoiceAnswer(seat, accept: true));
    _voiceRefresh();
  }

  void _onVoiceNotNow(int seat) {
    _voiceNotNowPulse[seat] = (_voiceNotNowPulse[seat] ?? 0) + 1;
    unawaited(widget.controller.sendVoiceAnswer(seat, accept: false));
    _voiceRefresh();
  }

  void _onVoiceAskMute(int seat) {
    if (!_typed.isHidden(seat)) {
      _typed.setHidden(seat, true);
    }
    _voiceSession?.closeFrom(seat);
    unawaited(widget.controller.sendVoiceMute(seat, on: true));
    _voiceRefresh();
  }

  void _onVoiceReport(int seat) {
    if (_voiceReported.add(seat)) {
      unawaited(widget.controller.sendVoiceReport(seat));
    }
  }

  /// The one voice icon for every human opponent seated in [room], keyed by
  /// seat: muted, then "Not now", then asking, else listening. Empty for a
  /// spectator. Without a `voice_state` it is the mute alone, which hides
  /// their typed lines too.
  Map<int, Widget> _voiceSeatControls(RoomSnapshot room) {
    final int? me = widget.controller.seat;
    if (me == null) {
      return const <int, Widget>{};
    }
    final VoiceState? state = widget.controller.voiceState;
    final Map<int, String> names = seatLabelsFor(context, room.seats);
    return <int, Widget>{
      for (final int seat in _voiceHumanOpponents(room))
        if (names[seat] != null)
          seat: _voiceSeatButton(seat, names[seat]!, state, me),
    };
  }

  Widget _voiceSeatButton(int seat, String name, VoiceState? state, int me) {
    final VoicePairState? pair = state?.pair(seat, me);
    final VoiceSeatMode mode = _typed.isHidden(seat)
        ? VoiceSeatMode.muted
        : pair == VoicePairState.declined
        ? VoiceSeatMode.declined
        : pair == VoicePairState.asked && _voiceAskSeat == seat
        ? VoiceSeatMode.asking
        : VoiceSeatMode.listening;
    return VoiceSeatButton(
      seat: seat,
      name: name,
      mode: mode,
      pulse: _voiceNotNowPulse[seat] ?? 0,
      onPressed: switch (mode) {
        VoiceSeatMode.muted ||
        VoiceSeatMode.listening => () => _toggleSeatMute(seat),
        VoiceSeatMode.declined ||
        VoiceSeatMode.asking => () => _onVoiceAllow(seat),
      },
    );
  }

  /// Moves once for each "Not now" said to a seat, so its icon swells once.
  final Map<int, int> _voiceNotNowPulse = <int, int>{};

  /// The listener's sheet, laid over the bottom of the screen. Not modal.
  Widget? _voiceAskLayer() {
    final int? seat = _voiceAskSeat;
    final String? name = seat == null ? null : _typedSeatName(seat);
    if (seat == null || name == null || widget.controller.voiceState == null) {
      return null;
    }
    return Positioned(
      key: const Key('voice-ask-layer'),
      left: 0,
      right: 0,
      bottom: 0,
      child: VoiceAskSheet(
        seat: seat,
        name: name,
        onAllow: () => _onVoiceAllow(seat),
        onNotNow: () => _onVoiceNotNow(seat),
        onMute: () => _onVoiceAskMute(seat),
      ),
    );
  }

  // Order 775: true until the platform says the device has no microphone.
  bool _micPresent = true;

  Future<void> _readMicPresent() async {
    final bool present =
        await (widget.microphonePresent ?? readMicrophonePresent)();
    if (!mounted || present == _micPresent) {
      return;
    }
    setState(() => _micPresent = present);
  }

  /// Whether the mic stands in the header row: when it shows at all and
  /// the body is not the table, which carries it in its corner.
  bool _headerMic(RoomSnapshot? room) =>
      _showsVoiceMic && !(room != null && _showsPlayingBody(room));

  /// The microphone button: hidden unless [GameScreen.voiceClientEnabled]
  /// and the room has a `voice_state`.
  bool get _showsVoiceMic =>
      widget.voiceClientEnabled &&
      _micPresent &&
      widget.controller.voiceState != null &&
      widget.controller.seat != null;

  // == Voice audio (X250, order 767) =====================================
  //
  // The microphone opens only from the player's tap on the mic button. The
  // session matches peer connections to the server's consent; this screen
  // draws the button, the one line beside it, plays the toggle cues and
  // closes everything when the app goes to the background.

  VoiceSession? _voiceSession;

  /// The session, made the first time the mic button is drawn.
  VoiceSession _voice() {
    final VoiceSession? held = _voiceSession;
    if (held != null) {
      return held;
    }
    final VoiceSession made = VoiceSession(
      controller: widget.controller,
      engine: widget.voiceEngine ?? WebRtcVoiceEngine(),
      isMuted: _typed.isHidden,
      onCue: (FeedbackCue cue) {
        if (mounted) {
          FeedbackScope.of(context).play(cue);
        }
      },
    );
    made.addListener(_onVoiceSessionChanged);
    _voiceSession = made;
    // The first line (normally "You are muted") shows on entry, as every
    // later change does.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _onVoiceSessionChanged(),
    );
    return made;
  }

  VoiceMicLine? _voiceLineSpoken;

  /// The line on screen beside the mic: each new line shows for
  /// [kMicLineLife], then the button and its label carry the state alone.
  VoiceMicLine? _micLineUp;
  Timer? _micLineTimer;

  /// The corner controls' top, from the foot of the body: set where the
  /// table lays them out, read by the mic's line layer.
  double _cornerTop = kSpace2 + kCornerColumnHeight;

  void _showMicLine(VoiceMicLine? line) {
    _micLineTimer?.cancel();
    _micLineUp = line;
    if (line == null) {
      return;
    }
    _micLineTimer = Timer(kMicLineLife, () {
      if (mounted) {
        setState(() => _micLineUp = null);
      }
    });
  }

  void _onVoiceSessionChanged() {
    if (!mounted) {
      return;
    }
    final VoiceMicLine? line = _voiceSession?.line;
    if (line != _voiceLineSpoken) {
      _voiceLineSpoken = line;
      _showMicLine(line);
      // The permanent muted line is drawn, not announced every time; a
      // refusal or a lost connection is said once.
      if (line != null &&
          line != VoiceMicLine.muted &&
          line != VoiceMicLine.nobodyYet) {
        _announce(_voiceLineText(AppLocalizations.of(context), line));
      }
    }
    setState(() {});
  }

  String _voiceLineText(AppLocalizations loc, VoiceMicLine line) =>
      switch (line) {
        VoiceMicLine.muted => loc.voiceMutedLine,
        VoiceMicLine.beforePrompt => loc.voicePromptLine,
        VoiceMicLine.denied => loc.voiceMicDenied,
        VoiceMicLine.deniedForever => loc.voiceMicBlocked,
        VoiceMicLine.failed => loc.voiceMicFailed,
        VoiceMicLine.lost => loc.voiceMicLost,
        VoiceMicLine.taken => loc.voiceMicTaken,
        VoiceMicLine.nobodyYet => loc.voiceNobodyYet,
      };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final VoiceSession? session = _voiceSession;
    if (session == null) {
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      unawaited(session.pause());
    } else if (state == AppLifecycleState.resumed) {
      session.resume();
    }
  }

  Widget _voiceMicButton(
    AppLocalizations loc, {
    double diameter = kVoiceTarget,
  }) {
    final VoiceSession session = _voice();
    return VoiceMicButton(
      seat: widget.controller.seat ?? 0,
      on: session.micOn,
      level: session.level,
      refusals: session.refusals,
      diameter: diameter,
      onPressed: () => unawaited(session.toggleMic()),
      onLongPress: _openVoiceRows,
    );
  }

  /// The line beside the mic, over the body, taking no layout space. A tap
  /// opens the speaker's rows (who accepted), as a long press on the mic
  /// does. With the mic in the table's corner it stands just above the
  /// corner controls; with the mic in the header, just under the header.
  Widget? _voiceMicLineLayer(RoomSnapshot? room, bool liveTable) {
    final VoiceSession? session = _voiceSession;
    final VoiceMicLine? line = _micLineUp;
    if (!_showsVoiceMic || session == null || line == null) {
      return null;
    }
    final bool inCorner = room != null && _showsPlayingBody(room);
    if (inCorner && (!liveTable || _cornerPlanShown == null)) {
      // A dimmed table draws no mic, so no line beside it either.
      return null;
    }
    return PositionedDirectional(
      key: const Key('voice-mic-line-layer'),
      top: inCorner ? null : kFeltEdgeThickness + 48,
      // Just over the corner controls.
      bottom: inCorner ? _cornerTop + kSpace1 : null,
      end: kSpace2,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Material(
          color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.94),
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _openVoiceRows,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(top: kSpace1),
              child: VoiceMicLineView(line: line),
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the speaker's rows, which follow every later `voice_state`.
  /// The ask itself (`voice_talk`) goes from the mic tap (order 767).
  void _openVoiceRows() {
    final RoomController controller = widget.controller;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (BuildContext sheetContext) => ListenableBuilder(
          listenable: controller,
          builder: (BuildContext context, Widget? _) {
            final VoiceState? state = controller.voiceState;
            final RoomSnapshot? room = controller.room;
            final int? me = controller.seat;
            if (state == null || room == null || me == null) {
              return const SizedBox(height: kVoiceTarget);
            }
            final Map<int, String> names = seatLabelsFor(context, room.seats);
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  kSpace4,
                  0,
                  kSpace4,
                  kSpace4,
                ),
                child: VoiceSpeakerRows(
                  speaker: me,
                  state: state,
                  listeners: <VoiceListener>[
                    for (final int seat in _voiceHumanOpponents(room))
                      if (names[seat] != null)
                        VoiceListener(seat: seat, name: names[seat]!),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// The line goes up now, replacing the one up, with its own life and its
  /// own minimum dwell. C-596 D1, D2.
  void _showChat(String id, int seat, RoomSnapshot? room, {String? text}) {
    _chatSerial++;
    final int serial = _chatSerial;
    _chat?.timer.cancel();
    _chatDwell?.cancel();
    _chatDwellOpen = true;
    _chatDwell = Timer(kChatMinDwell, _onChatDwellOver);
    if (text == null) {
      final FeedbackService feedback = FeedbackScope.of(context);
      final String? bite =
          pickPhraseSound(id, _random) ??
          customQuickSound(widget.controller.quickCustom(id));
      if (feedback is PhraseSoundPlayer && bite != null) {
        (feedback as PhraseSoundPlayer).playPhrase(bite);
      }
    }
    _logEntries.add((id: id, text: text, seat: seat));
    if (_logEntries.length > kMessageLogLines) {
      _logEntries.removeAt(0);
    }
    _feedLog();
    _chat = _ChatEntry(
      id: id,
      text: text,
      seat: seat,
      serial: serial,
      // The insets of this line's own moment, kept for its whole life.
      // C-500 D4. The header's extra end button is now the mic, off the
      // table only.
      clearOfChatButton: _headerMic(room),
      timer: Timer(text == null ? kChatBubbleLife : kTypedBubbleLife, () {
        if (_chat?.serial != serial) {
          return;
        }
        _chat = null;
        _scheduleGloatRebuild();
      }),
    );
    _scheduleGloatRebuild();
  }

  /// The line up has had [kChatMinDwell]: the first waiting line takes over.
  void _onChatDwellOver() {
    _chatDwell = null;
    _chatDwellOpen = false;
    _handOverChat();
  }

  /// Shows the first waiting line whose seat still has a name; one without a
  /// name is skipped the way [_chatLineOf] skips it. C-596 D2, D3.
  void _handOverChat() {
    while (_chatWaiting.isNotEmpty) {
      final _WaitingChat next = _chatWaiting.removeAt(0);
      if (!_chatSeatKnown(next.seat)) {
        continue;
      }
      _showChat(next.id, next.seat, widget.controller.room, text: next.text);
      return;
    }
  }

  /// True when [seat] is in the live seats or the game just finished.
  bool _chatSeatKnown(int seat) {
    final RoomController controller = widget.controller;
    for (final RoomSnapshot? source in <RoomSnapshot?>[
      controller.room,
      controller.lastFinished,
    ]) {
      if (source?.seats.any((SeatState s) => s.seat == seat) ?? false) {
        return true;
      }
    }
    return false;
  }

  /// The chat button's own condition: on the header row while a seated player
  /// is connected to a table in play. C-500 D4.
  bool _showsChatButton(RoomController controller, RoomSnapshot? room) {
    return controller.phase == RoomPhase.connected &&
        !controller.updateRequired &&
        room != null &&
        room.state == RoomState.playing &&
        controller.seat != null;
  }

  /// The line goes, with its timer. A resync, a resume, a new game, dispose.
  /// C-478 D5.4, C-500 D3.
  /// The waiting lines and the hand-over timer go with it. C-596 D3.
  void _clearChatBubbles() {
    _logEntries.clear();
    _logTimer?.cancel();
    _logFresh = false;
    _chatWaiting.clear();
    _chatDwell?.cancel();
    _chatDwell = null;
    _chatDwellOpen = false;
    final _ChatEntry? line = _chat;
    if (line == null) {
      return;
    }
    line.timer.cancel();
    _chat = null;
    _scheduleGloatRebuild();
  }

  /// Hiding the others takes down another seat's line that is up, and every
  /// waiting line that is not mine. C-596 D3.
  void _onChatMutedChanged() {
    if (_chatMuted.value) {
      final int? mine = widget.controller.seat;
      _chatWaiting.removeWhere((_WaitingChat w) => w.seat != mine);
      if (_chat != null && _chat?.seat != mine) {
        _chat?.timer.cancel();
        _chat = null;
        _chatDwell?.cancel();
        _chatDwell = null;
        _chatDwellOpen = false;
        _handOverChat();
      }
    }
    _scheduleGloatRebuild();
  }

  /// C-500 D1. The one line, the name resolved against the live seats and
  /// then the game just finished. A line whose seat has no name in either is
  /// not drawn.
  EndCardChatLine? _chatLineOf(
    AppLocalizations loc,
    RoomSnapshot? room,
    RoomSnapshot? finished,
  ) {
    final _ChatEntry? entry = _chat;
    if (entry == null) {
      return null;
    }
    final String? line =
        entry.text ??
        quickChatLineOrCustom(
          loc,
          entry.id,
          widget.controller.quickCustom(entry.id),
        );
    if (line == null) {
      return null;
    }
    for (final RoomSnapshot? source in <RoomSnapshot?>[room, finished]) {
      final List<SeatState> seats = source?.seats ?? const <SeatState>[];
      final Map<int, String> names = seatLabelsFor(context, seats);
      for (final SeatState s in seats) {
        if (s.seat == entry.seat) {
          return EndCardChatLine(
            seat: entry.seat,
            name: names[s.seat]!,
            text: line,
            serial: entry.serial,
            emoji: entry.text == null ? quickChatEmoji(entry.id) : null,
          );
        }
      }
    }
    return null;
  }

  /// The header chat button. C-520 D2: while it rests the button keeps its
  /// 0.38 opacity and a ring outside the faded art says for how long; the
  /// semantics hint says it too. D3: the refusal shake or mark wraps it.
  Widget _chatButton(AppLocalizations loc) {
    final bool resting = _chatCooling;
    final Widget button = Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        MergeSemantics(
          child: Semantics(
            hint: resting ? loc.chatResting : null,
            child: Opacity(
              opacity: resting ? 0.38 : 1,
              // A quiet candy button, the home redesign's shape on the
              // table's paper.
              child: HomePressSink(
                enabled: !resting,
                child: CustomPaint(
                  painter: const HomeGoldFramePainter(
                    radius: kCornerChatSize / 2,
                    strong: false,
                    tone: HomeTone.quiet,
                  ),
                  child: IconButton(
                    key: const Key('game-chat-button'),
                    style: IconButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.only(bottom: kHomeButtonLip),
                    ),
                    tooltip: loc.chatButtonTooltip,
                    onPressed: _onChatButtonTap,
                    icon: const Icon(
                      Icons.chat_bubble_outline_rounded,
                      color: LudoColors.ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (resting)
          Positioned.fill(
            child: IgnorePointer(
              child: _ChatRestRing(
                key: ValueKey<int>(_chatRestSerial),
                span: _chatRestSpan,
              ),
            ),
          ),
        if (_chatRefusalMark)
          const Positioned.fill(child: RefusalMark(shape: BoxShape.circle)),
      ],
    );
    // Always mounted, driven by the serial, so the ring's element is never
    // rebuilt by a refusal.
    return _ChatShake(serial: _chatShakeSerial, child: button);
  }

  /// C-478 D5.1. A tap while the button rests plays the invalid-tap cue and
  /// opens nothing. C-520 D3: and it is seen, a shake or a mark.
  void _onChatButtonTap() {
    if (_chatCooling) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      _refuseChatButton();
      return;
    }
    showQuickChatSheet(
      context,
      onPick: _onChatPick,
      muted: _chatMuted,
      typed: _typed,
      onSay: widget.controller.sendSay,
      seatName: _typedSeatName,
      ownSeat: widget.controller.seat,
      feedback: FeedbackScope.of(context),
      voiceReportSeats: _voiceReportSeats(),
      onVoiceReport: _onVoiceReport,
      voiceReported: _voiceReported,
      catalog: widget.controller.quickCatalogListenable,
      onSuggest: widget.controller.seat == null
          ? null
          : widget.controller.sendSuggestion,
      onRoute: (Route<void> route) => _chatSheetRoute = route,
    ).whenComplete(() {
      if (_chatSheetRoute?.isActive != true) {
        _chatSheetRoute = null;
      }
    });
  }

  /// C-520 D3. The resting chat button was tapped, or the server refused a
  /// line. Motion on: the hint's 300 ms shake. Motion off: a mark over the
  /// button for 300 ms; a second refusal inside it restarts the 300 ms.
  void _refuseChatButton() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _chatRefusalTimer?.cancel();
      setState(() {
        _chatRefusalMark = true;
      });
      _chatRefusalTimer = Timer(kRefusalMarkLife, () {
        _chatRefusalTimer = null;
        if (!mounted || _screenDisposed) {
          return;
        }
        setState(() {
          _chatRefusalMark = false;
        });
      });
      return;
    }
    setState(() {
      _chatShakeSerial += 1;
    });
  }

  /// C-520 D1. Works out how long the button and chips rest from now, from
  /// the admitted list and any 3000 ms a server refusal added, and keeps one
  /// timer on that instant. [begin] starts a new rest (and a new ring).
  void _settleChatRest({bool begin = false}) {
    _chatCoolTimer?.cancel();
    _chatCoolTimer = null;
    final DateTime now = clock.now();
    DateTime? until = quickChatRestsUntil(_chatAdmitted, now);
    final DateTime? forced = _chatForcedUntil;
    if (forced != null && forced.isAfter(now)) {
      if (until == null || forced.isAfter(until)) {
        until = forced;
      }
    } else {
      _chatForcedUntil = null;
    }
    setState(() {
      _chatRestUntil = until;
      if (until != null && begin) {
        _chatRestSpan = until.difference(now);
        _chatRestSerial += 1;
      }
    });
    if (until == null) {
      return;
    }
    final DateTime due = until;
    _chatCoolTimer = Timer(due.difference(now), () {
      _chatCoolTimer = null;
      if (!mounted || _screenDisposed) {
        return;
      }
      _settleChatRest();
    });
  }

  /// The name the hide and report rows show for [seat].
  /// X250: the seats the chat sheet offers a "Report voice" button for:
  /// every human opponent, and only while the room has a `voice_state`.
  List<VoiceListener> _voiceReportSeats() {
    final RoomSnapshot? room = widget.controller.room;
    if (room == null ||
        widget.controller.voiceState == null ||
        widget.controller.seat == null) {
      return const <VoiceListener>[];
    }
    final Map<int, String> names = seatLabelsFor(context, room.seats);
    return <VoiceListener>[
      for (final int seat in _voiceHumanOpponents(room))
        if (names[seat] != null) VoiceListener(seat: seat, name: names[seat]!),
    ];
  }

  String? _typedSeatName(int seat) {
    final RoomController controller = widget.controller;
    for (final RoomSnapshot? source in <RoomSnapshot?>[
      controller.room,
      controller.lastFinished,
    ]) {
      final List<SeatState> seats = source?.seats ?? const <SeatState>[];
      if (seats.any((SeatState s) => s.seat == seat)) {
        return seatLabelsFor(context, seats)[seat];
      }
    }
    return null;
  }

  /// C-478 D5.3. No optimistic bubble: the server's copy of the message
  /// comes back as an `emote` frame like everyone else's. The rest starts
  /// when that copy has come back (C-520 D1: and lasts as long as rule 3
  /// says). A refusal (the server answered with an error frame, C-520 A3)
  /// plays the invalid-tap cue, refuses the button and rests it 3000 ms; a
  /// dropped socket, a timeout or a lost connection leaves the reconnect UI
  /// to own the state and nothing new happens.
  Future<void> _onChatPick(String id) async {
    final EmoteOutcome outcome = await widget.controller.sendEmoteOutcome(id);
    if (!mounted || _screenDisposed) {
      return;
    }
    if (outcome != EmoteOutcome.admitted) {
      // X305: the line was switched off or is not for this seat. It costs
      // no rest; the catalog push that follows takes the chip away.
      if (outcome == EmoteOutcome.unavailable) {
        FeedbackScope.of(context).play(FeedbackCue.invalidTap);
        _refuseChatButton();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).quickChatUnavailable),
          ),
        );
        return;
      }
      // C-520 A3: only an error frame from the server is a refusal.
      if (outcome == EmoteOutcome.refused) {
        FeedbackScope.of(context).play(FeedbackCue.invalidTap);
        _chatForcedUntil = clock.now().add(kQuickChatCooldown);
        _refuseChatButton();
        _settleChatRest(begin: true);
      }
      return;
    }
    _chatAdmitted.add(clock.now());
    if (_chatAdmitted.length > kQuickChatPerWindow) {
      _chatAdmitted.removeRange(0, _chatAdmitted.length - kQuickChatPerWindow);
    }
    _settleChatRest(begin: true);
  }

  /// C-384 S1 and S2. A `moved` frame with an empty `captured`, a
  /// main-track `to`, and at least one other seat's token already on
  /// that absolute square. Safe square wins over a pair.
  void _considerSafeCue(Frame frame) {
    if (frame.type != 'moved') {
      return;
    }
    final int? seat = _intAt(frame.data, 'seat');
    final int? token = _intAt(frame.data, 'token');
    final int? to = _intAt(frame.data, 'to');
    if (seat == null ||
        token == null ||
        to == null ||
        seat < 0 ||
        seat > 3 ||
        to < 0 ||
        to > 51) {
      return;
    }
    final Object? captured = frame.data['captured'];
    if (captured is! List || captured.isNotEmpty) {
      return;
    }
    final RoomSnapshot? room = widget.controller.room;
    if (room == null || !_otherSeatOnSquare(room, seat, to)) {
      return;
    }
    _armSafeCue(
      seat: seat,
      token: token,
      progress: to,
      star: _cellIsSafe(cellFor(seat: seat, progress: to)),
    );
  }

  void _armSafeCue({
    required int seat,
    required int token,
    required int progress,
    required bool star,
  }) {
    final _PendingSafeCue pending = _PendingSafeCue(
      seat: seat,
      token: token,
      progress: progress,
      star: star,
    );
    _safeCueEpoch++;
    if (MediaQuery.disableAnimationsOf(context)) {
      _dropPendingSafeCue();
      _safeCueLandingsToIgnore = 0;
      _revealSafeCue(pending);
      return;
    }
    if (_pendingSafeCue != null) {
      _safeCueLandingsToIgnore++;
      _pendingSafeCue!.fallbackTimer?.cancel();
      _pendingSafeCue!.fallbackTimer = null;
    }
    _pendingSafeCue = pending;
    pending.fallbackTimer = Timer(kLandingCueFallback, () {
      if (!identical(_pendingSafeCue, pending)) {
        return;
      }
      _pendingSafeCue = null;
      pending.fallbackTimer = null;
      _revealSafeCue(pending);
    });
  }

  void _onSafeCueLanded(int seat, int token) {
    if (_safeCueLandingsToIgnore > 0) {
      _safeCueLandingsToIgnore--;
      return;
    }
    final _PendingSafeCue? pending = _pendingSafeCue;
    if (pending == null || pending.seat != seat || pending.token != token) {
      return;
    }
    pending.fallbackTimer?.cancel();
    pending.fallbackTimer = null;
    _pendingSafeCue = null;
    _revealSafeCue(pending);
  }

  /// A snap drops the in-flight move, the same moment landing cues flush.
  /// Show the pill then, unless a newer move or a clear already won.
  void _revealPendingSafeCueAfterFrame() {
    final _PendingSafeCue? pending = _pendingSafeCue;
    if (pending == null) {
      return;
    }
    pending.fallbackTimer?.cancel();
    pending.fallbackTimer = null;
    _pendingSafeCue = null;
    final int epoch = _safeCueEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _screenDisposed || epoch != _safeCueEpoch) {
        return;
      }
      _revealSafeCue(pending);
    });
  }

  void _dropPendingSafeCue() {
    _pendingSafeCue?.fallbackTimer?.cancel();
    _pendingSafeCue?.fallbackTimer = null;
    _pendingSafeCue = null;
  }

  void _revealSafeCue(_PendingSafeCue pending) {
    pending.fallbackTimer?.cancel();
    pending.fallbackTimer = null;
    _safeCueHoldTimer?.cancel();
    _safeCueFadeTimer?.cancel();
    _safeCueFadeTimer = null;
    _safeCueGeneration++;
    final int generation = _safeCueGeneration;
    final SafeCue cue = SafeCue(
      reason: pending.star ? SafeCueReason.star : SafeCueReason.pair,
      seat: pending.seat,
      progress: pending.progress,
      generation: generation,
      fade: kSafeCueFade,
    );
    if (!mounted || _screenDisposed) {
      _safeCue = cue;
      return;
    }
    setState(() {
      _safeCue = cue;
    });
    _safeCueHoldTimer = Timer(kSafeCueHold, () {
      _onSafeCueHoldEnded(generation);
    });
  }

  void _onSafeCueHoldEnded(int generation) {
    _safeCueHoldTimer = null;
    if (!mounted || _screenDisposed) {
      return;
    }
    final SafeCue? cue = _safeCue;
    if (cue == null || cue.generation != generation) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() {
        _safeCue = null;
      });
      return;
    }
    setState(() {
      _safeCue = SafeCue(
        reason: cue.reason,
        seat: cue.seat,
        progress: cue.progress,
        generation: cue.generation,
        fade: cue.fade,
        fading: true,
      );
    });
    _safeCueFadeTimer = Timer(kSafeCueFade, () {
      _safeCueFadeTimer = null;
      if (!mounted || _screenDisposed) {
        return;
      }
      if (_safeCue?.generation != generation) {
        return;
      }
      setState(() {
        _safeCue = null;
      });
    });
  }

  /// New game, leaving the table, game over. Cancels a pill that has not
  /// been shown yet as well as one that is up.
  void _clearSafeCue() {
    _safeCueEpoch++;
    _safeCueLandingsToIgnore = 0;
    _dropPendingSafeCue();
    _safeCueHoldTimer?.cancel();
    _safeCueHoldTimer = null;
    _safeCueFadeTimer?.cancel();
    _safeCueFadeTimer = null;
    if (_safeCue == null) {
      return;
    }
    _safeCue = null;
    if (mounted && !_screenDisposed) {
      setState(() {});
    }
  }

  /// C-259 rule 2: the board's own `onTokenStep`, fired once as the drawn
  /// token actually arrives on each square. Plays exactly one
  /// `FeedbackCue.step` when [stepSeat] is `controller.seat` -- the same
  /// seat this screen passes to `cuesForFrame` as `mySeat` -- and nothing
  /// for any other seat's token, including when `controller.seat` is null.
  void _onBoardTokenStep(RoomController controller, int stepSeat) {
    if (stepSeat != controller.seat) {
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.step);
  }

  /// C-246 rule 5: drops every per-game thing this screen holds -- the
  /// frame list feeding `computeGameStats`, the no-move hold and its held
  /// face, the pending auto-move and the k it was armed for, the move-sent
  /// guard, the roll-wait tumble and its no-answer line, and (C-426, order
  /// 428) both timer-played notices -- a new game's first turn starts this
  /// screen fresh, which is distinct from D3's own "does NOT clear when my
  /// next turn begins" (that rule is about the next turn of the same game).
  /// The countdown memo is untouched on purpose (rule 5's own text, "not
  /// simplified"): `_syncCountdown` already restarts it on its own the
  /// moment the room stops showing a playing board (FINISHED, then the
  /// rematch LOBBY in between), which a new game always passes through
  /// first.
  void _resetForNewGame() {
    _closeGate();
    _stuckHome.reset();
    _captureLegs.clear();
    _cancelFlights();
    _lastTurnSeat = null;
    _gateOpenedSeat = null;
    _gateOpenedK = null;
    _rulesetNoticeTimer?.cancel();
    _rulesetNoticeTimer = null;
    _rulesetNotice = null;
    _offerAnswered = false;
    _bankedPending = false;
    _rematchJoinTimer?.cancel();
    _rematchJoinTimer = null;
    _rematchJoin = null;
    _noMoveTimer?.cancel();
    _noMoveTimer = null;
    _noMoveVisible = false;
    _noMoveFace = null;
    _noMoveReason = NoMoveReason.plain;
    _ownRollHoldTimer?.cancel();
    _ownRollHoldTimer = null;
    _ownRollHoldFace = null;
    _ownRollAgain = false;
    _timerPlayedOtherTimer?.cancel();
    _timerPlayedOtherTimer = null;
    _timerPlayedMineVisible = false;
    _timerPlayedOtherName = null;
    _autoMoveTimer?.cancel();
    _autoMoveTimer = null;
    _autoMoveCeilingTimer?.cancel();
    _autoMoveCeilingTimer = null;
    _pendingAutoMoveToken = null;
    _pendingAutoMoveFace = null;
    _autoMoveHandledK = null;
    _autoMoveHandledQueue = null;
    _autoMoveAwaitingWalk = false;
    _travellingLegs.clear();
    _moveSentForK = null;
    _moveSentForQueue = null;
    _moveGuardSerial = null;
    _moveSentToken = null;
    _localWalk = null;
    _rollNoAnswerTimer?.cancel();
    _rollNoAnswerTimer = null;
    _rollWaitK = null;
    _rollNoAnswer = false;
    _clearThrows();
    _syncSeatFaceMemory();
    _lastKnownQueue.clear();
    _extraRoll.clear();
    _yourTurnPlayedK = null;
    _nextSeenSeat = null;
    _dropDeadCandidate();
    _trayDeadTimer?.cancel();
    _trayDeadTimer = null;
    _trayDeadSeat = null;
    _trayDeadFaces = null;
    _watchDeadTimer?.cancel();
    _watchDeadTimer = null;
    _watchDeadSeat = null;
    _watchDeadReason = null;
    _watchDeadSingle = false;
    _watchDeadFace = null;
    _dropPendingWatchDead();
    _facePick = null;
    _shownHint = null;
    _dropPendingLandingCues();
    _removeGloat();
    _heldBannerText = null;
    _clearChatBubbles();
    // The cooldown is the server's cadence (PROTOCOL section 25 rule 3), not
    // the game's: a new game leaves it running.
    _clearSafeCue();
    _endHoldDwellTimer?.cancel();
    _endHoldDwellTimer = null;
    _endHoldLimitTimer?.cancel();
    _endHoldLimitTimer = null;
    _heldGameOverCues.clear();
    _isEndHeld = false;
    _travelCount = 0;
    _fetchedStats = null;
    _fetchedStatsGameId = null;
    _gameLogRequestsCount = 0;
    _gameLogFailedSocketDown = false;
    _gameLogFetchInFlight = false;
    _gameLogTargetId = null;
  }

  /// C-474 D1: takes the reason for a notice arming on [face]. A notice
  /// already up on the same face keeps the reason it was armed with. `F` is
  /// the live queue when it is not empty, otherwise just the face; `U` is
  /// read off my own seat's tokens in the room the controller holds.
  ///
  /// C-568 D3: [thirdSix] (decided by [_isThirdSix] at the `rolled` frame)
  /// names the true cause and beats every reason read off the tokens.
  void _resolveNoMoveReason(int? face, {bool thirdSix = false}) {
    if (thirdSix) {
      _noMoveReason = NoMoveReason.threeSixes;
      return;
    }
    if (_noMoveVisible && _noMoveFace == face) {
      return;
    }
    final RoomSnapshot? room = widget.controller.room;
    final int? mySeat = widget.controller.seat;
    List<int>? mine;
    if (room != null && mySeat != null) {
      for (final SeatState seatState in room.seats) {
        if (seatState.seat == mySeat) {
          mine = seatState.tokens;
        }
      }
    }
    final List<int> queue = room?.turn?.queue ?? const <int>[];
    final List<int> faces = queue.isNotEmpty
        ? List<int>.from(queue)
        : <int>[?face];
    _noMoveReason = mine == null
        ? NoMoveReason.plain
        : noMoveReason(myTokens: mine, faces: faces);
  }

  String _noMoveLine(AppLocalizations loc, NoMoveReason reason) {
    switch (reason) {
      case NoMoveReason.needSix:
        return loc.gameNoMoveNeedSix;
      case NoMoveReason.needExact:
        return loc.gameNoMoveNeedExact;
      case NoMoveReason.plain:
        return loc.gameNoMove;
      case NoMoveReason.threeSixes:
        return loc.gameNoMoveThreeSixes;
    }
  }

  void _armNoMoveHold(int? face, {bool thirdSix = false}) {
    _resolveNoMoveReason(face, thirdSix: thirdSix);
    _noMoveTimer?.cancel();
    _noMoveTimer = Timer(_noMoveHold, _dropNoMoveHold);
    if (_noMoveVisible && _noMoveFace == face) {
      return;
    }
    setState(() {
      _noMoveVisible = true;
      _noMoveFace = face;
    });
  }

  /// C-653 D1/D3: a live `rolled` for my seat puts its `value` on my die for
  /// [kOwnRollHold] from now. A frame a resync ignored changed nothing
  /// underneath, so it holds nothing. The mark is for a six that owes
  /// another roll: [owesRoll] is what [_trackRollQueue] read off the turn
  /// this frame left (my seat, await_roll, a non-empty queue), which is the
  /// same-seat await_roll `turn` of a roll queue and nothing else. A live
  /// `rolled` of another seat, and my own `moved`, drop the hold instead.
  void _armOwnRollHold(
    Frame frame, {
    required bool owesRoll,
    bool isDead = false,
  }) {
    if (widget.controller.hasDesynced) {
      return;
    }
    final int? mySeat = widget.controller.seat;
    // C-653 return 2: my own `moved` spends the face I was holding, so the
    // hold ends in the frame that reduces it. A home or capture bonus roll
    // (`extra_roll`) is then tappable at once; a six that owes a roll has no
    // `moved` between its `rolled` and the await_roll `turn`, so it is
    // untouched.
    if (frame.type == 'moved') {
      if (mySeat != null && _intAt(frame.data, 'seat') == mySeat) {
        _dropOwnRollHold();
      }
      return;
    }
    if (frame.type != 'rolled') {
      return;
    }
    final int? value = _intAt(frame.data, 'value');
    // Rule 4a: a `rolled` of another seat ends my hold at once, like it ends
    // the no-move hold; that roll is thrown on its own seat's die.
    if (mySeat != null &&
        value != null &&
        _intAt(frame.data, 'seat') != mySeat) {
      _dropOwnRollHold();
      return;
    }
    if (mySeat == null ||
        _intAt(frame.data, 'seat') != mySeat ||
        value == null ||
        value < 1 ||
        value > 6 ||
        !mounted) {
      return;
    }
    _ownRollHoldTimer?.cancel();
    _ownRollHoldTimer = Timer(kOwnRollHold, _dropOwnRollHold);
    final bool sixFlare = value == 6 && !isDead;
    if (sixFlare) {
      playEffectHaptic(context, EffectHaptic.sixFlare);
    }
    setState(() {
      _ownRollHoldFace = value;
      _ownRollAgain = value == 6 && owesRoll;
      _ownRollPop++;
      if (sixFlare) {
        _ownSixFlare++;
      }
    });
  }

  void _dropOwnRollHold() {
    _ownRollHoldTimer?.cancel();
    _ownRollHoldTimer = null;
    if (!mounted || _ownRollHoldFace == null) {
      return;
    }
    setState(() {
      _ownRollHoldFace = null;
      _ownRollAgain = false;
    });
  }

  void _dropNoMoveHold() {
    _noMoveTimer?.cancel();
    _noMoveTimer = null;
    _gateCheck();
    if (!mounted || !_noMoveVisible) {
      return;
    }
    setState(() {
      _noMoveVisible = false;
      _noMoveFace = null;
      _noMoveReason = NoMoveReason.plain;
    });
  }

  /// C-426 D3/D4 (order 428, docs/PROTOCOL.md section 22): called from
  /// [_onFrame] for every `rolled` or `moved` whose raw data carries
  /// `by == "timer"` exactly -- D7 means any other value, including
  /// absent, never reaches here at all.
  ///
  /// My own seat arms [_timerPlayedMineVisible] and announces once to
  /// TalkBack, but only while it was hidden: D3's "a later timer step for
  /// my seat keeps it up (re-armed, same text)" means a seat already
  /// shown gets no second announcement and no other change. Clearing it
  /// happens at each of D3's own three call sites (a sent die tap, a sent
  /// token tap, game over) and in [_resetForNewGame], never here.
  ///
  /// Another seat arms [_timerPlayedOtherName] for [_timerPlayedOtherHold]
  /// and announces every time (D4 carries no "from hidden" qualifier,
  /// unlike D3) -- but only when that seat still has an entry in
  /// `room.seats` (present, not departed) with `connected == true`
  /// (online); a departed or an offline seat already has its own mark and
  /// gets nothing new here.
  void _onTimerPlayedFrame(int? seat) {
    if (seat == null || !mounted) {
      return;
    }
    final int? mySeat = widget.controller.seat;
    if (mySeat != null && seat == mySeat) {
      _showTimerPlayedMine();
      return;
    }
    final RoomSnapshot? room = widget.controller.room;
    SeatState? seatState;
    if (room != null) {
      for (final SeatState candidate in room.seats) {
        if (candidate.seat == seat) {
          seatState = candidate;
          break;
        }
      }
    }
    if (seatState == null || _seatIsAway(seatState)) {
      return;
    }
    final String name = seatLabelsFor(context, room!.seats)[seatState.seat]!;
    _timerPlayedOtherTimer?.cancel();
    _timerPlayedOtherTimer = Timer(
      _timerPlayedOtherHold,
      _dropTimerPlayedOther,
    );
    setState(() {
      _timerPlayedOtherName = name;
    });
    _announce(AppLocalizations.of(context).gameTimerPlayedOther(name));
  }

  /// Arms my own notice and announces it once, only while it was hidden.
  /// Shared by the live `by: "timer"` path and the snapshot path below, so
  /// both obey the same "announce only when armed from hidden" rule.
  void _showTimerPlayedMine() {
    if (!mounted || _timerPlayedMineVisible) {
      return;
    }
    setState(() {
      _timerPlayedMineVisible = true;
    });
    _announce(AppLocalizations.of(context).gameTimerPlayedMine);
  }

  /// What my own seat's `timer_steps` in [room] asks of the notice
  /// (docs/PROTOCOL.md section 23 rule 6, C-432 D4). Only my own seat is
  /// read; another seat's count never raises a notice.
  _TimerStepsAction _timerStepsAction(RoomSnapshot room) {
    if (room.state == RoomState.finished) {
      return _TimerStepsAction.drop;
    }
    if (room.state != RoomState.playing) {
      return _TimerStepsAction.none;
    }
    final int? mySeat = widget.controller.seat;
    if (mySeat == null) {
      return _TimerStepsAction.none;
    }
    for (final SeatState candidate in room.seats) {
      if (candidate.seat != mySeat) {
        continue;
      }
      final int? steps = candidate.timerSteps;
      if (steps == null) {
        return _TimerStepsAction.none;
      }
      return steps > 0 ? _TimerStepsAction.arm : _TimerStepsAction.drop;
    }
    return _TimerStepsAction.none;
  }

  /// C-432 D4: a `room` frame is a snapshot, which is how the answer to a
  /// `resume` reaches this screen. It reaches [_onFrame] before the
  /// controller has replaced its own room with it, so the frame's data is
  /// decoded here with the same [RoomSnapshot.fromJson] the controller
  /// uses; a frame that does not decode is one the controller itself
  /// discards, and it changes nothing here either. A FINISHED snapshot
  /// shows no notice, so it also drops one a missed `game_over` left up.
  void _onSnapshotFrame(Frame frame) {
    final RoomSnapshot room;
    try {
      room = RoomSnapshot.fromJson(frame.data);
    } on SnapshotFormatException {
      return;
    }
    switch (_timerStepsAction(room)) {
      case _TimerStepsAction.arm:
        _showTimerPlayedMine();
      case _TimerStepsAction.drop:
        if (_timerPlayedMineVisible && mounted) {
          setState(() {
            _timerPlayedMineVisible = false;
          });
        }
      case _TimerStepsAction.none:
        break;
    }
    // C-657 G6: ahead of the re-base, which would play `your_turn` now.
    _rebaseFromSnapshot(room, holdYourTurn: _gateSnapshot(room));
    // C-660 M4: the controller applied this snapshot before the gate weighed
    // it, so the hold is weighed again now.
    _resyncAutoMove();
  }

  /// C-442: remembers the game this screen is showing as PLAYING, so a
  /// FINISHED snapshot of that same game can tell a game that ended while
  /// the screen was away from an end card the player opened the app onto.
  void _notePlayingGame() {
    final RoomSnapshot? room = widget.controller.room;
    if (room != null && room.state == RoomState.playing) {
      final String? gameId = room.gameId;
      if (gameId != null) {
        _playingGameId = gameId;
      }
    }
  }

  /// C-442 D2, D4, D5: what a snapshot of the room does to the per-turn
  /// memory this screen keeps. A snapshot replaces the room underneath
  /// frames this screen never saw, so each thing a live frame would have
  /// set is set again from the snapshot itself.
  ///
  /// The queue the screen remembers for the snapshot's turn seat is the
  /// snapshot's own, exactly as the mount seeds it (K9); a dead-end
  /// candidate banked from frames before the replacement is dropped, since
  /// the `turn_passed` that would resolve it can no longer follow.
  ///
  /// `yourTurn` plays once for my `await_roll`, unless this screen already
  /// played it for that same `k`. A FINISHED snapshot of the game this
  /// screen was showing as PLAYING, whose `game_over` never reached it,
  /// plays the cue that `game_over` would have. No other cue comes from a
  /// snapshot of a PLAYING room (PROTOCOL section 8 rule 4, C-293 rule 3).
  void _rebaseFromSnapshot(RoomSnapshot room, {bool holdYourTurn = false}) {
    _dropDeadCandidate();
    _offerAnswered = false;
    final TurnState? turn = room.turn;
    if (turn != null) {
      _rememberQueue(turn.seat, turn.queue);
    }
    if (!mounted) {
      return;
    }
    final int? mySeat = widget.controller.seat;
    if (mySeat == null) {
      return;
    }
    if (room.state == RoomState.playing) {
      _announceYouAreNext(room);
      if (turn != null &&
          turn.seat == mySeat &&
          turn.phase == TurnPhase.awaitRoll &&
          !holdYourTurn &&
          _yourTurnPlayedK != turn.k) {
        _yourTurnPlayedK = turn.k;
        _playCue(FeedbackScope.of(context), FeedbackCue.yourTurn);
      }
      return;
    }
    if (room.state == RoomState.finished) {
      final String? gameId = room.gameId;
      final int? winner = room.winner;
      if (gameId == null || gameId != _playingGameId) {
        return;
      }
      _playingGameId = null;
      if (winner == null) {
        return;
      }
      _playCue(
        FeedbackScope.of(context),
        winner == mySeat ? FeedbackCue.win : FeedbackCue.gameOver,
        snapshot: room,
      );
    }
  }

  void _dropTimerPlayedOther() {
    _timerPlayedOtherTimer = null;
    if (!mounted || _timerPlayedOtherName == null) {
      return;
    }
    setState(() {
      _timerPlayedOtherName = null;
    });
  }

  /// C-426 D3: game over is one of the notice's three clearing events for
  /// my own seat. D4 names no such event for another seat's 2500ms hold,
  /// but the game has ended either way, so the same frame drops both --
  /// no later frame for this game is coming to re-arm either one.
  void _dropTimerPlayedNoticesOnGameOver() {
    _timerPlayedOtherTimer?.cancel();
    _timerPlayedOtherTimer = null;
    if (!_timerPlayedMineVisible && _timerPlayedOtherName == null) {
      return;
    }
    if (!mounted) {
      _timerPlayedMineVisible = false;
      _timerPlayedOtherName = null;
      return;
    }
    setState(() {
      _timerPlayedMineVisible = false;
      _timerPlayedOtherName = null;
    });
  }

  // == docs/PROTOCOL.md section 21 (C-362 Part B), order 365: the roll ==
  // == queue's own bookkeeping (K9/K10).                               ==

  void _rememberQueue(int seat, List<int> queue) {
    _lastKnownQueue[seat] = List<int>.from(queue);
  }

  void _dropDeadCandidate() {
    _deadCandidateSeat = null;
    _deadCandidateQueueBefore = null;
    _deadCandidateFace = null;
    _deadCandidateFromMove = false;
  }

  bool _sameFaces(List<int>? a, List<int>? b) {
    if (a == null || b == null) {
      return a == b;
    }
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  /// True when [turn] is this seat in await_move at [k] with [queue].
  bool _sameMoveDecision(TurnState? turn, int? k, List<int>? queue) {
    if (turn == null || k == null) {
      return false;
    }
    return turn.seat == widget.controller.seat &&
        turn.phase == TurnPhase.awaitMove &&
        turn.k == k &&
        _sameFaces(turn.queue, queue);
  }

  /// Drops the move guard once the live turn is no longer the decision a
  /// move was sent for. The call that set the guard may still be in
  /// flight; forgetting its serial here means that call's later finish
  /// cannot drop a guard a newer send has set. See [_moveSentForK].
  ///
  /// C-422 D4: also drops the lift (`_moveSentToken`), on the same route a
  /// `moved` for my seat takes -- this is called from `_onControllerChanged`,
  /// already inside its own `setState`, so no further call is needed here.
  void _releaseMoveGuard() {
    if (_moveSentForK == null) {
      return;
    }
    if (_sameMoveDecision(
      widget.controller.room?.turn,
      _moveSentForK,
      _moveSentForQueue,
    )) {
      return;
    }
    _moveSentForK = null;
    _moveSentForQueue = null;
    _moveGuardSerial = null;
    _moveSentToken = null;
    _localWalk = null;
  }

  /// Drops the guard when the `controller.move` call numbered [serial]
  /// finishes, if that call still owns the guard.
  ///
  /// C-422 D4: this is the route a refusal or a dead socket takes -- the
  /// call ends with no `moved` ever changing `widget.controller.room`, so
  /// nothing else schedules a rebuild for the lift this guard was carrying.
  /// `setState` here is this route's only one, called only when the guard
  /// (and so the lift) actually drops, and only while the screen is still
  /// mounted (the call may finish well after this screen is gone).
  void _dropMoveGuardFor(int serial) {
    if (_moveGuardSerial != serial) {
      return;
    }
    if (!mounted) {
      _moveSentForK = null;
      _moveSentForQueue = null;
      _moveGuardSerial = null;
      _moveSentToken = null;
      _localWalk = null;
      return;
    }
    setState(() {
      _moveSentForK = null;
      _moveSentForQueue = null;
      _moveGuardSerial = null;
      _moveSentToken = null;
      _localWalk = null;
    });
  }

  /// Reads whatever `frame` just did to `widget.controller.room`'s
  /// already-reduced `turn` (RoomController pushes to `frames` ahead of
  /// its own `_reduce`, but `_reduce` itself runs synchronously inside
  /// that same call, ahead of this broadcast listener's own microtask, so
  /// every read below already sees it) and keeps `_lastKnownQueue` and
  /// `_deadCandidate*` in step with it. Answers true exactly when
  /// `cuesForFrame`'s `noMove` for this very `rolled` is actually K10's "a
  /// 6 (or a bonus) that still owes another roll" rather than a dead end,
  /// so `_onFrame` can drop that one cue before it plays.
  bool _trackRollQueue(Frame frame) {
    final TurnState? liveTurn = widget.controller.room?.turn;

    switch (frame.type) {
      case 'turn':
        final int? seat = _intAt(frame.data, 'seat');
        if (seat != null && liveTurn != null && liveTurn.seat == seat) {
          _rememberQueue(seat, liveTurn.queue);
        }
        _dropDeadCandidate();
        return false;

      case 'rolled':
        final int? seat = _intAt(frame.data, 'seat');
        if (seat == null || liveTurn == null || liveTurn.seat != seat) {
          return false;
        }
        if (liveTurn.phase != TurnPhase.awaitRoll) {
          // A move is now pending: not a death.
          _rememberQueue(seat, liveTurn.queue);
          _dropDeadCandidate();
          return false;
        }
        if (liveTurn.queue.isNotEmpty && !liveTurn.release) {
          // K10: a 6 (or a bonus roll) that still owes another roll. The
          // lapse of a yard release (PROTOCOL 28 rule 2) carries the drawn
          // face in `queue` too, but the turn passes: it is a dead roll.
          _dropDeadCandidate();
          _rememberQueue(seat, liveTurn.queue);
          return true;
        }
        // The queue-mode placeholder for a roll that voided or passed
        // the turn (21.3.3: `queue` arrives as `[]` on the wire itself).
        // `turn_passed`'s own `reason` is the only thing that says
        // which; bank the pieces K9's D needs until it names it.
        _deadCandidateSeat = seat;
        _deadCandidateQueueBefore = List<int>.from(
          _lastKnownQueue[seat] ?? const <int>[],
        );
        _deadCandidateFace = _intAt(frame.data, 'value');
        _deadCandidateFromMove = false;
        return false;

      case 'moved':
        final int? seat = _intAt(frame.data, 'seat');
        final int? face = _intAt(frame.data, 'face');
        final bool extraRoll = frame.data['extra_roll'] == true;
        if (seat == null || face == null || extraRoll) {
          _dropDeadCandidate();
          return false;
        }
        // K9's third case: the face just spent might leave only dead
        // faces. Only `turn_passed no_legal_move` landing next confirms
        // it; anything else means the move did not kill the turn.
        _deadCandidateSeat = seat;
        _deadCandidateQueueBefore = List<int>.from(
          _lastKnownQueue[seat] ?? const <int>[],
        );
        _deadCandidateFace = face;
        _deadCandidateFromMove = true;
        return false;

      case 'turn_passed':
        _resolveDeadCandidate(frame);
        return false;

      default:
        return false;
    }
  }

  /// C-568 D3. A live `rolled` for my seat with value 6, an empty `queue`
  /// and the queue this screen knew for my seat (before the frame) exactly
  /// `[6, 6]`: the server voided the roll because it is the third six. Must
  /// run before [_trackRollQueue] for the frame. The `legal` half of the
  /// definition is the `noMove` cue the caller already requires.
  bool _isThirdSix(Frame frame) {
    final int? mySeat = widget.controller.seat;
    if (frame.type != 'rolled' ||
        mySeat == null ||
        _intAt(frame.data, 'seat') != mySeat ||
        _intAt(frame.data, 'value') != 6) {
      return false;
    }
    final Object? queue = frame.data['queue'];
    if (queue is! List || queue.isNotEmpty) {
      return false;
    }
    final List<int>? known = _lastKnownQueue[mySeat];
    return known != null && known.length == 2 && known[0] == 6 && known[1] == 6;
  }

  /// C-568 D1/D2: keeps [_extraRoll] in step with a live frame. [owesRoll]
  /// is what [_trackRollQueue] answered for this same frame. A frame a
  /// resync ignored changed nothing underneath, so it sets nothing here.
  void _trackExtraRoll(Frame frame, {required bool owesRoll}) {
    final Map<int, _ExtraRoll> before = Map<int, _ExtraRoll>.of(_extraRoll);
    final int? seat = _intAt(frame.data, 'seat');
    switch (frame.type) {
      case 'room':
      case 'game_over':
        _extraRoll.clear();
      case 'turn':
        _extraRoll.removeWhere((int held, _ExtraRoll _) => held != seat);
      case 'rolled':
        if (seat == null) {
          break;
        }
        _extraRoll.remove(seat);
        if (owesRoll &&
            !widget.controller.hasDesynced &&
            _intAt(frame.data, 'value') == 6) {
          _extraRoll[seat] = _ExtraRoll.six;
        }
      case 'moved':
        if (seat == null ||
            frame.data['extra_roll'] != true ||
            widget.controller.hasDesynced) {
          break;
        }
        final Object? captured = frame.data['captured'];
        if (captured is List && captured.isNotEmpty) {
          _extraRoll[seat] = _ExtraRoll.capture;
        } else if (_intAt(frame.data, 'to') == 57) {
          _extraRoll[seat] = _ExtraRoll.home;
        }
    }
    if (mounted && !_sameExtraRoll(before, _extraRoll)) {
      setState(() {});
    }
  }

  bool _sameExtraRoll(Map<int, _ExtraRoll> a, Map<int, _ExtraRoll> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<int, _ExtraRoll> entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  /// K9: resolves a banked `rolled`- or `moved`-dead candidate against the
  /// `turn_passed` that names why the turn actually died, into D, and
  /// shows it. Drops the candidate silently when `turn_passed` names a
  /// seat this screen was not tracking one for -- a frame this screen
  /// missed is not a case to guess at.
  void _resolveDeadCandidate(Frame frame) {
    final int? seat = _intAt(frame.data, 'seat');
    final String? reason = _stringAt(frame.data, 'reason');
    final int? candidateSeat = _deadCandidateSeat;
    if (seat == null ||
        reason == null ||
        candidateSeat == null ||
        candidateSeat != seat) {
      _dropDeadCandidate();
      return;
    }
    final List<int> before = _deadCandidateQueueBefore ?? const <int>[];
    final int? face = _deadCandidateFace;
    final bool fromMove = _deadCandidateFromMove;
    _dropDeadCandidate();

    // C-568 D3: the server names the cause. A notice for that very roll that
    // was armed on another line (the screen did not know the queue) switches
    // to the true one in place: no second cue, no second announcement.
    if (reason == 'three_sixes' &&
        seat == widget.controller.seat &&
        !fromMove &&
        _noMoveVisible &&
        _noMoveFace == face &&
        _noMoveReason != NoMoveReason.threeSixes &&
        mounted) {
      setState(() {
        _noMoveReason = NoMoveReason.threeSixes;
      });
    }

    List<int>? dead;
    if (reason == 'three_sixes') {
      // 10q/K9: the third six is never queued; D is the two already
      // queued, never the voided third.
      dead = List<int>.from(before);
    } else if (reason == 'no_legal_move' && face != null) {
      if (fromMove) {
        dead = List<int>.from(before);
        final int at = dead.indexOf(face);
        if (at != -1) {
          dead.removeAt(at);
        }
      } else {
        dead = List<int>.from(before)..add(face);
      }
    }
    if (dead == null || dead.isEmpty) {
      return;
    }

    // K1c/K9: every viewer sees the dead faces in the tray, whoever's
    // turn it was.
    if (dead.length >= 2) {
      _armTrayDead(seat, dead);
    }

    // C-586 D1: a watcher is told why another seat's turn passed, whatever
    // the number of dead faces. My own seat keeps the path below.
    // C-589 D1, D2: a newer dead end replaces a pending one. While the
    // seat's throw is still tumbling or waiting the state is only held; the
    // landing arms it.
    if (seat != widget.controller.seat) {
      _dropPendingWatchDead();
      final bool single = dead.length == 1;
      if (_seatDieHeldBack(seat)) {
        _pendingWatchSeat = seat;
        _pendingWatchReason = reason;
        _pendingWatchSingle = single;
        _pendingWatchFace = single ? dead.first : null;
      } else {
        _armWatchDead(
          seat,
          reason,
          single: single,
          face: single ? dead.first : null,
        );
      }
    }

    // The big die's own red-X-and-haptic hold stays the seat-gated
    // mechanism it already was (C-236 rule 4): a `rolled`-triggered dead
    // end already armed it correctly, for my own seat, through the
    // ordinary cuesForFrame path in `_onFrame`, for both reasons above.
    // Only the `moved`-triggered path needs a manual arm here (nothing
    // else ever drives it), and, matching that same gating, only for my
    // own seat.
    if (fromMove &&
        reason == 'no_legal_move' &&
        seat == widget.controller.seat) {
      _armNoMoveHold(dead.last);
      if (mounted) {
        _playCue(FeedbackScope.of(context), FeedbackCue.noMove);
      }
    }
  }

  void _armTrayDead(int seat, List<int> faces) {
    _trayDeadTimer?.cancel();
    _trayDeadTimer = Timer(_noMoveHold, _dropTrayDead);
    if (_trayDeadSeat == seat && _sameFaces(_trayDeadFaces, faces)) {
      return;
    }
    setState(() {
      _trayDeadSeat = seat;
      _trayDeadFaces = faces;
    });
  }

  /// C-586 D1, D3, D5. Arms the watcher hold for [seat]'s dead end and
  /// announces its line once. No cue: another seat's routine dead end is
  /// never felt (doctrine section 3). A seat the room does not name is left
  /// alone, since the line could not say whose roll it was.
  void _armWatchDead(
    int seat,
    String reason, {
    required bool single,
    int? face,
    bool rebuild = true,
  }) {
    final RoomSnapshot? room = widget.controller.room;
    if (!mounted || room == null) {
      return;
    }
    final String? name = seatLabelsFor(context, room.seats)[seat];
    if (name == null) {
      return;
    }
    _watchDeadTimer?.cancel();
    _watchDeadTimer = Timer(_noMoveHold, _dropWatchDead);
    if (rebuild) {
      setState(() {
        _watchDeadSeat = seat;
        _watchDeadReason = reason;
        _watchDeadSingle = single;
        _watchDeadFace = single ? face : null;
      });
    } else {
      _watchDeadSeat = seat;
      _watchDeadReason = reason;
      _watchDeadSingle = single;
      _watchDeadFace = single ? face : null;
    }
    _announce(_watchDeadLine(AppLocalizations.of(context), reason, name));
  }

  /// C-589 D1. The landing of [seat]'s throw (the moment its face enters
  /// `_rememberedSeatFaces`): arms the watcher dead end that was held for
  /// it. [rebuild] is false where the caller is inside a `setState` or a
  /// rebuild follows at once.
  void _armPendingWatchDead(int seat, {required bool rebuild}) {
    if (_pendingWatchSeat != seat) {
      return;
    }
    final String? reason = _pendingWatchReason;
    final bool single = _pendingWatchSingle;
    final int? face = _pendingWatchFace;
    _dropPendingWatchDead();
    if (reason == null) {
      return;
    }
    _armWatchDead(seat, reason, single: single, face: face, rebuild: rebuild);
  }

  void _dropPendingWatchDead() {
    _pendingWatchSeat = null;
    _pendingWatchReason = null;
    _pendingWatchSingle = false;
    _pendingWatchFace = null;
    _gateCheck();
  }

  String _watchDeadLine(AppLocalizations loc, String reason, String name) {
    return reason == 'three_sixes'
        ? loc.gameThreeSixesOther(name)
        : loc.gameNoMoveOther(name);
  }

  void _dropWatchDead() {
    _watchDeadTimer?.cancel();
    _watchDeadTimer = null;
    _gateCheck();
    if (!mounted || _watchDeadSeat == null) {
      return;
    }
    setState(() {
      _watchDeadSeat = null;
      _watchDeadReason = null;
      _watchDeadSingle = false;
      _watchDeadFace = null;
    });
  }

  void _dropTrayDead() {
    _trayDeadTimer?.cancel();
    _trayDeadTimer = null;
    _gateCheck();
    if (!mounted || _trayDeadFaces == null) {
      return;
    }
    setState(() {
      _trayDeadSeat = null;
      _trayDeadFaces = null;
    });
  }

  /// C-554 D2 and D3. Decides, on the first look at a playing board that is
  /// new to this State, whether a new game is arriving: the mount asked for it
  /// from the lobby ([GameScreen.fromLobby]), or the game differs from the
  /// one this State showed an end card for (the rematch board). A mount onto
  /// a game in progress asks for nothing, and one game never runs it twice.
  /// Fields and one announcement only; the layer itself is drawn by [build].
  void _syncEntrance() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null) {
      return;
    }
    if (room.state == RoomState.finished) {
      _endCardGameId = room.gameId ?? _endCardGameId;
      return;
    }
    if (room.state == RoomState.lobby) {
      if (room.rematch != null) {
        _endCardGameId = controller.lastFinished?.gameId ?? _endCardGameId;
      }
      return;
    }
    if (room.state != RoomState.playing || room.seats.length < 2) {
      return;
    }
    final String? gameId = room.gameId;
    bool arriving = false;
    if (_entranceFromLobby) {
      _entranceFromLobby = false;
      arriving = gameId == null || gameId != _entranceGameId;
    }
    if (!arriving &&
        _endCardGameId != null &&
        gameId != null &&
        gameId != _endCardGameId &&
        gameId != _entranceGameId) {
      arriving = true;
    }
    if (!arriving) {
      return;
    }
    _entranceGameId = gameId;
    _endCardGameId = null;
    _entranceSerial += 1;
    _entranceShowing = !MediaQuery.disableAnimationsOf(context);
    _announce(AppLocalizations.of(context).gameStartedLine);
    _announceSeatMoved(controller);
  }

  /// C-592 D2. The arrival of a game for a player the server re-seated: the
  /// new colour is told once in words and shown in the notice slot. A move
  /// with no arrival shows nothing and keeps [RoomController.seatMovedFrom]
  /// until the next one.
  void _announceSeatMoved(RoomController controller) {
    final int? from = controller.seatMovedFrom;
    final int? seat = controller.seat;
    if (from == null ||
        seat == null ||
        from == seat ||
        !kSeatColourWords.containsKey(seat)) {
      return;
    }
    _seatMovedTimer?.cancel();
    _seatMovedNoticeSeat = seat;
    _seatMovedTimer = Timer(kSeatMovedHold, _dropSeatMoved);
    _announce(
      AppLocalizations.of(context).gameSeatMoved(kSeatColourWords[seat]!),
    );
    controller.clearSeatMoved();
  }

  void _dropSeatMoved() {
    _seatMovedTimer?.cancel();
    _seatMovedTimer = null;
    if (!mounted || _seatMovedNoticeSeat == null) {
      return;
    }
    setState(() {
      _seatMovedNoticeSeat = null;
    });
  }

  void _onEntranceDone() {
    if (!mounted || !_entranceShowing) {
      return;
    }
    setState(() {
      _entranceShowing = false;
    });
  }

  /// The end card is on screen with the connection up, same condition as the
  /// body [build] draws for a connected room (an offline, gone or held card
  /// is not this).
  bool _endCardOnScreen() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null ||
        controller.phase != RoomPhase.connected ||
        controller.updateRequired ||
        _seatRefused) {
      return false;
    }
    if (room.state == RoomState.finished) {
      return !(_isEndHeld && room.seats.length >= 2);
    }
    return room.state == RoomState.lobby && room.rematch != null;
  }

  /// C-554 D4. While the end card is up, a change another seat or the server
  /// makes to what it says is also said aloud: a rematch asked for by someone
  /// else, a seat leaving (or everyone), the host role passing to me. Each
  /// build is compared with the one before it; the state the card first
  /// appears in, my own actions, and an offline or gone card announce
  /// nothing. No haptic and no sound (the vocabulary waits on card 0fa8).
  void _syncEndCardAnnouncements() {
    if (!_endCardOnScreen()) {
      _endSeen = null;
      return;
    }
    final RoomController controller = widget.controller;
    final RoomSnapshot room = controller.room!;
    final _EndDepartures departures = _departuresOf(controller, room);
    final _EndCardSeen seen = _EndCardSeen(
      rematchOpen: room.rematch != null,
      departedSeats: departures.seats,
      departedNames: departures.names,
      everyoneLeft: departures.everyoneLeft,
      isHost: controller.isHost,
    );
    final _EndCardSeen? before = _endSeen;
    _endSeen = seen;
    if (before == null) {
      return;
    }
    final AppLocalizations loc = AppLocalizations.of(context);
    final RematchState? rematch = room.rematch;
    if (!before.rematchOpen &&
        rematch != null &&
        rematch.by != controller.seat) {
      final String? byName = _rematchByNameOf(
        context,
        room,
        _finishedOf(controller, room),
      );
      // The card hides its ask line when the asker has gone or cannot be
      // named; there is then nothing to say.
      if (!departures.rematchByDeparted && byName != null) {
        _announce(loc.endRematchAsk(byName));
      }
    }
    if (seen.everyoneLeft && !before.everyoneLeft) {
      _announce(loc.endEveryoneLeft);
    } else {
      // Compared by seat: the labels can change with the locale (a duplicate
      // name is numbered differently) and the names are only the spoken text.
      final List<String> joined = <String>[
        for (int i = 0; i < seen.departedSeats.length; i++)
          if (!before.departedSeats.contains(seen.departedSeats[i]))
            seen.departedNames[i],
      ];
      if (joined.isNotEmpty) {
        final String separator =
            Localizations.localeOf(context).languageCode == 'ar' ? '، ' : ', ';
        _announce(loc.endLeft(joined.join(separator)));
      }
    }
    if (!before.isHost && seen.isHost) {
      _announce(loc.endHostNow);
    }
  }

  void _onControllerChanged() {
    final RoomController controller = widget.controller;
    _latchSeatLoss();
    // C-708 (PROTOCOL 33 item 8): the host removed this seat from the game.
    // The table goes home at once, where the lobby kick's own notice (and
    // the ban, when the frame carried one) is shown; no connection-lost card
    // and no resume come first.
    if (controller.wasKicked && !_removedLeaveHandled) {
      _ownKickRetireTimer?.cancel();
      _ownKickRetireTimer = null;
      _removedLeaveHandled = true;
      _clearSafeCue();
      _leaveGameRoute(GameScreenResult.removed);
    }
    // The server sends my own seat's kick retire first and `kicked` right
    // after it; the retire is final whatever `seq` gap it came with (the
    // controller sends no `resume` for it). Waiting a moment lets `kicked`
    // carry the table home with its notice and ban; without it the table
    // still goes home, as a removed seat.
    final ({int seat, String reason})? retirement = controller.lastRetirement;
    if (!_removedLeaveHandled &&
        _ownKickRetireTimer == null &&
        retirement != null &&
        retirement.reason == 'kicked' &&
        retirement.seat == controller.seat) {
      _ownKickRetireTimer = Timer(_ownKickRetireWait, () {
        _ownKickRetireTimer = null;
        if (!mounted || _removedLeaveHandled) {
          return;
        }
        _removedLeaveHandled = true;
        _clearSafeCue();
        _leaveGameRoute(GameScreenResult.removed);
      });
    }
    // C-540 D3 item 3: the link dropped under an open sheet. The
    // connection-lost card brings its own Leave. A route that is already
    // leaving has nothing to show it for (D5).
    if (_lastPhase == RoomPhase.connected &&
        controller.phase != RoomPhase.connected &&
        !_leaving) {
      _closeOwnSheets();
    }
    _lastPhase = controller.phase;
    if (controller.phase == RoomPhase.failed ||
        controller.phase == RoomPhase.closed) {
      _travelCount = 0;
    }
    // C-468 D5: resync notifies with hasDesynced before the snapshot.
    if (controller.hasDesynced) {
      _removeGloat();
      _clearChatBubbles();
    }
    _notePlayingGame();
    _forgetChangedOccupants();
    _dropTypedLinesWithoutControls();
    if (controller.phase != RoomPhase.connected) {
      _dropWhatTheLinkArmed();
    }
    if (controller.phase != RoomPhase.connected ||
        !(controller.room?.turn?.offer ?? false)) {
      _offerAnswered = false;
    }
    // Throws first. A resync clears the remembered faces, and the sync
    // below records the holder's `turn.value` again (C-465 D2).
    _syncOpponentThrows();
    _syncSeatFaceMemory();
    _syncEntrance();
    _syncEndCardAnnouncements();
    _syncKickSheet();
    _syncVoice();
    setState(() {
      _syncCountdown();
      _releaseMoveGuard();
      _syncAutoMove();
      _syncRollWait();
    });
    _syncConnectionLostAnnouncement();
    _syncUpdateRequiredAnnouncement();
    _maybeFetchGameLog();
    if (_roomGoneWhilePlaying && !_roomGonePopHandled) {
      _roomGonePopHandled = true;
      _clearSafeCue();
      _leaveGameRoute(GameScreenResult.gameGone);
    }
    _leaveIfSeatRefused();
  }

  /// C-540 D1: the server refused this seat's token (a resume, a reconnect
  /// or a reconnect-and-rematch, PROTOCOL 16.4, 16.9, section 18 rule 3), so
  /// the seat is gone whatever the room held. The 4004 takeover carries no
  /// error code and is not this.
  ///
  /// C-637 D5: latched for the life of this State (see [_latchSeatLoss]), so
  /// Home's `leave()` moving the phase on to closed during the pop does not
  /// bring the live table back.
  bool get _seatRefused => _seatRefusedLatched || _seatRefusedNow;

  bool get _seatRefusedNow =>
      widget.controller.phase == RoomPhase.failed &&
      widget.controller.errorCode == 'BAD_SEAT_TOKEN';

  /// C-540 D1: leaves once, latched with the `player_left` naming me, since
  /// both mean the same thing to Home: removed.
  void _leaveIfSeatRefused() {
    if (!_seatRefused || _removedLeaveHandled) {
      return;
    }
    _removedLeaveHandled = true;
    _clearSafeCue();
    _leaveGameRoute(GameScreenResult.removed);
  }

  /// C-540 D5. Latches [_leaving], remembering whether the connection-lost
  /// card was already the body the player was looking at.
  void _latchLeaving() {
    if (_leaving) {
      return;
    }
    _lostCardUpAtLeave = _wouldShowConnectionLostBody();
    _offlineEndCardUpAtLeave = _isOfflineEndCardNow();
    _leaving = true;
  }

  /// C-544 D1: the end card is drawn in its offline variant right now, same
  /// condition as [build] (C-316 rule 4).
  bool _isOfflineEndCardNow() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final bool isOffline =
        controller.phase == RoomPhase.failed ||
        controller.phase == RoomPhase.closed ||
        controller.phase == RoomPhase.connecting;
    return isOffline &&
        !_seatTakenOver &&
        !controller.updateRequired &&
        room != null &&
        ((room.state == RoomState.finished && !_isEndHeld) ||
            (room.state == RoomState.lobby && controller.lastFinished != null));
  }

  /// Order 743: the rematch lobby is closing in its last minutes and nothing
  /// else owns the body.
  bool _showsRematchClosingBanner(
    RoomController controller,
    RoomSnapshot? room,
  ) {
    return room != null &&
        room.state == RoomState.lobby &&
        room.rematch != null &&
        controller.lobbyClosesAt != null &&
        !controller.lobbyTimedOut &&
        !controller.updateRequired &&
        !_seatRefused;
  }

  /// Order 743: same wiring as the lobby's own new-room action.
  void _leaveToNewRoom() {
    final bool open = widget.controller.room?.open ?? false;
    _leaveGameRoute(
      open ? GameScreenResult.lobbyNewOpenRoom : GameScreenResult.lobbyNewRoom,
    );
  }

  void _leaveToJoinAnother() {
    _leaveGameRoute(GameScreenResult.lobbyJoinAnother);
  }

  /// A1.1: hands [result] to Home whatever sits above this route. A bare pop
  /// would close the leave confirm, the quick chat or the face picker instead
  /// and strand the player on the dimmed table, so everything above this
  /// route is dismissed first and this route itself is what leaves.
  void _leaveGameRoute(GameScreenResult result) {
    final NavigatorState navigator = Navigator.of(context);
    final Route<dynamic> route = ModalRoute.of(context)!;
    if (!route.isActive) {
      return;
    }
    _latchLeaving();
    if (!route.isCurrent) {
      navigator.popUntil((Route<dynamic> r) => r == route);
    }
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      navigator.removeRoute(route, result);
    }
  }

  /// C-442 D6: the connection is no longer `connected`, so nothing this
  /// screen armed from a frame under it may fire after it. Every landing
  /// cue still waiting for a token to land, the safe-landing pill still
  /// waiting for the same, and the bookkeeping of walks still in flight are
  /// dropped; the snapshot that follows draws every token at truth (C-252
  /// rule 2) and the gap is neither replayed nor felt (C-293 rule 3). A cue
  /// already played stays played, and a pill already up runs out as it
  /// always did. The held `game_over` cues are not dropped: the screen did
  /// receive that frame.
  void _dropWhatTheLinkArmed() {
    // C-657: the table the gate was waiting on is stale; the snapshot that
    // answers the reconnect decides what happens next (G6).
    _closeGate();
    _captureLegs.clear();
    _cancelFlights();
    _dropPendingLandingCues();
    // C-468 D5: a resync or a dropped link does not carry a gloat across.
    _removeGloat();
    _clearChatBubbles();
    _safeCueEpoch++;
    _safeCueLandingsToIgnore = 0;
    _dropPendingSafeCue();
    _travelCount = 0;
    _travellingLegs.clear();
  }

  /// C-377 D3: a throw for every `(k, face)` appended to `recentRolls`
  /// since the last snapshot this screen saw, when that roll belongs to
  /// another seat. The list the screen mounted with is the baseline, so
  /// it never throws. A list that is not an append (resync, new game)
  /// replaces the baseline and drops anything still in flight (A6).
  void _syncOpponentThrows() {
    final RoomSnapshot? room = widget.controller.room;
    final List<(int k, int face)> next = List<(int k, int face)>.of(
      room?.recentRolls ?? const <(int k, int face)>[],
    );
    final List<(int k, int face)>? added = _appendedRolls(_seenRolls, next);
    if (added == null) {
      _activeThrow = null;
      _throwQueue.clear();
      _throwHurry = false;
      _throwConcealsFace = false;
      _seenRolls = next;
      // C-589 D2: the throw a pending dead end waited for is gone.
      _dropPendingWatchDead();
      // C-465 D2: a resync forgets every face this screen had remembered.
      _rememberedSeatFaces.clear();
      // C-468 D5: a room snapshot whose recentRolls is not an append
      // (C-465 A6) is a resync too. The gloat that is up, and any still
      // waiting for its landing, go, and the captured seat's sound with them.
      _removeGloat();
      _clearChatBubbles();
      return;
    }
    _seenRolls = next;
    if (added.isEmpty) {
      return;
    }
    final int? turnSeat = room?.turn?.seat;
    final int? mySeat = widget.controller.seat;
    if (turnSeat == null || turnSeat == mySeat) {
      return;
    }
    for (final (int k, int face) in added) {
      // C-465 D2: a face outside 1..6 is not a throw. Queuing it would
      // build a thrown die, play die_land and remember the face.
      // restingRotationFor refuses that face. The seat die stays idle.
      if (face < 1 || face > 6) {
        continue;
      }
      _throwQueue.add(_QueuedThrow(k: k, seat: turnSeat, face: face));
    }
    _startNextThrow();
  }

  /// Starts the head of the queue when nothing is in flight. A throw
  /// already running is left to finish; a non-empty queue behind it is
  /// the D5 hurry.
  void _startNextThrow() {
    if (_activeThrow != null) {
      if (_throwQueue.isNotEmpty) {
        _throwHurry = true;
      }
      return;
    }
    if (_throwQueue.isEmpty) {
      _throwHurry = false;
      _throwConcealsFace = false;
      return;
    }
    _activeThrow = _throwQueue.removeAt(0);
    _throwHurry = _throwQueue.isNotEmpty;
    // D8 lands on the first frame, so the die under the board shows the
    // face in that same frame (D2). With motion on, the face stays hidden
    // until the tumble ends. Reduced motion has already landed, so the
    // face enters memory here (C-465 D2).
    _throwConcealsFace = !MediaQuery.disableAnimationsOf(context);
    if (!_throwConcealsFace) {
      final _QueuedThrow landed = _activeThrow!;
      _rememberedSeatFaces[landed.seat] = landed.face;
      // C-468 D4: reduced motion has already landed, so the sound is now.
      _playDieLandOnce(landed);
      _armPendingWatchDead(landed.seat, rebuild: false);
    }
  }

  /// C-377 D5: `moved` or `turn_passed` while a throw is up. The widget
  /// shortens whatever is left of the tumble, and the rest, to [kThrowFast].
  void _hurryActiveThrow() {
    if (_activeThrow == null || _throwHurry) {
      return;
    }
    _throwHurry = true;
    if (mounted) {
      setState(() {});
    }
  }

  void _clearThrows() {
    _activeThrow = null;
    _throwQueue.clear();
    _throwHurry = false;
    _throwConcealsFace = false;
    _dropPendingWatchDead();
    _seenRolls = List<(int k, int face)>.of(
      widget.controller.room?.recentRolls ?? const <(int k, int face)>[],
    );
    _rememberedSeatFaces.clear();
    _faceMemoryTurnSeat = null;
  }

  /// C-465 D2. While another seat holds the turn, remember `turn.value`
  /// once no throw of that seat is queued or still up. The throw itself
  /// writes the face when it lands, never when it is queued. When that
  /// seat's turn begins, drop the face kept from the previous one first,
  /// so a turn that never rolls goes back to the idle pose. The rolls
  /// this screen mounted with are the baseline, same as the throws: they
  /// are not faces this screen saw arrive.
  void _syncSeatFaceMemory() {
    final int? mySeat = widget.controller.seat;
    final TurnState? turn = widget.controller.room?.turn;
    if (turn == null) {
      _faceMemoryTurnSeat = null;
      return;
    }
    if (mySeat != null &&
        turn.seat != mySeat &&
        _faceMemoryTurnSeat != turn.seat) {
      _rememberedSeatFaces.remove(turn.seat);
    }
    _faceMemoryTurnSeat = turn.seat;
    final int? value = turn.value;
    if (mySeat == null || turn.seat == mySeat || value == null) {
      return;
    }
    if (_seatThrowPending(turn.seat)) {
      return;
    }
    _rememberedSeatFaces[turn.seat] = value;
  }

  /// A throw of [seat] is waiting in the queue or is the one in flight,
  /// in any phase (C-465 D2).
  bool _seatThrowPending(int seat) {
    final _QueuedThrow? active = _activeThrow;
    if (active != null && active.seat == seat) {
      return true;
    }
    for (final _QueuedThrow waiting in _throwQueue) {
      if (waiting.seat == seat) {
        return true;
      }
    }
    return false;
  }

  /// C-465 D2, D3. The seat die stays off while [seat]'s throw is queued
  /// or still tumbling, so a result is not on the board before the throw
  /// has flown. From the moment the throw in flight leaves the tumble
  /// the seat die is drawn under it, even when a successor is queued.
  bool _seatDieHeldBack(int seat) {
    final _QueuedThrow? active = _activeThrow;
    if (active != null && active.seat == seat && _throwConcealsFace) {
      return true;
    }
    final bool landedHere =
        active != null && active.seat == seat && !_throwConcealsFace;
    if (landedHere) {
      return false;
    }
    for (final _QueuedThrow waiting in _throwQueue) {
      if (waiting.seat == seat) {
        return true;
      }
    }
    return false;
  }

  void _onThrowPhase(ThrownDiePhase phase) {
    final bool conceal = phase == ThrownDiePhase.tumble;
    if (conceal == _throwConcealsFace || !mounted) {
      return;
    }
    _QueuedThrow? landed;
    setState(() {
      _throwConcealsFace = conceal;
      // Leaving the tumble is the landing. The face enters memory here,
      // not when the throw was queued (C-465 D2).
      if (!conceal) {
        landed = _activeThrow;
        if (landed != null) {
          _rememberedSeatFaces[landed!.seat] = landed!.face;
        }
      }
    });
    // C-468 D4: once per throw, including a hurried one. The flag stops
    // a later rest-to-fade phase from playing it again.
    if (landed != null) {
      _playDieLandOnce(landed!);
      // C-589 D1: the landing is the moment a held watcher dead end arms.
      _armPendingWatchDead(landed!.seat, rebuild: true);
    }
  }

  void _onThrowDone() {
    if (!mounted) {
      return;
    }
    setState(() {
      final _QueuedThrow? done = _activeThrow;
      _activeThrow = null;
      if (done != null) {
        _rememberedSeatFaces[done.seat] = done.face;
        // Safety net: a throw that ends without a phase callback has landed.
        _armPendingWatchDead(done.seat, rebuild: false);
      }
      _throwConcealsFace = false;
      _throwHurry = false;
      _startNextThrow();
    });
  }

  /// The face under the board. With a seat of my own the throw never
  /// conceals or sets it (C-465 D1.2): [dieFace] is already that die's
  /// face. With no seat, C-377 D2 stands: while a throw is still
  /// travelling, none, and from the moment it lands, its own face.
  int? _boardDieFace(int? dieFace) {
    if (widget.controller.seat != null) {
      return dieFace;
    }
    final _QueuedThrow? active = _activeThrow;
    if (active == null) {
      return dieFace;
    }
    if (_throwConcealsFace) {
      return null;
    }
    return active.face;
  }

  /// C-465 D4: the seat the tray belongs to. The dead-faces hold wins,
  /// the same way [_rollTrayData] already lets it win over [turn].
  int? _rollRecordSeat(TurnState? turn) {
    if (_trayDeadFaces != null && _trayDeadFaces!.length >= 2) {
      return _trayDeadSeat;
    }
    return turn?.seat;
  }

  /// C-465 D2. One [SeatDie] per other seat in play. Empty when this
  /// screen has no seat of its own, which leaves the board unchanged.
  /// A seat whose throw is queued or still tumbling is left out: the
  /// thrown die is that die in flight, and the result is not drawn
  /// before the throw has flown.
  List<SeatDie> _seatDiceOf(RoomSnapshot room) {
    final int? mySeat = widget.controller.seat;
    if (mySeat == null) {
      return const <SeatDie>[];
    }
    final TurnState? turn = room.turn;
    final _QueuedThrow? active = _activeThrow;
    final List<SeatDie> dice = <SeatDie>[];
    for (final int seat in _seatsInPlayOf(room)) {
      if (seat == mySeat || _seatDieHeldBack(seat)) {
        continue;
      }
      // C-571 D2: a finished room leaves no seat die live.
      // C-657 G2, G4: the opponent's die takes the turn's look at the gate.
      final bool holdsTurn =
          !_roomIsFinished(room) &&
          turn != null &&
          turn.seat == seat &&
          !_gateShutFor(turn);
      final int? face;
      if (_watchDeadSingle &&
          _watchDeadSeat == seat &&
          _watchDeadFace != null) {
        face = _watchDeadFace;
      } else if (active != null && active.seat == seat) {
        face = active.face;
      } else if (turn != null && turn.seat == seat) {
        face = turn.value;
      } else {
        face = _rememberedSeatFaces[seat];
      }
      dice.add(
        SeatDie(
          seat: seat,
          face: face,
          active: holdsTurn,
          dead: _watchDeadSingle && _watchDeadSeat == seat,
        ),
      );
    }
    return dice;
  }

  Widget? _thrownDieOverlay(int? mySeat) {
    final _QueuedThrow? active = _activeThrow;
    if (active == null) {
      return null;
    }
    return BoardThrownDie(
      key: ValueKey<int>(active.k),
      seat: active.seat,
      face: active.face,
      mySeat: mySeat,
      hurry: _throwHurry,
      successorWaiting: _throwQueue.isNotEmpty,
      onPhase: _onThrowPhase,
      onDone: _onThrowDone,
    );
  }

  /// C-337 rule 3: announces [AppLocalizations.lobbyConnectionLost] once
  /// each time this screen enters the connection-lost body -- either the
  /// stale-table overlay or the no-room card, [_connectionLostBody]'s own
  /// two call sites in [build] -- and clears the guard the moment the body
  /// stops showing, so the next drop is announced again. Never on a
  /// rebuild while it stays up.
  void _syncConnectionLostAnnouncement() {
    final bool showing = _isShowingConnectionLostBody();
    if (!showing) {
      _announcedConnectionLost = false;
      return;
    }
    if (_announcedConnectionLost) {
      return;
    }
    _announcedConnectionLost = true;
    final AppLocalizations loc = AppLocalizations.of(context);
    _announce(_seatTakenOver ? loc.seatMovedLine : loc.lobbyConnectionLost);
  }

  /// Section 27 rule 6: the first time the controller says the server refused
  /// this build, closes the sheets this screen opened (the leave confirm, the
  /// quick messages, the fair hint), the way `yourTurn` does, so the card is
  /// the only thing on screen, and speaks the card's title once. The card
  /// itself is [UpdateRequiredView]; it has no cue, so this line is all a
  /// player who is not looking at the screen gets.
  void _syncUpdateRequiredAnnouncement() {
    if (_announcedUpdateRequired || !widget.controller.updateRequired) {
      return;
    }
    _announcedUpdateRequired = true;
    _closeOwnSheets();
    _announce(AppLocalizations.of(context).updateRequiredTitle);
  }

  /// True once the update card's title has been spoken on this screen.
  bool _announcedUpdateRequired = false;

  /// C-529 D3: the server answered NO_SUCH_ROOM for a room this screen held
  /// as PLAYING. Nobody can finish that game, so it is not drawn as an end
  /// card: the route goes home with [GameScreenResult.gameGone]. FINISHED and
  /// rematch-LOBBY rooms keep the gone end card (C-316 rule 4).
  ///
  /// C-637 D5: latched like [_seatRefused].
  bool get _roomGoneWhilePlaying =>
      _roomGoneLatched || _roomGoneWhilePlayingNow;

  bool get _roomGoneWhilePlayingNow {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    return controller.phase == RoomPhase.failed &&
        controller.errorCode == 'NO_SUCH_ROOM' &&
        room != null &&
        room.state == RoomState.playing;
  }

  /// C-637 D5: the seat moved to another phone, latched like [_seatRefused].
  bool get _seatTakenOver =>
      _seatTakenOverLatched || widget.controller.seatTakenOver;

  /// C-637 D5: the first build or controller change that sees a lost seat
  /// keeps it for the life of this State, never cleared. The route pops on a
  /// refused seat or a room gone mid-game and Home's `leave()` then moves the
  /// phase to closed while the exit transition is still drawing; without the
  /// latch the live table would come back for those frames.
  void _latchSeatLoss() {
    if (_seatRefusedNow) {
      _seatRefusedLatched = true;
    }
    if (_roomGoneWhilePlayingNow) {
      _roomGoneLatched = true;
    }
    if (widget.controller.seatTakenOver) {
      _seatTakenOverLatched = true;
    }
    if (widget.controller.wasKicked) {
      _kickedLatched = true;
    }
  }

  bool _seatRefusedLatched = false;
  bool _roomGoneLatched = false;
  bool _seatTakenOverLatched = false;
  bool _kickedLatched = false;

  /// C-637 D5: this phone no longer holds its seat: it moved to another
  /// phone, the server refused its token, the host removed it (C-708), or the
  /// room is gone under a game in play. A plain dropped connection is not this, the seat is still mine
  /// there (C-282, C-290). While it holds, nothing the table draws says this
  /// phone can act or that it is its turn.
  bool get _seatLost =>
      _seatTakenOver ||
      _seatRefused ||
      _roomGoneWhilePlaying ||
      _kickedLatched ||
      widget.controller.wasKicked;

  /// C-540 D5: a card that was not up when the route began to leave is not
  /// drawn for the rest of the exit, so the body the player last saw stays.
  bool get _lostCardSuppressed => _leaving && !_lostCardUpAtLeave;

  /// C-544 D1: the end card keeps the variant it had when the leave began.
  bool get _offlineEndCardSuppressed => _leaving && !_offlineEndCardUpAtLeave;

  bool _isShowingConnectionLostBody() =>
      _wouldShowConnectionLostBody() && !_lostCardSuppressed;

  /// Mirrors [build]'s own decision of when [_connectionLostBody] is the
  /// body drawn, without rebuilding the widget tree: the end card (a gone
  /// rematch, or an offline end card) always wins over it, same priority
  /// order as [build].
  bool _wouldShowConnectionLostBody() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;

    // C-540 D1: a refused seat has no card; the route is leaving. Section 27
    // rule 6: a refused build has the update card, not this one.
    if (_seatRefused || controller.updateRequired) {
      return false;
    }
    // Order 743: a lobby the server closed has its own card, never this one.
    if (controller.lobbyTimedOut) {
      return false;
    }

    final bool rematchGone =
        controller.phase == RoomPhase.failed &&
        controller.errorCode == 'NO_SUCH_ROOM' &&
        room != null;
    if (rematchGone || _roomGoneWhilePlaying) {
      return false;
    }

    final bool isOffline =
        controller.phase == RoomPhase.failed ||
        controller.phase == RoomPhase.closed ||
        controller.phase == RoomPhase.connecting;
    final bool isOfflineEndCard =
        isOffline &&
        room != null &&
        ((room.state == RoomState.finished && !_isEndHeld) ||
            (room.state == RoomState.lobby && controller.lastFinished != null));
    if (isOfflineEndCard) {
      // C-547 D3: a seat moved to another phone has no offline end card.
      return _seatTakenOver;
    }

    if (room != null && isOffline) {
      return true;
    }
    if (room == null) {
      return controller.phase == RoomPhase.failed ||
          controller.phase == RoomPhase.closed;
    }
    return false;
  }

  /// Tapping the die while it would roll: the `tap` cue now, start the
  /// tumble, send the intention. C-422 D2: the tap's acknowledgement plays
  /// through the feedback service, not a raw platform call outside it
  /// (C-236 rule 5's old contract), so the in-app haptics switch governs
  /// it; `yourTurn` and `canMove`/`noMove` for the roll that follows are
  /// played separately, from `_onFrame`, once the server's own `rolled`
  /// frame lands, or, with a `pre` in hand (C-708), once the die lands on the
  /// face it carries. C-426 D3: a die tap always reaches this point exactly
  /// when it is going to send `roll` (the caller only wires `onTap` here
  /// while `rollEnabled`), so this is one of the notice's own three
  /// clearing events for my own seat.
  void _onDieTap() {
    if (_isEndHeld || _myTimeUp) {
      return;
    }
    final TurnState? turn = widget.controller.room?.turn;
    if (turn == null) {
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    _rollNoAnswerTimer?.cancel();
    setState(() {
      _rollWaitK = turn.k;
      _rollNoAnswer = false;
      _timerPlayedMineVisible = false;
    });
    _rollNoAnswerTimer = Timer(_rollNoAnswerDelay, _onRollNoAnswer);
    // C-708 (section 35 item 5): with a `pre` in hand the die lands on its
    // face after the same tumble a thrown die takes, whatever the line does;
    // reduced motion lands it at once. Without one this is unused and the
    // die waits for `rolled` as before.
    widget.controller.roll(
      landAfter: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kThrowTumble,
    );
  }

  /// Clears the tumble the moment any of the three things that end it (a
  /// fresh roll for my seat, the turn no longer being mine) shows up in a
  /// new snapshot. The 4s no-answer route clears it itself, in
  /// [_onRollNoAnswer], since nothing about the snapshot changes there.
  void _syncRollWait() {
    final RoomController controller = widget.controller;
    // C-442 D1: the 4 s timer and the tumble were armed under a connection
    // that has since left `connected`; the reconnecting card owns that
    // state. The no-answer line itself is shown only while the room shows
    // my seat's turn in await_roll over a live link, so it goes the moment
    // anything else is true, however it got there.
    if (controller.phase != RoomPhase.connected) {
      _rollNoAnswerTimer?.cancel();
      _rollNoAnswerTimer = null;
      _rollWaitK = null;
      _rollNoAnswer = false;
      return;
    }
    if (_rollNoAnswer && !_myRollIsAwaited()) {
      _rollNoAnswer = false;
    }
    final int? waitK = _rollWaitK;
    if (waitK == null) {
      return;
    }
    final TurnState? turn = controller.room?.turn;
    final bool stillMine = turn != null && turn.seat == controller.seat;
    final bool resultArrived =
        stillMine && turn.k > waitK && turn.value != null;
    if (!stillMine || resultArrived) {
      _rollNoAnswerTimer?.cancel();
      _rollNoAnswerTimer = null;
      _rollWaitK = null;
    }
  }

  /// C-442 D1: true when the room shows my seat's turn in await_roll and the
  /// connection is `connected`: the only state in which "Tap the die again"
  /// is something the player can do.
  bool _myRollIsAwaited() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final TurnState? turn = room?.turn;
    return controller.phase == RoomPhase.connected &&
        room != null &&
        room.state == RoomState.playing &&
        turn != null &&
        turn.seat == controller.seat &&
        turn.phase == TurnPhase.awaitRoll;
  }

  /// 4 seconds after a rolling tap with no new roll result: stop the
  /// tumble, show the last known face, and show the no-answer line until
  /// the next tap. A dropped connection is handled by rule 1 in [build]
  /// instead, so this only needs to guard against firing into a screen
  /// that has already moved past the playing body.
  void _onRollNoAnswer() {
    if (!mounted) {
      return;
    }
    if (!_myRollIsAwaited()) {
      setState(() {
        _rollWaitK = null;
        _rollNoAnswer = false;
      });
      return;
    }
    setState(() {
      _rollWaitK = null;
      _rollNoAnswer = true;
    });
    // C-337 rule 3: the die's no-answer line, spoken once each time it
    // appears. This is the only place `_rollNoAnswer` turns true, so
    // nothing else can make it appear a second time without another trip
    // through here.
    _announce(AppLocalizations.of(context).gameRollNoAnswer);
  }

  /// True when this seat is awaiting a move and the server named exactly
  /// one legal token to spend. The hold is a screen convenience on top of
  /// that already-authoritative list, not a second legality check.
  ///
  /// K8 (order 365, C-362 Part B): under the roll queue (`legalByFace`
  /// non-null) the test is on `legalByFace` instead -- exactly one queued
  /// face with a legal move, and that face legal for exactly one token.
  /// Without the queue (`legalByFace` null), today's rule is unchanged.
  bool _isUniqueLegalAwaitMove() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final TurnState? turn = room?.turn;
    if (room == null ||
        room.state != RoomState.playing ||
        turn == null ||
        turn.seat != controller.seat ||
        turn.phase != TurnPhase.awaitMove) {
      return false;
    }
    // PROTOCOL 30 rule 2: an offer is answered by the player, taking or
    // declining; one releasable piece is not moved on its own.
    if (turn.offer) {
      return false;
    }
    final List<FaceLegal>? legalByFace = turn.legalByFace;
    if (legalByFace != null) {
      return legalByFace.length == 1 && legalByFace.single.tokens.length == 1;
    }
    return turn.legal != null && turn.legal!.length == 1;
  }

  /// Arms the 1.5s unique-legal hold once per await_move decision (this
  /// seat, `turn.k`, and the queue), or drops a pending hold when the turn
  /// is no longer that unique-legal awaitMove. A new queue under the same
  /// k is a new decision and arms again. Once armed, the decision stays
  /// handled, so a move the server refused is not sent again by the hold.
  /// A tap still goes through [_sendMove]. The board draws the held
  /// token's glow itself from `autoMoveToken`; there is no Undo to
  /// announce alongside it any more.
  void _syncAutoMove() {
    // C-442 D3: the game does not move by itself while the link is down.
    // The pending hold goes, and the latch for this decision is released
    // with it: the only way back to `connected` is a snapshot, and the
    // decision is then taken afresh from the turn that snapshot shows. A
    // decision the server refused over a live link stays latched below.
    // C-637 D5: a lost seat sends nothing, whatever phase the controller
    // still reports.
    if (widget.controller.phase != RoomPhase.connected || _seatLost) {
      _autoMoveHandledK = null;
      _autoMoveHandledQueue = null;
      _clearPendingHold();
      return;
    }
    // C-660 M4: no hold starts for a turn that has not begun. The latch goes
    // too, so the decision is taken afresh at the opening.
    if (_turnNotBegun(widget.controller.room)) {
      _autoMoveHandledK = null;
      _autoMoveHandledQueue = null;
      _clearPendingHold();
      return;
    }
    final TurnState? turnNow = widget.controller.room?.turn;
    final bool stillArmed = _sameMoveDecision(
      turnNow,
      _autoMoveHandledK,
      _autoMoveHandledQueue,
    );
    if (!stillArmed) {
      _autoMoveHandledK = null;
      _autoMoveHandledQueue = null;
    }
    if (_isEndHeld || _myTimeUp || !_isUniqueLegalAwaitMove()) {
      _clearPendingHold();
      return;
    }
    final TurnState turn = turnNow!;
    if (stillArmed) {
      return;
    }
    _autoMoveHandledK = turn.k;
    _autoMoveHandledQueue = List<int>.from(turn.queue);
    final List<FaceLegal>? legalByFace = turn.legalByFace;
    if (legalByFace != null) {
      _pendingAutoMoveToken = legalByFace.single.tokens.single;
      _pendingAutoMoveFace = legalByFace.single.face;
    } else {
      _pendingAutoMoveToken = turn.legal!.single;
      _pendingAutoMoveFace = null;
    }
    final AppLocalizations loc = AppLocalizations.of(context);
    // C-417 D5: arming says the token will move by itself, not merely
    // which token it is -- the commit announcement below still names the
    // token alone, since by then it already has.
    _announceAutoMove(loc.announceAutoMoveArmed(_pendingAutoMoveToken! + 1));
    // C-408 D7: the glow this hold counts down is board.dart's own D2,
    // which the board does not draw until the held token's disc reaches
    // its truth. A `moved` frame already in hand for this very token may
    // still be travelling there (this very `turn` frame is often the one
    // right after that `moved`); if so, the clock starts only once that
    // walk lands or is snapped away, in `_onBoardMoveLanded` or
    // `_onBoardTravelReset`, not here. Not walking: start now, as before
    // D7 ever existed.
    if (_isTravelling(turn.seat, _pendingAutoMoveToken!)) {
      _autoMoveTimer?.cancel();
      _autoMoveTimer = null;
      _autoMoveAwaitingWalk = true;
      _armAutoMoveCeiling(turn.seat, _pendingAutoMoveToken!);
    } else {
      _startAutoMoveTimer();
    }
  }

  /// C-408 D8: the ceiling on a wait for a walk that never lands or
  /// snaps, computed once, the moment the wait starts, from every leg
  /// this screen has counted so far, across every seat --
  /// `_travellingLegs`'s own values summed. Each counted leg is charged
  /// the worst a leg the board really plays can cost: six steps (the
  /// longest a single face can walk) plus one capture flight, at the
  /// step and flight durations in force (`MediaQuery.disableAnimationsOf`,
  /// read the way board.dart reads it), plus a flat 250 ms. Every walk
  /// the board really plays lands well inside that, so D7 is unchanged
  /// for it; only a leg the board never lands or snaps ever reaches this
  /// timer's fire.
  void _armAutoMoveCeiling(int seat, int token) {
    _autoMoveCeilingTimer?.cancel();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    final Duration step = reduced
        ? kTokenStepDurationReduced
        : kTokenStepDuration;
    final Duration flight = reduced
        ? kCaptureFlightDurationReduced
        : kCaptureFlightDuration;
    final int legs = _travellingLegs.values.fold<int>(
      0,
      (int sum, int count) => sum + count,
    );
    final Duration perLeg = step * 6 + flight;
    final Duration ceiling = perLeg * legs + const Duration(milliseconds: 250);
    _autoMoveCeilingTimer = Timer(
      ceiling,
      () => _onAutoMoveCeiling(seat, token),
    );
  }

  /// C-408 D8: the ceiling fired while the hold was still waiting for
  /// this token's walk. Drop the bookkeeping for that one token (the
  /// leg the board never landed or snapped) and start the 1500 ms hold
  /// now, exactly as a real landing or snap would have.
  void _onAutoMoveCeiling(int seat, int token) {
    _autoMoveCeilingTimer = null;
    if (!_autoMoveAwaitingWalk ||
        seat != widget.controller.seat ||
        token != _pendingAutoMoveToken) {
      return;
    }
    _travellingLegs.remove(_travelKey(seat, token));
    _startAutoMoveTimer();
  }

  static String _travelKey(int seat, int token) => '$seat-$token';

  /// True while a `moved` frame's travel for (seat, token) has reached
  /// this screen but not yet been seen to land or snap. C-408 D7's only
  /// source for "is the held token still walking".
  bool _isTravelling(int seat, int token) =>
      (_travellingLegs[_travelKey(seat, token)] ?? 0) > 0;

  void _markLegTravelling(int seat, int token) {
    final String key = _travelKey(seat, token);
    _travellingLegs[key] = (_travellingLegs[key] ?? 0) + 1;
  }

  /// One queued leg of (seat, token) has landed. Contract C-408 D6: a
  /// second leg queued behind the first keeps the disc travelling past
  /// this same landing, so the count only reaches zero -- "not walking"
  /// again -- once every leg this screen has seen for that token has.
  void _markLegLanded(int seat, int token) {
    final String key = _travelKey(seat, token);
    final int count = _travellingLegs[key] ?? 0;
    if (count <= 1) {
      _travellingLegs.remove(key);
    } else {
      _travellingLegs[key] = count - 1;
    }
  }

  /// C-408 D7: a leg of (seat, token) has just landed; if the held hold
  /// was waiting on exactly this token's walk, and no further leg of it
  /// is still travelling, start the 1500 ms clock now.
  void _maybeStartAutoMoveAfterWalk(int seat, int token) {
    if (!_autoMoveAwaitingWalk ||
        seat != widget.controller.seat ||
        token != _pendingAutoMoveToken ||
        _isTravelling(seat, token)) {
      return;
    }
    _startAutoMoveTimer();
  }

  void _startAutoMoveTimer() {
    _autoMoveAwaitingWalk = false;
    _autoMoveCeilingTimer?.cancel();
    _autoMoveCeilingTimer = null;
    _autoMoveTimer?.cancel();
    _autoMoveTimer = Timer(kAutoMoveHold, _commitPendingAutoMove);
    _rebuildForAutoMoveBanner();
  }

  /// C-417 D4: the banner reads `_autoMoveTimer`, and the hold can start
  /// from a board callback (a walk landing, a snap, the C-408 ceiling)
  /// that does not rebuild this screen. Rebuild now, or right after the
  /// current frame when the callback arrives in the middle of one.
  void _rebuildForAutoMoveBanner() {
    if (!mounted) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
      return;
    }
    setState(() {});
  }

  void _clearPendingHold() {
    _autoMoveTimer?.cancel();
    _autoMoveTimer = null;
    _autoMoveCeilingTimer?.cancel();
    _autoMoveCeilingTimer = null;
    _pendingAutoMoveToken = null;
    _pendingAutoMoveFace = null;
    _autoMoveAwaitingWalk = false;
  }

  void _commitPendingAutoMove() {
    if (!mounted) {
      return;
    }
    final int? token = _pendingAutoMoveToken;
    final int? face = _pendingAutoMoveFace;
    final int? k = _autoMoveHandledK;
    final List<int>? armedQueue = _autoMoveHandledQueue;
    if (token == null || k == null) {
      return;
    }
    _autoMoveTimer = null;
    _pendingAutoMoveToken = null;
    _pendingAutoMoveFace = null;
    final TurnState? turn = widget.controller.room?.turn;
    if (_myTimeUp || !_sameMoveDecision(turn, k, armedQueue)) {
      setState(() {});
      return;
    }
    final AppLocalizations loc = AppLocalizations.of(context);
    _announceAutoMove(loc.gameTokenButton(token + 1));
    setState(() {});
    _sendMove(token, k, face: face);
  }

  /// The one path that actually calls `controller.move`: a tap on the board
  /// and the hold's own timer both end up here, and whichever reaches the
  /// current decision first is the only one that sends anything until that
  /// call finishes or the decision changes.
  ///
  /// K6 (order 365, C-362 Part B): `face` goes out only when the caller
  /// read it off a non-null `legalByFace`; `RoomController.move` itself
  /// only puts it on the wire when non-null (C-362 A6), so a server
  /// without the roll queue, where `face` is always null here, sends the
  /// byte-identical frame it always did.
  ///
  /// C-422 D3/D4: returns true exactly when this call put a move on the
  /// wire (passed every guard above), false otherwise. The caller on the
  /// tap path plays `FeedbackCue.tap` only on true; the hold's own commit
  /// never looks at the return value, since the player did not tap. Either
  /// way, a true return also set `_moveSentToken` to [token], which is
  /// what draws the lift -- the return value and the lift always agree on
  /// whether this call sent anything.
  bool _sendMove(int token, int k, {int? face}) {
    final TurnState? turn = widget.controller.room?.turn;
    // C-560 D3: a move sent at my time up is late by construction.
    // C-660 M4: a move for a turn that has not begun is not sent.
    if (_myTimeUp ||
        turn == null ||
        _gateShutFor(turn) ||
        turn.seat != widget.controller.seat ||
        turn.phase != TurnPhase.awaitMove ||
        turn.k != k) {
      return false;
    }
    if (_moveSentForK == k && _sameFaces(_moveSentForQueue, turn.queue)) {
      return false;
    }
    // One answer per offer: a decline already sent is not followed by a take.
    if (turn.offer) {
      if (_offerAnswered) {
        return false;
      }
      _offerAnswered = true;
    }
    final int serial = ++_moveSendSerial;
    _moveSentForK = k;
    _moveSentForQueue = List<int>.from(turn.queue);
    _moveGuardSerial = serial;
    _moveSentToken = token;
    // C-471 D4: a move sent by me takes the marker down. It is not shown
    // again in this game, even when the move was a different token.
    _shownHint = null;
    _startLocalWalk(token, k, face, turn);
    unawaited(
      widget.controller.move(token, face: face).whenComplete(() {
        _dropMoveGuardFor(serial);
        _reopenOfferIfPending();
      }),
    );
    return true;
  }

  /// C-742 L1: records the walk for a move just put on the wire. Nothing is
  /// predicted when the face is not known or the step would pass home.
  void _startLocalWalk(int token, int k, int? face, TurnState turn) {
    _localWalk = null;
    _ownWalkLanding = null;
    final int? spent =
        face ?? (turn.queue.length == 1 ? turn.queue.first : null);
    final RoomSnapshot? room = widget.controller.room;
    if (spent == null || room == null) {
      return;
    }
    final int seat = turn.seat;
    for (final SeatState seatState in room.seats) {
      if (seatState.seat != seat) {
        continue;
      }
      final int from = seatState.tokens[token];
      final int to = from == -1 ? 0 : from + spent;
      if (to > 57) {
        return;
      }
      _localWalk = (token: token, from: from, to: to, k: k);
      _ownWalkLanding = (token: token, to: to, landed: false);
      return;
    }
  }

  /// C-742 L2: the tokens the board draws. Truth, except the mover's token
  /// at its local destination while [_localWalk] still holds: the snapshot
  /// has that token on `from` and the turn is still the one it was sent for.
  Map<int, List<int>> _tokensForBoard(RoomSnapshot room) {
    final Map<int, List<int>> truth = _tokensOf(room);
    final walk = _localWalk;
    if (walk == null) {
      return truth;
    }
    final int? seat = widget.controller.seat;
    final List<int>? mine = seat == null ? null : truth[seat];
    if (seat == null ||
        mine == null ||
        mine[walk.token] != walk.from ||
        room.turn?.k != walk.k) {
      _localWalk = null;
      return truth;
    }
    return <int, List<int>>{
      ...truth,
      seat: <int>[
        for (var i = 0; i < mine.length; i++)
          i == walk.token ? walk.to : mine[i],
      ],
    };
  }

  /// A token tap is an explicit move: drop the hold silently, then let the
  /// tap send the same move the hold would have.
  void _cancelPendingHoldForManualMove() {
    if (_pendingAutoMoveToken == null) {
      return;
    }
    _clearPendingHold();
    setState(() {});
  }

  void _announceAutoMove(String message) {
    if (!mounted || message.isEmpty) {
      return;
    }
    SemanticsService.sendAnnouncement(
      View.of(context),
      message,
      Directionality.of(context),
    );
    _spokenLine.speak(message);
  }

  /// Restarts the countdown for the current turn, and arms or disarms the
  /// once-a-second tick that keeps it moving.
  ///
  /// Restarting happens only when the visible `(seat, deadlineMs, k)`
  /// triple actually changes. The same triple recurring across frames --
  /// several of RoomController's reducers carry the prior segment's
  /// `deadlineMs` forward unchanged on a frame that is not itself a fresh
  /// reading, per the doc comments at net/room_controller.dart's
  /// `_reduceMoved`, `_reduceTurnPassed` and `_reduceGameOver` -- is not
  /// a new reading and must not restart the clock or the display would
  /// jump back up while the real deadline keeps approaching underneath
  /// it. A genuinely new segment always changes at least one member of
  /// the triple: a different seat is now playing, a fresh `deadline_ms`
  /// arrived straight off the wire (`_reduceTurn`, `_reduceRolled`), or
  /// `turn.k` moved on even though the seat and a stale-looking
  /// `deadline_ms` happen to coincide with the segment before it -- the
  /// case a disconnect and resume can produce, since `k` is the one
  /// field the server always advances for a genuinely new turn and never
  /// replays.
  ///
  /// No timer runs while the room is not showing a playing board with a
  /// current turn, and none is armed for a turn whose deadline has
  /// already reached zero. The one already running is cancelled the
  /// instant its own tick counts down to nothing (see
  /// `_armCountdownTimer` below) -- requirement 4a: a countdown that
  /// keeps scheduling frames after zero never lets `pumpAndSettle`
  /// return, and both test/composed_play_test.dart and
  /// test/game_screen_test.dart drive a playing board through exactly
  /// that call. Since C-554 D1 the hourglass at zero turns on its own
  /// ticker, so a settle call on a board whose clock has run out does not
  /// return; the countdown itself still schedules nothing.
  void _syncCountdown() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final bool showingPlayingBody =
        room != null &&
        room.state == RoomState.playing &&
        room.seats.length >= 2;
    // C-637 D5b: a lost seat has no clock to run, and none is re-armed.
    final TurnState? turn = showingPlayingBody && !_seatLost ? room.turn : null;

    if (turn == null) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _countdownSeat = null;
      _countdownDeadlineMs = null;
      _countdownK = null;
      _countdownRemaining.value = 0;
      return;
    }

    if (turn.seat == _countdownSeat &&
        turn.deadlineMs == _countdownDeadlineMs &&
        turn.k == _countdownK) {
      return;
    }

    _countdownTimer?.cancel();
    _countdownSeat = turn.seat;
    _countdownDeadlineMs = turn.deadlineMs;
    _countdownK = turn.k;
    // Requirement 1: the whole seconds remaining, rounded up so a segment
    // that has not truly reached zero never reads as "0 seconds left" a
    // moment before it actually is.
    _countdownRemaining.value = turn.deadlineMs <= 0
        ? 0
        : (turn.deadlineMs + 999) ~/ 1000;
    // C-657 G2, G4: a seat whose turn is told but not begun has its ring
    // full and still; the timer is armed when the gate opens.
    _countdownTimer = _countdownRemaining.value > 0 && !_gateShutFor(turn)
        ? _armCountdownTimer()
        : null;
  }

  /// The once-a-second tick. Requirement 2: clamps at zero and never
  /// goes negative. Requirement 4a: the tick that brings the display to
  /// zero cancels itself, so nothing here ever schedules another frame
  /// once there is nothing left to count down.
  Timer _armCountdownTimer() {
    return Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      // C-632 D3: a tick that stays above zero moves the notifier alone,
      // which rebuilds the countdown block and nothing else. The tick that
      // reaches zero flips `_myTimeUp`, so it goes through the screen.
      if (_countdownRemaining.value > 1) {
        final int next = _countdownRemaining.value - 1;
        _countdownRemaining.value = next;
        _maybePlayTimerLow(next);
        return;
      }
      setState(() {
        _countdownRemaining.value = 0;
        _countdownTimer?.cancel();
        _countdownTimer = null;
        // C-560 D3: the zero is my time up when the turn is mine, and a
        // pending hold must not outlive it.
        _syncAutoMove();
      });
    });
  }

  /// X-A11Y-1: plays [FeedbackCue.timerLow] on my own turn as the clock hits
  /// the 10-second warning mark (on a normal turn) and the final three seconds
  /// (3, 2, 1; on a short 10-second away clock, only 3, 2, 1). Never plays
  /// for another seat, a spectator, a disconnected room, or a lost seat.
  void _maybePlayTimerLow(int remaining) {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final TurnState? turn = room?.turn;
    final int? mySeat = controller.seat;
    if (room == null ||
        turn == null ||
        mySeat == null ||
        room.state != RoomState.playing ||
        _seatLost ||
        controller.hasDesynced ||
        controller.phase != RoomPhase.connected ||
        turn.seat != mySeat ||
        _countdownSeat != mySeat ||
        _gateShutFor(turn)) {
      return;
    }
    final int? segmentMs = turn.segmentMs;
    final int budget = (segmentMs != null && segmentMs > 0)
        ? (segmentMs + 999) ~/ 1000
        : room.rules.turnSeconds;
    final bool shortClock = budget <= 10;
    final bool shouldPlay = shortClock
        ? (remaining == 3 || remaining == 2 || remaining == 1)
        : (remaining == 10 ||
              remaining == 3 ||
              remaining == 2 ||
              remaining == 1);
    if (!shouldPlay) {
      return;
    }
    _playCue(FeedbackScope.of(context), FeedbackCue.timerLow);
  }

  /// C-560. My time up: the playing body is showing, the turn is mine, the
  /// countdown is armed for exactly this `(seat, deadlineMs, k)` and has
  /// reached zero. The client gets to zero no earlier than the server's
  /// deadline, so a roll or move sent now is late by construction. Ends when
  /// a frame changes the triple (the countdown re-arms) or the turn stops
  /// being mine. Another seat's zero is not this.
  bool get _myTimeUp {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final TurnState? turn = room?.turn;
    final int? seat = controller.seat;
    return room != null &&
        room.state == RoomState.playing &&
        room.seats.length >= 2 &&
        turn != null &&
        seat != null &&
        turn.seat == seat &&
        turn.seat == _countdownSeat &&
        turn.deadlineMs == _countdownDeadlineMs &&
        turn.k == _countdownK &&
        _countdownRemaining.value == 0;
  }

  /// The one path every leave affordance on this screen goes through,
  /// corner leave icon and connection-lost body alike.
  ///
  /// This pops and nothing else. It does not call `controller.leave()`.
  /// `home_screen.dart` created this controller and already owns retiring
  /// it: both of its entry points `await Navigator.push(...)`, and once
  /// that returns -- which happens the instant this pop lands -- they
  /// `await controller.leave()` before `controller.dispose()`, in that
  /// order, on purpose. Calling `leave()` here as well would race that:
  /// on a socket the server has already dropped, this screen's own call
  /// can still be suspended inside `leave()`'s awaited request when
  /// `home_screen.dart`'s `dispose()` lands, and the eventual timeout
  /// reaches back into a controller that has already been disposed. So
  /// this screen's only job is to get the player off it promptly, on a
  /// dead server or a live one, and leave the actual leaving to the code
  /// that was reviewed to do it in the right order.
  ///
  /// The finished-board next-table control is not this path: it pops
  /// [GameScreenResult.newTable] so HomeScreen can open a fresh table
  /// after that same leave()/dispose() sequence.
  ///
  /// C-540 D6: a tap that lands while this route is already leaving, or with
  /// something above it, pops nothing: a second pop would take the route
  /// below this one.
  void _leave() {
    if (!_mayLeaveNow()) {
      return;
    }
    _clearSafeCue();
    _latchLeaving();
    Navigator.of(context).pop();
  }

  void _requestNewTable() {
    if (!_mayLeaveNow()) {
      return;
    }
    _latchLeaving();
    Navigator.of(context).pop(GameScreenResult.newTable);
  }

  bool _mayLeaveNow() {
    if (_leaving) {
      return false;
    }
    final ModalRoute<dynamic>? route = ModalRoute.of(context);
    return route != null && route.isActive && route.isCurrent;
  }

  /// C-272 rule 3: confirm only when leaving costs something.
  bool _needsLeaveConfirm() {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null) {
      return false;
    }
    if (room.state != RoomState.playing) {
      return false;
    }
    // Section 27 rule 6: the table is over for this build, so leaving costs
    // nothing and asks nothing.
    if (controller.updateRequired) {
      return false;
    }
    final int? seat = controller.seat;
    if (seat == null) {
      return false;
    }
    final bool hasSeat = room.seats.any((SeatState s) => s.seat == seat);
    if (!hasSeat) {
      return false;
    }
    if (controller.phase == RoomPhase.failed ||
        controller.phase == RoomPhase.closed) {
      return false;
    }
    return true;
  }

  void _handleLeaveRequest(BuildContext context, AppLocalizations loc) {
    if (_needsLeaveConfirm()) {
      _showLeaveConfirm(context, loc);
      return;
    }
    _leave();
  }

  /// C-658 L1-L3: what leaving does, said as the room's ruleset has it. Under
  /// `2026-11` a playing seat that leaves is retired and its tokens leave the
  /// board; a seat that already finished or is retired loses nothing by
  /// leaving. Any other ruleset keeps the original line.
  String _leaveConfirmBody(AppLocalizations loc) {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final int? seat = controller.seat;
    if (room == null ||
        seat == null ||
        room.state != RoomState.playing ||
        !_playsRuleset11(room.rules.ruleset)) {
      return loc.gameLeaveConfirmBody;
    }
    if (room.placings.contains(seat) || room.retired.contains(seat)) {
      return loc.gameLeaveConfirmBodyWatching;
    }
    return loc.gameLeaveConfirmBodyOut;
  }

  /// C-272 rule 4: modal bottom sheet confirming leave when in playing state.
  void _showLeaveConfirm(BuildContext context, AppLocalizations loc) {
    if (!mounted || _isLeaveConfirmOpen) {
      return;
    }
    _isLeaveConfirmOpen = true;
    showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) {
        final Route<void>? sheetRoute = ModalRoute.of<void>(sheetContext);
        if (sheetRoute != null) {
          _leaveConfirmRoute = sheetRoute;
        }
        // C-661 S3: the sheet scrolls only when the text does not fit.
        // Edge-to-edge: the sheet meets the bottom of the screen, so Leave
        // keeps clear of the navigation bar (lib/src/system_bars.dart).
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Padding(
              key: const Key('game-leave-confirm'),
              padding: const EdgeInsets.all(kSpace5),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    loc.gameLeaveConfirmTitle,
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                  const SizedBox(height: kSpace2),
                  Text(_leaveConfirmBody(loc)),
                  const SizedBox(height: kSpace4),
                  FilledButton(
                    key: const Key('game-leave-confirm-stay'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    child: Text(loc.gameLeaveConfirmStay),
                  ),
                  const SizedBox(height: kSpace2),
                  TextButton(
                    key: const Key('game-leave-confirm-leave'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: () {
                      Navigator.of(sheetContext).pop();
                      if (mounted) {
                        _leave();
                      }
                    },
                    child: Text(loc.gameLeaveButton),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).whenComplete(() {
      _isLeaveConfirmOpen = false;
      _leaveConfirmRoute = null;
    });
  }

  /// C-246 rule 1 and rule 3, C-316 rule 4: the end card's Rematch/accept tap.
  /// Guarded by [_rematchInFlight] so a second tap while the request is open
  /// sends nothing. When offline, starts the reconnect and sends rematch once
  /// resumed. Neither method throws, so this always reaches the end and clears
  /// the guard.
  Future<void> _onRematchTap() async {
    if (_rematchInFlight) {
      return;
    }
    setState(() {
      _rematchInFlight = true;
      _rematchRefused = false;
    });
    if (widget.controller.phase != RoomPhase.connected) {
      await widget.controller.reconnectAndRematch();
    } else {
      await widget.controller.rematch();
    }
    // `mounted` is not enough here; see _screenDisposed's own comment.
    if (_screenDisposed || !mounted) {
      return;
    }
    // MAINTENANCE leaves the room alive; the end card words it and the
    // control stays for a later tap.
    final bool refused =
        widget.controller.phase == RoomPhase.connected &&
        widget.controller.errorCode == 'MAINTENANCE';
    setState(() {
      _rematchInFlight = false;
      _rematchRefused = refused;
    });
    if (refused) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    }
  }

  /// Opens the match `verify_url` in an external browser. The app does not
  /// prove the rolls itself; a failure to open is shown honestly.
  Future<void> _openVerifyUrl() async {
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    final RoomSnapshot? lastFinished = controller.lastFinished;
    final RoomSnapshot? finished =
        (room != null &&
            lastFinished != null &&
            ((room.state == RoomState.lobby && room.rematch != null) ||
                (room.state == RoomState.finished &&
                    room.gameId == lastFinished.gameId)))
        ? lastFinished
        : room;
    final String? raw = finished?.verifyUrl;
    if (raw == null || raw.isEmpty) {
      return;
    }
    final Uri? parsed = Uri.tryParse(raw);
    if (parsed == null ||
        (!parsed.isScheme('https') && !parsed.isScheme('http'))) {
      _showVerifyOpenFailed();
      return;
    }
    final Uri uri = verifyUriFor(parsed, Localizations.localeOf(context));
    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on PlatformException {
      opened = false;
    } on ArgumentError {
      opened = false;
    }
    if (!opened && mounted) {
      _showVerifyOpenFailed();
    }
  }

  void _showVerifyOpenFailed() {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).gameVerifyOpenFailed),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    _latchSeatLoss();

    // C-246 rule 8, and this file's own ambiguity note: every rematch
    // failure alike lands the controller in RoomPhase.failed (room 1's
    // unconditional "routes through the same in-room request failure
    // path"); this is what tells a NO_SUCH_ROOM failure apart from every
    // other one, so the end card can stay up in its gone state instead of
    // falling into the ordinary connection-lost body below. `room` is
    // whatever this controller held before the failed request -- `_fail`
    // never touches it -- so it is still the finished (or rematch-LOBBY)
    // snapshot the end card was already showing.
    final bool roomGonePlaying = _roomGoneWhilePlaying;
    // C-540 D1: the seat is refused and the route is already leaving.
    final bool seatRefused = _seatRefused;
    final bool rematchGone =
        controller.phase == RoomPhase.failed &&
        controller.errorCode == 'NO_SUCH_ROOM' &&
        room != null &&
        !roomGonePlaying;

    // C-316 rule 4: when the room is FINISHED or a rematch LOBBY with
    // lastFinished, and the connection is failed, closed or connecting, the
    // end card is drawn as when connected: not dimmed, not under IgnorePointer,
    // no connection-lost card.
    final bool isOffline =
        controller.phase == RoomPhase.failed ||
        controller.phase == RoomPhase.closed ||
        controller.phase == RoomPhase.connecting;
    final bool finishedTable =
        isOffline &&
        room != null &&
        ((room.state == RoomState.finished && !_isEndHeld) ||
            (room.state == RoomState.lobby && controller.lastFinished != null));
    // C-547 D3: the seat moved to another phone, so the finished table draws
    // the takeover card and never the offline end card with its Play again.
    final bool seatTakenOverOnEnd = finishedTable && _seatTakenOver;
    final bool isOfflineEndCard = finishedTable && !seatTakenOverOnEnd;

    // C-462 D4: the picker closes, with no send and no cue, on the rebuild
    // that makes any of its conditions true.
    _syncFacePick(
      playingOnScreen:
          !controller.updateRequired &&
          !_seatTakenOver &&
          !seatRefused &&
          !rematchGone &&
          !roomGonePlaying &&
          !isOfflineEndCard &&
          room != null &&
          _showsPlayingBody(room),
    );
    _syncShownHint();

    final Widget body;
    // Whether the body is the live table (not dimmed under a card), the one
    // body that carries the corner controls.
    bool liveTable = false;
    if (controller.updateRequired) {
      // Section 27 rule 6: outranks every other body, the takeover card and
      // the offline end card included. The table behind it is not drawn: a
      // refused build has no table to show.
      body = UpdateRequiredView(onHome: _leave);
    } else if (seatRefused) {
      // C-540 D1: the route is leaving with GameScreenResult.removed. The
      // frames of the pop never draw the offline end card's Play again or the
      // connection-lost card's Reconnect, which cannot succeed for a seat that
      // is gone. A table in play keeps its last frame, dimmed; anything else
      // has nothing to show for the length of the exit.
      body =
          (room != null &&
              room.state == RoomState.playing &&
              room.seats.length >= 2)
          ? KeyedSubtree(
              key: const Key('game-screen-stale-table'),
              child: IgnorePointer(
                ignoring: true,
                child: ExcludeSemantics(
                  child: Opacity(
                    opacity: 0.35,
                    child: _connectedBody(loc, controller, room, stale: true),
                  ),
                ),
              ),
            )
          : const SizedBox.expand(key: Key('game-screen-seat-refused'));
    } else if (controller.lobbyTimedOut) {
      // Order 743: the server closed the lobby (a rematch lobby included) for
      // want of a start. The calm closed card outranks the end card, the
      // stale table and the connection-lost body, whatever the phase.
      body = RoomClosedView(
        onMakeNewRoom: _leaveToNewRoom,
        onJoinAnother: _leaveToJoinAnother,
      );
    } else if (roomGonePlaying) {
      // C-529 D3: the route is already leaving with gameGone. The frames of
      // the pop keep the last table, dimmed, and never a card that says the
      // connection was lost or the game is over.
      body = room == null
          ? const SizedBox.expand()
          : KeyedSubtree(
              key: const Key('game-screen-stale-table'),
              child: IgnorePointer(
                ignoring: true,
                child: ExcludeSemantics(
                  child: Opacity(
                    opacity: 0.35,
                    child: _connectedBody(loc, controller, room, stale: true),
                  ),
                ),
              ),
            );
    } else if (rematchGone) {
      body = _gameOverBody(loc, controller, room, rematchGone: true);
    } else if (seatTakenOverOnEnd) {
      body = _lostCardSuppressed
          ? const SizedBox.expand()
          : _connectionLostBody(loc, controller);
    } else if (isOfflineEndCard) {
      body = _gameOverBody(
        loc,
        controller,
        room,
        isOffline: !_offlineEndCardSuppressed,
      );
    } else if (room != null && isOffline && _lostCardSuppressed) {
      // C-540 D5: my own leave is closing the socket. The table the player
      // last saw stays as it was, with no card and no dimming.
      body = _connectedBody(loc, controller, room);
      liveTable = _showsPlayingBody(room);
    } else if (room != null && isOffline) {
      // C-282 rules 1 and 2: a dropped or retrying connection keeps the
      // last snapshot's table in view (dimmed, untappable) under the
      // connection-lost card.
      final Widget staleTable = _connectedBody(
        loc,
        controller,
        room,
        stale: true,
      );
      body = Stack(
        fit: StackFit.expand,
        children: [
          KeyedSubtree(
            key: const Key('game-screen-stale-table'),
            child: IgnorePointer(
              ignoring: true,
              child: ExcludeSemantics(
                child: Opacity(opacity: 0.35, child: staleTable),
              ),
            ),
          ),
          _connectionLostBody(loc, controller),
        ],
      );
    } else if (room == null) {
      // C-282 rule 4: failed or closed with no room yet shows the card
      // centred over an empty body; connecting stays loading.
      if ((controller.phase == RoomPhase.failed ||
              controller.phase == RoomPhase.closed) &&
          !_lostCardSuppressed) {
        body = _connectionLostBody(loc, controller);
      } else {
        body = _loadingBody();
      }
    } else {
      body = _connectedBody(loc, controller, room);
      liveTable = _showsPlayingBody(room);
    }

    // C-500 D1: the one quick message line is drawn on every body, so the
    // table, the held end, the end card and the rest all get it in one place.
    final EndCardChatLine? chatLine = _chatLineOf(
      loc,
      room,
      controller.lastFinished,
    );
    final bool headerMic = _headerMic(room);
    // The message log stands in the header band for a while after each
    // line, once that line's bubble has gone, in place of the seat strip.
    final bool logShown =
        chatLine == null && _logFresh && _messageLogLayer(loc, room) != null;

    // Icon brightness only, no bar colour: the table runs edge-to-edge
    // (lib/src/system_bars.dart).
    final SystemUiOverlayStyle overlayStyle = systemBarsFor(
      Theme.of(context).brightness,
    );

    return PopScope(
      canPop: !_needsLeaveConfirm(),
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) {
          // C-540 D5: the system back gesture is a leave too.
          _latchLeaving();
          return;
        }
        _showLeaveConfirm(context, loc);
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle,
        child: Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: SafeArea(
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                Column(
                  children: [
                    // Signature chrome: felt edge frames the seat-pip strip so
                    // every body below (waiting, playing, game-over, and the rest)
                    // inherits the same table cue without each state painting its
                    // own copy.
                    const FeltEdge(key: Key('game-felt-edge')),
                    SizedBox(
                      height: 48,
                      child: Stack(
                        // C-250 rule 1 lets only the play header sit between the
                        // strip and the board, so the row's spare height goes above
                        // the strip.
                        alignment: Alignment.bottomCenter,
                        children: [
                          // A table this phone can never play again (a refused
                          // build, or a seat that moved to another phone) has no
                          // turn state worth drawing: the corner close and the
                          // sound switch stay, the strip goes.
                          if (!controller.updateRequired && !_seatLost)
                            _underLog(
                              logShown,
                              SeatPipStrip(
                                key: const Key('game-seat-pip-strip'),
                                // C-590 D2: 12 dp so every pip's seat mark draws.
                                pipSize: 12,
                                seats: room == null
                                    ? null
                                    : _seatsInPlayOf(room),
                                // C-660 M2: no seat holds the turn behind the
                                // gate, so the strip marks neither it nor the
                                // seat after it.
                                turnSeat:
                                    (room != null &&
                                        room.state == RoomState.playing &&
                                        !_gateShutFor(room.turn))
                                    ? room.turn?.seat
                                    : null,
                                nextSeat:
                                    (room != null &&
                                        room.state == RoomState.playing &&
                                        room.turn != null &&
                                        !_gateShutFor(room.turn))
                                    ? nextSeatInPlay(
                                        _seatsInPlayOf(room),
                                        room.turn!.seat,
                                      )
                                    : null,
                              ),
                            ),
                          PositionedDirectional(
                            start: kSpace2,
                            child: IconButton(
                              // The key name is historical (the old app bar
                              // action); tests pin it.
                              key: const Key('game-screen-appbar-leave'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                              tooltip: loc.gameLeaveButton,
                              onPressed: () =>
                                  _handleLeaveRequest(context, loc),
                              icon: const Icon(Icons.close),
                            ),
                          ),
                          // The quick message button and, on the table, the
                          // mic stand in the table's bottom corner. Off the
                          // table (a lobby, the end card) the mic keeps a
                          // place here, next to the sound switch.
                          if (headerMic)
                            PositionedDirectional(
                              end: kSpace2 + 48 + kSpace1,
                              child: _voiceMicButton(loc),
                            ),
                          PositionedDirectional(
                            end: kSpace2,
                            // C-523 D7: the one sound switch.
                            child: SoundToggleButton(
                              key: const Key('game-sound-toggle'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (controller.hasDesynced &&
                        !controller.updateRequired &&
                        !_seatLost)
                      _desyncBanner(context, loc),
                    // Order 743: a rematch lobby is a lobby, so the closing
                    // banner of section 38 sits above the end card.
                    if (_showsRematchClosingBanner(controller, room))
                      LobbyClosingBanner(
                        controller: controller,
                        onMakeNewRoom: controller.isHost
                            ? _leaveToNewRoom
                            : null,
                        onJoinAnother: controller.isHost
                            ? null
                            : _leaveToJoinAnother,
                      ),
                    Expanded(child: RepaintBoundary(child: body)),
                  ],
                ),
                // C-624 D4: the polite live region for every spoken line.
                // Paints nothing, takes no taps, one logical pixel.
                PositionedDirectional(
                  top: 0,
                  start: 0,
                  child: SpokenLineRegion(controller: _spokenLine),
                ),
                ?_cornerLayer(loc, room, liveTable),
                ?_voiceMicLineLayer(room, liveTable),
                ?_voiceAskLayer(),
                if (logShown) ?_messageLogLayer(loc, room),
                if (chatLine != null && !controller.updateRequired)
                  _chatLayer(
                    loc,
                    chatLine,
                    clearOfChatButton: _chat?.clearOfChatButton ?? headerMic,
                  ),
                // C-554 D2: above everything the screen draws, and gone once
                // the fade is over. Never drawn under reduced motion.
                if (_entranceShowing &&
                    !MediaQuery.disableAnimationsOf(context))
                  Positioned.fill(
                    key: const Key('game-table-entrance-layer'),
                    child: TableEntrance(
                      key: ValueKey<int>(_entranceSerial),
                      onDone: _onEntranceDone,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Whether the log was fed within [kMessageLogLife].
  bool _logFresh = false;
  Timer? _logTimer;

  void _feedLog() {
    _logFresh = true;
    _logTimer?.cancel();
    _logTimer = Timer(kMessageLogLife, () {
      if (mounted) {
        setState(() => _logFresh = false);
      }
    });
  }

  /// [strip] while the log is not in the band; under it, faded out and
  /// silent (it keeps its place, so nothing moves when the log goes).
  Widget _underLog(bool logShown, Widget strip) {
    if (!logShown) {
      return strip;
    }
    return ExcludeSemantics(child: Opacity(opacity: 0, child: strip));
  }

  /// The table's message log, in the header band between the leave button
  /// and the first button at the end side, while no fresh line's bubble is
  /// up (the bubble shows the newest line first, then it joins the log).
  /// Only on the live table; seats this phone hid stay out.
  Widget? _messageLogLayer(AppLocalizations loc, RoomSnapshot? room) {
    final RoomController controller = widget.controller;
    if (room == null ||
        !_showsPlayingBody(room) ||
        controller.phase != RoomPhase.connected ||
        controller.updateRequired ||
        _seatLost) {
      return null;
    }
    final Map<int, String> names = seatLabelsFor(context, room.seats);
    final List<MessageLogLine> lines = <MessageLogLine>[
      for (final ({String id, String? text, int seat}) e in _logEntries)
        if (names[e.seat] != null &&
            (e.seat == controller.seat || !_typed.isHidden(e.seat)))
          if ((e.text ??
                  quickChatLineOrCustom(
                    loc,
                    e.id,
                    controller.quickCustom(e.id),
                  ))
              case final String line)
            MessageLogLine(
              seat: e.seat,
              name: names[e.seat]!,
              text: line,
              emoji: e.text == null ? quickChatEmoji(e.id) : null,
            ),
    ];
    if (lines.isEmpty) {
      return null;
    }
    const double startInset = kSpace2 + 48 + kSpace1;
    // The sound button, plus the mic only while it still sits in the
    // header; quick messages live in the table's corner.
    final int endButtons = 1 + (_headerMic(room) ? 1 : 0);
    final double endInset = kSpace2 + endButtons * (48 + kSpace1);
    return PositionedDirectional(
      key: const Key('game-message-log-layer'),
      top: kFeltEdgeThickness,
      start: startInset,
      end: endInset,
      height: 48,
      child: Align(
        alignment: AlignmentDirectional.bottomStart,
        child: MessageLog(lines: lines),
      ),
    );
  }

  /// C-500 D1 and D4. The one quick message line, laid over the whole screen
  /// column so a bubble taller than the header row paints over the top of the
  /// body instead of under it. It mirrors the column's own top (the felt edge,
  /// then the 48 dp header row), takes no layout space and takes no taps, so
  /// the buttons and the pip strip under it keep working. It sits in the span
  /// between the leave button and the first button at the end side, which is
  /// the chat button when the row carries it and the settings button when not.
  Widget _chatLayer(
    AppLocalizations loc,
    EndCardChatLine line, {
    required bool clearOfChatButton,
  }) {
    return Positioned.fill(
      child: IgnorePointer(
        key: const Key('end-card-chat-lines'),
        child: Column(
          children: [
            const SizedBox(height: kFeltEdgeThickness),
            SizedBox(
              height: 48,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  const double startInset = kSpace2 + 48 + kSpace1;
                  final double endInset = clearOfChatButton
                      ? kSpace2 + 48 + kSpace1 + 48 + kSpace1
                      : startInset;
                  final double maxWidth = math.max(
                    0,
                    math.min(320, constraints.maxWidth - startInset - endInset),
                  );
                  return Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: startInset,
                      end: endInset,
                    ),
                    child: CustomSingleChildLayout(
                      delegate: _HeaderBandLine(maxWidth),
                      child: _chat?.text != null
                          ? TypedChatBubble(
                              seat: line.seat,
                              name: line.name,
                              text: line.text,
                              label: loc.chatSaid(line.name, line.text),
                              serial: line.serial,
                              maxWidth: maxWidth,
                            )
                          : EndCardChatBubble(
                              seat: line.seat,
                              name: line.name,
                              text: line.text,
                              label: loc.chatSaid(line.name, line.text),
                              serial: line.serial,
                              maxWidth: maxWidth,
                              emoji: line.emoji,
                            ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// C-282 rule 1: the body the room would get when connected, run on the
  /// current or last known snapshot.
  Widget _connectedBody(
    AppLocalizations loc,
    RoomController controller,
    RoomSnapshot room, {
    bool stale = false,
  }) {
    if (room.state == RoomState.finished) {
      if (_isEndHeld && room.seats.length >= 2) {
        return _playingBody(loc, controller, room, stale: stale);
      } else {
        return _gameOverBody(loc, controller, room);
      }
    } else if (room.state == RoomState.lobby && room.rematch != null) {
      // C-246 rule 2: a rematch LOBBY (state LOBBY, non-null `rematch`) is
      // drawn by the same end card as FINISHED, so the player sees one
      // continuous next step rather than a reset screen in between.
      return _gameOverBody(loc, controller, room);
    } else if (room.state == RoomState.playing && room.seats.length >= 2) {
      return _playingBody(loc, controller, room, stale: stale);
    } else {
      return _waitingBody(loc);
    }
  }

  /// C-282 rule 2: one card centred in the body area over the stale table (or
  /// over an empty body when no room yet exists). Retrying shows the sync icon
  /// and reconnecting line without a Reconnect button; given up shows the
  /// Reconnect button; Leave is always last.
  Widget _connectionLostBody(AppLocalizations loc, RoomController controller) {
    if (_seatTakenOver) {
      return _seatMovedBody(loc);
    }
    // C-529 D5: the server's own `message` is English and aimed at a log, so
    // it is never drawn. A mapped code gets its localised line; the generic
    // line says nothing the title does not, so it gets no widget and no gap.
    final String mappedError = lobbyErrorMessage(loc, controller.errorCode);
    final String? errorLine = mappedError == loc.lobbyErrorGeneric
        ? null
        : mappedError;
    final bool isRetrying =
        controller.autoReconnectPending ||
        controller.phase == RoomPhase.connecting;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Material(
          key: const Key('game-screen-connection-lost'),
          color: LudoColors.paperElevated,
          borderRadius: BorderRadius.circular(2 * kRadiusControl),
          elevation: 6,
          child: Padding(
            padding: const EdgeInsets.all(kSpace5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Icon(
                  Icons.wifi_off_rounded,
                  size: 32,
                  color: LudoColors.inkMuted,
                ),
                const SizedBox(height: kSpace2),
                Text(
                  loc.lobbyConnectionLost,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: LudoColors.ink),
                ),
                if (errorLine != null) ...[
                  const SizedBox(height: kSpace2),
                  Text(
                    errorLine,
                    key: const Key('game-screen-error-message'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: LudoColors.inkMuted),
                  ),
                ],
                const SizedBox(height: kSpace4),
                if (isRetrying) ...[
                  WaitingLine(
                    key: const Key('game-screen-waiting-line'),
                    text: loc.lobbyReconnecting,
                    textKey: const Key('game-screen-reconnecting'),
                  ),
                  if (controller.reconnectTryNumber > 0) ...[
                    const SizedBox(height: kSpace1),
                    KeyedSubtree(
                      key: const Key('game-screen-reconnect-attempt'),
                      child: Text(
                        loc.reconnectAttemptOf(
                          controller.reconnectTryNumber,
                          controller.reconnectTryTotal,
                        ),
                        key: const ValueKey<String>('reconnect-try-line'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: LudoColors.inkMuted),
                      ),
                    ),
                  ],
                  const SizedBox(height: kSpace4),
                ] else ...[
                  ElevatedButton(
                    key: const Key('game-screen-reconnect-button'),
                    onPressed: controller.reconnect,
                    child: Text(loc.lobbyReconnectButton),
                  ),
                  const SizedBox(height: kSpace2),
                ],
                OutlinedButton(
                  key: const Key('game-screen-leave-button'),
                  onPressed: _leave,
                  child: Text(loc.gameLeaveButton),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// C-547 D2: the connection-lost card's shape and Key for a seat another
  /// phone took over. It states the reason, offers no Reconnect (resuming
  /// would take the seat back from that phone) and keeps Leave as its one
  /// action.
  Widget _seatMovedBody(AppLocalizations loc) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Material(
          key: const Key('game-screen-connection-lost'),
          color: LudoColors.paperElevated,
          borderRadius: BorderRadius.circular(2 * kRadiusControl),
          elevation: 6,
          child: Padding(
            padding: const EdgeInsets.all(kSpace5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Icon(
                  Icons.phonelink_rounded,
                  size: 32,
                  color: LudoColors.inkMuted,
                ),
                const SizedBox(height: kSpace2),
                Text(
                  loc.seatMovedLine,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: LudoColors.ink),
                ),
                const SizedBox(height: kSpace4),
                ElevatedButton(
                  key: const Key('game-screen-leave-button'),
                  onPressed: _leave,
                  child: Text(loc.gameLeaveButton),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// H6.1: `controller.room` is null. Nothing else is built here; a
  /// `CircularProgressIndicator` never settles, so this state must never be
  /// reached with `pumpAndSettle`.
  Widget _loadingBody() {
    return const Center(
      child: CircularProgressIndicator(key: Key('game-screen-loading')),
    );
  }

  /// H6.4: `RoomState.lobby`, or a `RoomState.playing` room with fewer than
  /// two seated players. No board, no turn banner, no buttons.
  Widget _waitingBody(AppLocalizations loc) {
    return Center(
      child: Text(
        loc.gameWaitingForStart,
        key: const Key('game-screen-waiting'),
        textAlign: TextAlign.center,
      ),
    );
  }

  /// C-462 D1: every token any entry of [legalByFace] can move.
  Set<int> _legalTokenUnion(List<FaceLegal> legalByFace) {
    final Set<int> tokens = <int>{};
    for (final FaceLegal entry in legalByFace) {
      tokens.addAll(entry.tokens);
    }
    return tokens;
  }

  /// C-462 D2: the faces, in [legalByFace] order, whose tokens include
  /// [token].
  List<int> _facesForToken(List<FaceLegal> legalByFace, int token) {
    final List<int> faces = <int>[];
    for (final FaceLegal entry in legalByFace) {
      if (entry.tokens.contains(token)) {
        faces.add(entry.face);
      }
    }
    return faces;
  }

  /// True when [_connectedBody] draws [_playingBody] for [room]. The end
  /// hold still counts: that body is on screen, and D4 closes the picker
  /// for the hold itself.
  bool _showsPlayingBody(RoomSnapshot room) {
    if (room.state == RoomState.finished) {
      return _isEndHeld && room.seats.length >= 2;
    }
    if (room.state == RoomState.lobby && room.rematch != null) {
      return false;
    }
    return room.state == RoomState.playing && room.seats.length >= 2;
  }

  /// C-462 D4. Field write only: this runs at the start of [build].
  void _syncFacePick({required bool playingOnScreen}) {
    final _OpenFacePick? pick = _facePick;
    if (pick == null) {
      return;
    }
    if (_facePickMustClose(pick, playingOnScreen: playingOnScreen)) {
      _facePick = null;
    }
  }

  bool _facePickMustClose(_OpenFacePick pick, {required bool playingOnScreen}) {
    if (!playingOnScreen ||
        _isEndHeld ||
        _myTimeUp ||
        _pendingAutoMoveToken != null) {
      return true;
    }
    final TurnState? turn = widget.controller.room?.turn;
    if (turn == null ||
        turn.seat != widget.controller.seat ||
        turn.phase != TurnPhase.awaitMove ||
        turn.k != pick.k ||
        !_sameFaces(turn.queue, pick.queue)) {
      return true;
    }
    final List<FaceLegal>? legalByFace = turn.legalByFace;
    if (legalByFace == null) {
      return true;
    }
    return _facesForToken(legalByFace, pick.token).length < 2;
  }

  /// C-422 D3 / C-462 D2: a token tap that sends [face] (null without the
  /// roll queue) does it in the tap's own callback. The lift and the
  /// `tap` cue happen only when [_sendMove] accepts. An open picker
  /// closes either way. The hold's own commit does not come through here
  /// (C-417).
  void _sendTokenMove(int token, int k, {int? face}) {
    bool sent = false;
    setState(() {
      _facePick = null;
      sent = _sendMove(token, k, face: face);
      if (sent) {
        // C-426 D3: a token tap that sends `move` clears my timer-played
        // notice.
        _timerPlayedMineVisible = false;
      }
    });
    if (sent) {
      FeedbackScope.of(context).play(FeedbackCue.tap);
    }
  }

  /// C-462 D3: the picked face goes out through [_sendMove]. The picker
  /// closes either way. The tap cue plays only when the send went out.
  void _onFacePicked(int face) {
    final _OpenFacePick? pick = _facePick;
    if (pick == null) {
      return;
    }
    bool sent = false;
    setState(() {
      _facePick = null;
      sent = _sendMove(pick.token, pick.k, face: face);
      if (sent) {
        // C-426 D3: a play that sends `move` clears my timer-played
        // notice. With two or more faces this send is the picker tap,
        // not the token tap (C-462 D3).
        _timerPlayedMineVisible = false;
      }
    });
    if (sent) {
      FeedbackScope.of(context).play(FeedbackCue.tap);
    }
  }

  TokenFacePick? _tokenFacePick(int? seat) {
    final _OpenFacePick? pick = _facePick;
    if (pick == null) {
      return null;
    }
    return TokenFacePick(
      token: pick.token,
      faces: pick.faces,
      seatColor: LudoColors.seats[(seat ?? 0).clamp(0, 3)],
      onPick: _onFacePicked,
    );
  }

  bool _faceIsAlive(List<FaceLegal> legalByFace, int face) {
    for (final FaceLegal entry in legalByFace) {
      if (entry.face == face) {
        return true;
      }
    }
    return false;
  }

  /// K1/K3/K9: what `RollTray` draws, for any `turn` (every viewer reads
  /// the same shared state here, K1's own closing line). The tray's own
  /// dead-faces hold (`_trayDeadFaces`, armed only by `_resolveDeadCandidate`,
  /// K9) wins over a live `turn` while it is up, exactly the way the die's
  /// own `_noMoveVisible` already wins over `turn.value` above.
  (List<int>?, List<TrayDieState>?, Color) _rollTrayData(
    TurnState? turn,
    int? mySeat,
  ) {
    if (_trayDeadFaces != null && _trayDeadFaces!.length >= 2) {
      final List<int> faces = _trayDeadFaces!;
      return (
        faces,
        List<TrayDieState>.filled(faces.length, TrayDieState.dead),
        LudoColors.seats[(_trayDeadSeat ?? 0).clamp(0, 3)],
      );
    }
    if (turn == null) {
      return (null, null, LudoColors.seats[0]);
    }
    final bool showByCount = turn.queue.length >= 2;
    final bool showByAwaitRoll =
        turn.phase == TurnPhase.awaitRoll && turn.queue.isNotEmpty;
    if (!showByCount && !showByAwaitRoll) {
      return (null, null, LudoColors.seats[0]);
    }
    final List<int> faces = turn.queue;
    final Color color = LudoColors.seats[turn.seat.clamp(0, 3)];
    if (turn.phase == TurnPhase.awaitRoll) {
      // K3: no tile is dead while the seat is still owed a roll.
      return (
        faces,
        List<TrayDieState>.filled(faces.length, TrayDieState.plain),
        color,
      );
    }
    // C-462 D6: a face legalByFace still lists is plain. Anything else
    // in the queue is dead. The same face twice shares that one answer.
    final List<FaceLegal>? legalByFace = turn.legalByFace;
    final List<TrayDieState> states = <TrayDieState>[
      for (final int face in faces)
        legalByFace != null && _faceIsAlive(legalByFace, face)
            ? TrayDieState.plain
            : TrayDieState.dead,
    ];
    return (faces, states, color);
  }

  /// How the corner controls stand on the live table: whether my roll
  /// queue holds the die row, chat over mic or beside it, the mic's size,
  /// and how far above the body's foot. Worked out where the table is laid
  /// out (it needs the column's metrics); drawn by [_cornerLayer] over the
  /// body, outside its repaint layer, so the controls take none of the
  /// body's height (the board keeps its size) and none of its frames' paint
  /// work. A new plan reaches the layer on the next frame.
  _CornerPlan? _cornerPlanShown;

  void _planCorner(_CornerPlan? plan) {
    if (plan == _cornerPlanShown) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && plan != _cornerPlanShown) {
        setState(() => _cornerPlanShown = plan);
      }
    });
  }

  /// The corner layer. The body has [kSpace2] padding on every side, so the
  /// controls sit that far in from the screen's end and its foot.
  Widget? _cornerLayer(AppLocalizations loc, RoomSnapshot? room, bool live) {
    final _CornerPlan? plan = _cornerPlanShown;
    if (!live || plan == null || room == null) {
      return null;
    }
    final Widget? corner = _cornerColumn(
      loc,
      room,
      stale: false,
      trayUp: plan.trayUp,
      stacked: plan.stacked,
      micSize: plan.micSize,
    );
    if (corner == null) {
      return null;
    }
    return PositionedDirectional(
      key: const Key('game-corner-layer'),
      end: kSpace2,
      bottom: kSpace2 + plan.bottom,
      child: RepaintBoundary(child: corner),
    );
  }

  /// The quick message button over the microphone, or null when neither
  /// shows. On a stale table (dimmed under a card) they are drawn as part of
  /// the table and take no taps there.
  Widget? _cornerColumn(
    AppLocalizations loc,
    RoomSnapshot room, {
    required bool stale,
    bool trayUp = false,
    bool stacked = true,
    double micSize = kCornerMicSize,
  }) {
    final bool chat =
        !stale && !trayUp && _showsChatButton(widget.controller, room);
    final bool mic = _showsVoiceMic;
    if (!chat && !mic) {
      return null;
    }
    return GameCornerColumn(
      key: const Key('game-corner-column'),
      chat: chat ? _chatButton(loc) : null,
      mic: mic ? _voiceMicButton(loc, diameter: micSize) : null,
      micSize: micSize,
      stacked: stacked,
    );
  }

  /// C-471 D3. The die's row, with the hint control overlaid on its
  /// leading edge. The control is absent unless the room is PLAYING and
  /// this device holds a seat. C-511 D1/D2: the die, its no-move mark and
  /// the tray keep clear of the control's box plus [kSpace2], and the
  /// tray is handed the width that band leaves it (D3).
  Widget _dieRow(
    RoomSnapshot room,
    int? seat,
    AppLocalizations loc,
    TurnState? turn,
    bool fadeIdleDie,
    int? dieFace,
    Color dieSeatColor,
    bool rollEnabled,
    _PlayColumnMetrics metrics,
    List<int>? trayFaces,
    List<TrayDieState>? trayStates,
    Color trayColor,
    SeatRollRecord? boardRecord,
    bool trayOwnMove,
    int? ownRollHeld, {
    bool wrapTray = false,
    double? sideMaxWidth,
    double trail = 0,
  }) {
    final HintControlState? hintState = _hintControlState(room, seat);
    final bool hinted = hintState != null && seat != null;
    // C-667 D1 r2: the tray and the hint control carry a global key, so a
    // rotation that moves the band between the column and the side space
    // takes their State with it.
    Widget trayWidget() => KeyedSubtree(
      key: _rollTrayHostKey,
      child: RollTray(
        key: const Key('game-roll-tray'),
        faces: trayFaces!,
        states: trayStates!,
        seatColor: trayColor,
        ownMove: trayOwnMove,
      ),
    );
    Widget hintWidget() => HintButton(
      key: _hintButtonHostKey,
      state: hintState!,
      seatColor: LudoColors.seats[seat!.clamp(0, 3)],
      onTap: _onHintTap,
    );
    // C-511 D1: the control's own 48 dp box and the gap after it.
    final double reserved = hinted ? kHintHitWidth + kSpace2 : 0;
    // C-511 D1: the no-move mark hangs off the die's physical right
    // (deadBadgeRect). In RTL that is the side facing the hint.
    final bool rtl = Directionality.of(context) == TextDirection.rtl;
    final double overhang = hinted && rtl && _noMoveVisible
        ? deadBadgeRect(const Size.square(_dieRowHeight)).right - _dieRowHeight
        : 0;
    final bool withTray = trayFaces != null && boardRecord == null;
    // C-667 D1: in the narrow side space the tray is not a sibling of the
    // die; it is placed under the band, centred, by the code at the end.
    final bool trayInRow = withTray && !wrapTray;
    Widget dieSlotFor(double cap) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: cap),
      child: _boardDieSlot(
        loc,
        turn,
        ownRollHeld,
        // C-468 D7: the die fades its own art (idleOpacity); the key on
        // the die is unchanged. C-520 A2: the fade lives inside GameDie
        // so the refusal mark stays outside it.
        GameDie(
          // C-653 D4: the slot above wraps the die in a Semantics node
          // only while a face is announced, which moves the die in the
          // tree at the very frame a roll lands. A global key keeps its
          // state, and with it the landing pop, across that move.
          key: _gameDieKey,
          face: dieFace,
          seatColor: dieSeatColor,
          enabled: rollEnabled,
          tumbling: _rollWaitK != null,
          noAnswer: _rollNoAnswer,
          noMove: _noMoveVisible,
          // C-404: the die's top sits exactly at the row's own
          // top (it is the tallest thing in the row), which
          // sits `metrics.boardGap` below the board -- the
          // same number board_floor_nav_inset_test.dart
          // measures as die.top - board.bottom. Handing that
          // straight to the die is what lets its badge clamp
          // itself without this column's gaps, clamp or floor
          // changing at all.
          badgeHeadroom: metrics.boardGap,
          idleOpacity: fadeIdleDie ? 0.45 : 1,
          rollAgain: ownRollHeld != null && _ownRollAgain,
          popSerial: _ownRollPop,
          sixFlareSerial: _ownSixFlare,
          onTap: rollEnabled ? _onDieTap : null,
          onInvalidTap: () {
            FeedbackScope.of(context).play(FeedbackCue.invalidTap);
          },
        ),
      ),
    );
    if (sideMaxWidth != null) {
      // C-667 D1 r2: in the side space the band is one compact group, the
      // hint control beside the die at [kSpace2], the tray beside the die
      // or, when the side space is narrow, under it. The group is exactly
      // as large as what it shows, the no-move mark included, and the
      // caller centres it in the side space. The mark hangs [reach] past
      // the die's top and physical right; it is given room only where the
      // tray beside the die does not already cover it, and in ar it keeps
      // clear of the hint control's whole 48 dp box.
      final double reach = _noMoveMarkReach;
      final bool markCovered = rtl ? hinted : trayInRow;
      final double markRight = markCovered ? 0 : reach;
      // C-679: in ar the control's 48 dp box sits kSpace2 from the die, on
      // the mark's side, and the mark is wider than that gap. The gap is
      // fixed, so the control comes down by what the mark's lower edge
      // overlaps the box's top, always, so it never moves as the mark does.
      final double hintDrop = rtl
          ? math.max(0.0, reach - (_dieRowHeight - kHintHitWidth) / 2)
          : 0;
      final double cap = math.max(
        0.0,
        sideMaxWidth - reserved - markRight - (trayInRow ? kSpace2 : 0),
      );
      final Widget dieLine = Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          if (hinted) ...<Widget>[
            // C-637 D5c: the bulb's room stays so the die does not shift,
            // the bulb itself goes with the seat.
            SizedBox(
              width: kHintHitWidth,
              child: _seatLost
                  ? null
                  : Padding(
                      padding: EdgeInsets.only(top: 2 * hintDrop),
                      child: Center(child: hintWidget()),
                    ),
            ),
            const SizedBox(width: kSpace2),
          ],
          Padding(
            padding: EdgeInsets.only(right: markRight),
            child: dieSlotFor(cap),
          ),
          if (trayInRow) ...<Widget>[
            const SizedBox(width: kSpace2),
            Flexible(child: trayWidget()),
          ],
        ],
      );
      return RepaintBoundary(
        key: const ValueKey<String>('c667-side-band'),
        child: Padding(
          padding: EdgeInsets.only(top: reach),
          child: wrapTray && withTray
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    dieLine,
                    const SizedBox(height: kSpace2),
                    trayWidget(),
                  ],
                )
              : dieLine,
        ),
      );
    }
    Widget rowFor(double cap) => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        dieSlotFor(cap),
        if (trayInRow) ...<Widget>[
          const SizedBox(width: kSpace2),
          Flexible(child: trayWidget()),
        ],
      ],
    );
    // C-511 D1/D2: a Row hands its die slot an unbounded width, so the slot
    // (die plus the no-answer line) is capped at what the band leaves it.
    final Widget band = RepaintBoundary(
      child: LayoutBuilder(
        builder: (BuildContext _, BoxConstraints box) {
          final double cap = box.hasBoundedWidth
              ? math.max(
                  0.0,
                  box.maxWidth -
                      reserved -
                      overhang -
                      trail -
                      (trayInRow ? kSpace2 : 0),
                )
              : double.infinity;
          return _DieBand(
            reserved: reserved,
            overhang: overhang,
            textDirection: Directionality.of(context),
            trail: trail,
            child: rowFor(cap),
          );
        },
      ),
    );
    final Widget dieHalf = !hinted
        ? band
        // The band is the full row width, the same as the Centre that held
        // it. The bulb is a positioned child, not a new child of the row
        // (C-471 D3).
        : Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              band,
              // C-637 D5c: the bulb's room stays so the die does not shift, the
              // bulb itself goes with the seat.
              if (!_seatLost)
                PositionedDirectional(
                  start: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(child: hintWidget()),
                ),
            ],
          );
    return dieHalf;
  }

  /// C-471 D3. Null when the control is not on screen.
  HintControlState? _hintControlState(RoomSnapshot room, int? seat) {
    if (room.state != RoomState.playing || seat == null) {
      return null;
    }
    if (_hintIsUsed(room.gameId)) {
      return HintControlState.used;
    }
    if (!_hintStoreRead || room.gameId == null || !_hintOfferable(room, seat)) {
      return HintControlState.waiting;
    }
    return HintControlState.ready;
  }

  bool _hintIsUsed(String? gameId) {
    if (gameId == null) {
      return false;
    }
    return _spentHintGameId == gameId || _storedHintGameId == gameId;
  }

  /// Offerable only on my await-move, with a game id, and at least two
  /// different choices (C-471 D1). [recommendMove] is that test.
  bool _hintOfferable(RoomSnapshot room, int seat) {
    final TurnState? turn = room.turn;
    // C-660 M2: a turn behind the gate offers no hint yet.
    if (turn == null ||
        _gateShutFor(turn) ||
        turn.seat != seat ||
        turn.phase != TurnPhase.awaitMove) {
      return false;
    }
    return recommendMove(
          mySeat: seat,
          tokens: _tokensOf(room),
          legal: _hintLegal(turn),
        ) !=
        null;
  }

  /// C-471 D1, in wire order.
  List<(int face, List<int> tokens)> _hintLegal(TurnState turn) {
    final List<FaceLegal>? byFace = turn.legalByFace;
    if (byFace != null) {
      return <(int face, List<int> tokens)>[
        for (final FaceLegal entry in byFace) (entry.face, entry.tokens),
      ];
    }
    final int? value = turn.value;
    final List<int>? legal = turn.legal;
    if (value == null || legal == null) {
      return const <(int face, List<int> tokens)>[];
    }
    return <(int face, List<int> tokens)>[(value, legal)];
  }

  bool _hintNamesFace(List<(int face, List<int> tokens)> legal) {
    final Set<int> faces = <int>{};
    for (final (int face, List<int> tokenList) in legal) {
      if (tokenList.isEmpty) {
        continue;
      }
      faces.add(face);
    }
    return faces.length > 1;
  }

  /// C-471 D3. True only when this tap spent the hint. The used flag is
  /// set before the store write, and before this callback returns.
  bool _onHintTap() {
    final RoomSnapshot? room = widget.controller.room;
    final int? seat = widget.controller.seat;
    if (room == null ||
        seat == null ||
        room.state != RoomState.playing ||
        room.gameId == null ||
        !_hintStoreRead ||
        _hintIsUsed(room.gameId)) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return false;
    }
    final TurnState? turn = room.turn;
    if (turn == null ||
        _gateShutFor(turn) ||
        turn.seat != seat ||
        turn.phase != TurnPhase.awaitMove) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return false;
    }
    final String gameId = room.gameId!;
    final List<(int face, List<int> tokens)> legal = _hintLegal(turn);
    final MoveHint? hint = recommendMove(
      mySeat: seat,
      tokens: _tokensOf(room),
      legal: legal,
    );
    if (hint == null) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      return false;
    }
    setState(() {
      _spentHintGameId = gameId;
      _shownHint = _ActiveHint(
        move: hint,
        gameId: gameId,
        k: turn.k,
        seat: seat,
        namesFace: _hintNamesFace(legal),
      );
    });
    unawaited(SessionMemory.recordHintUsed(gameId));
    FeedbackScope.of(context).play(FeedbackCue.tap);
    return true;
  }

  /// C-471 D4. Field write only: this runs at the start of [build].
  void _syncShownHint() {
    final _ActiveHint? shown = _shownHint;
    if (shown == null) {
      return;
    }
    final RoomSnapshot? room = widget.controller.room;
    final int? mySeat = widget.controller.seat;
    final TurnState? turn = room?.turn;
    final bool still =
        !_seatLost &&
        room != null &&
        room.state == RoomState.playing &&
        room.gameId == shown.gameId &&
        mySeat != null &&
        mySeat == shown.seat &&
        turn != null &&
        turn.seat == mySeat &&
        turn.phase == TurnPhase.awaitMove &&
        turn.k == shown.k;
    if (!still) {
      _shownHint = null;
    }
  }

  /// H6.3: the room is playing and has at least two seated players. Board,
  /// turn banner, and the die under it. Play itself happens on the board
  /// objects: the die is tapped to roll, a token is tapped to move it.
  Widget _playingBody(
    AppLocalizations loc,
    RoomController controller,
    RoomSnapshot room, {
    bool stale = false,
  }) {
    final TurnState? turn = room.turn;
    final int? seat = controller.seat;
    // C-657 G2: while the gate is shut my die is not pulsing and not
    // tappable; a tap on it is the invalid tap a disabled die gives.
    // C-660 M2: the same flag takes every other marker of the new seat's turn
    // down (board glow, rings, header, the offline line under the die).
    final bool gateShut = _gateShutFor(turn);
    final SeatState? offlineTurnSeat = gateShut ? null : _offlineTurnSeat(room);
    final Map<int, String> names = seatLabelsFor(context, room.seats);

    // C-560 D2: my time up disables the die like any other turn that is not
    // mine to play; a tap on it plays the die's own invalid-tap shake.
    final bool timeUp = _myTimeUp;
    // C-637 D5c: the table of a lost seat is drawn as a spectator would see
    // it, with this phone's seat kept only for the board's own rotation and
    // colours, so nothing moves. No roll, no ring, no glow, no hint.
    final bool lost = _seatLost;
    // C-653 D1/D2: my own latest roll is still being read. The die keeps
    // its face and no tap rolls until the hold is up. Only a live table of
    // mine holds one; a lost seat or a finished room draws as it did.
    final int? ownRollHeld =
        !lost && !_roomIsFinished(room) && room.state == RoomState.playing
        ? _ownRollHoldFace
        : null;
    final bool rollEnabled =
        !lost &&
        !_isEndHeld &&
        !timeUp &&
        !gateShut &&
        !_roomIsFinished(room) &&
        room.state == RoomState.playing &&
        turn != null &&
        turn.seat == seat &&
        turn.phase == TurnPhase.awaitRoll &&
        // C-708: a retired seat of mine rolls no more, whatever turn the
        // table still shows.
        !room.retired.contains(seat) &&
        _rollWaitK == null &&
        ownRollHeld == null;

    // C-462 D1: under the roll queue the rings are every token any alive
    // face can move. Without `legalByFace`, `turn.legal` exactly as before.
    final bool myAwaitMove =
        !lost &&
        !_isEndHeld &&
        !gateShut &&
        turn != null &&
        turn.seat == seat &&
        turn.phase == TurnPhase.awaitMove;
    // C-560 D3: at my time up nothing is legal for me any more, so no ring,
    // no pulse, and a token tap is the unmovable token's tap.
    final Set<int> legalTokens = myAwaitMove && !timeUp
        ? (turn.legalByFace != null
              ? _legalTokenUnion(turn.legalByFace!)
              : (turn.legal?.toSet() ?? const <int>{}))
        : const <int>{};

    // C-465 D1: with a seat of my own the die under the board is only ever
    // mine. Its colour is my seat colour in every phase. On my own turn
    // the face is still `turn.value` (C-462 D7) and my own tumble. While
    // another seat holds the turn, and my no-move hold is not up, the
    // face is null. Rule 4a is unchanged: for the whole hold the die
    // keeps the face and the colour of the roll that armed it, my own,
    // while the next seat's turn has begun underneath. With no seat, the
    // colour and the face stay what they were (C-377). The no-move hold
    // is only ever armed for my own seat, so a spectator has no separate
    // colour for it.
    final Color dieSeatColor = seat != null
        ? LudoColors.seats[seat.clamp(0, 3)]
        : LudoColors.seats[(turn?.seat ?? 0).clamp(0, 3)];
    final int? rawDieFace = _noMoveVisible
        ? _noMoveFace
        : ownRollHeld != null && seat != null
        ? ownRollHeld
        : (seat != null && (turn == null || turn.seat != seat))
        ? null
        : turn?.value;
    final int? dieFace = _boardDieFace(rawDieFace);
    // C-468 D7: the idle die under the board, while another seat holds
    // the turn and my no-move hold is not up. Full opacity otherwise.
    // C-571 D1: a finished room fades it for every viewer, the winner too.
    final bool fadeIdleDie =
        _roomIsFinished(room) ||
        (seat != null &&
            turn != null &&
            (turn.seat != seat || gateShut) &&
            !_noMoveVisible &&
            ownRollHeld == null);

    final (
      List<int>? trayFaces,
      List<TrayDieState>? trayStates,
      Color trayColor,
    ) = _rollTrayData(
      turn,
      seat,
    );
    // C-462 D6: the old `trayInteractive` flag, now only a label switch.
    final bool trayOwnMove = myAwaitMove && turn.legalByFace != null;
    // C-465 D4: my record, and a spectator's, stay in the row under the
    // board. Another seat's record is drawn in that seat's yard, so the
    // row under the board does not carry it.
    final int? recordSeat = trayFaces == null ? null : _rollRecordSeat(turn);
    final SeatRollRecord? boardRecord =
        trayFaces != null &&
            trayStates != null &&
            seat != null &&
            recordSeat != null &&
            recordSeat != seat
        ? SeatRollRecord(
            seat: recordSeat,
            faces: trayFaces,
            states: trayStates,
            seatColor: trayColor,
          )
        : null;

    return SizedBox.expand(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kSpace2,
          vertical: kSpace2,
        ),
        // C-402 decision 2: the column measures its own shortfall from
        // whatever height it actually has -- this `LayoutBuilder` sits under
        // `SafeArea` already, so both system insets are already out of
        // `constraints` by the time `_resolvePlayColumnMetrics` sees it.
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final _PlayColumnMetrics metrics = _resolvePlayColumnMetrics(
              context,
              loc,
              constraints.maxWidth,
              constraints.maxHeight,
            );
            final Widget header = RepaintBoundary(
              child: _playHeaderRow(
                loc,
                room,
                seat,
                turn,
                offlineTurnSeat,
                clampScale: metrics.textScaleClamp,
                stale: stale,
                seatLost: lost,
                gateShut: gateShut,
              ),
            );
            final Widget board = RepaintBoundary(
              key: _boardHostKey,
              child: LudoBoard(
                key: const Key('game-screen-board'),
                tokens: _tokensForBoard(room),
                seatsInPlay: _seatedSeatsOf(room),
                seatNames: names,
                awaySeats: <int, String>{
                  for (final SeatState s in room.seats)
                    if (_seatIsAway(s) &&
                        s.seat != seat &&
                        !room.retired.contains(s.seat))
                      s.seat: loc.gameSeatOffline(names[s.seat]!),
                },
                retiredSeats: room.retired.toSet(),
                seatPlaces: _placesOf(room),
                onAwayTap: _onAwayTap,
                awayTapSeats: _kickSeatsOf(room),
                // C-708 (PROTOCOL 33 item 8): the host opens the same sheet
                // from the name plate of any seat it may remove. Empty for
                // everyone else, who get no target at all.
                onNameTap: _onAwayTap,
                nameTapSeats: _kickSeatsOf(room),
                computerSeats: <int>{
                  for (final SeatState s in room.seats)
                    if (s.bot != null) s.seat,
                },
                seatCountries: <int, String>{
                  for (final SeatState s in room.seats)
                    if (s.country != null) s.seat: s.country!,
                },
                // One voice icon per seat, at the yard's outer edge.
                seatEdgeControls: _voiceSeatControls(room),
                youLabel: loc.seatYou,
                turnSeat: lost || gateShut ? null : turn?.seat,
                mySeat: seat,
                legal: legalTokens,
                autoMoveToken: _isEndHeld || lost
                    ? null
                    : _pendingAutoMoveToken,
                sentToken: _moveSentToken,
                onTokenStep: (int stepSeat, int token) =>
                    _onBoardTokenStep(controller, stepSeat),
                onMoveLanded: _onBoardMoveLanded,
                onTravelReset: _onBoardTravelReset,
                safeCue: _safeCue,
                facePick: lost ? null : _tokenFacePick(seat),
                onTokenTap: (int index) {
                  if (_isEndHeld) {
                    return;
                  }
                  if (_myTimeUp) {
                    FeedbackScope.of(context).play(FeedbackCue.invalidTap);
                    return;
                  }
                  _cancelPendingHoldForManualMove();
                  final TurnState? liveTurn = turn;
                  final int? k = liveTurn?.k;
                  if (liveTurn == null || k == null) {
                    return;
                  }
                  final List<FaceLegal>? legalByFace = liveTurn.legalByFace;
                  // K6: a server without the roll queue (`legalByFace`
                  // null) sends the byte-identical frame it always did.
                  if (legalByFace == null) {
                    _sendTokenMove(index, k, face: null);
                    return;
                  }
                  // C-462 D2. F is this token's faces, in legalByFace
                  // order. The cue plays only when something is sent
                  // or a picker opens, never when a picker closes.
                  final List<int> faces = _facesForToken(legalByFace, index);
                  final bool openHere =
                      _facePick != null && _facePick!.token == index;
                  if (faces.length >= 2 && openHere) {
                    setState(() {
                      _facePick = null;
                    });
                    return;
                  }
                  if (faces.length >= 2) {
                    setState(() {
                      _facePick = _OpenFacePick(
                        token: index,
                        k: liveTurn.k,
                        queue: List<int>.from(liveTurn.queue),
                        faces: faces,
                      );
                    });
                    FeedbackScope.of(context).play(FeedbackCue.tap);
                    // C-518 D3: the picker's own label, once per open.
                    _announce(
                      AppLocalizations.of(context).facePickerLabel(index + 1),
                    );
                    return;
                  }
                  if (faces.length == 1) {
                    _sendTokenMove(index, k, face: faces.single);
                  }
                },
                onIllegalTokenTap: (int index) {
                  // Today's illegal tap, and an open picker closes with
                  // it (C-462 D2). The cue is the one this tap already
                  // played; closing adds none.
                  FeedbackScope.of(context).play(FeedbackCue.invalidTap);
                  if (_facePick != null) {
                    setState(() {
                      _facePick = null;
                    });
                  }
                },
                overlay: BoardStickerOverlay(
                  mySeat: seat,
                  names: seatLabelsFor(context, room.seats),
                  gloat: _gloat,
                  stuck: lost ? null : _stuckHome.shown,
                  child: _thrownDieOverlay(seat),
                ),
                seatDice: _seatDiceOf(room),
                seatRecord: boardRecord,
                gloat: _gloat,
                chatPop: _chat == null
                    ? null
                    : BoardChatPop(seat: _chat!.seat, serial: _chat!.serial),
                hint: lost ? null : _shownHint?.move,
                hintNamesFace: lost ? false : (_shownHint?.namesFace ?? false),
              ),
            );
            // K1: the tray sits on the die's own row, after it in reading
            // order -- a plain Row under the ambient Directionality already
            // mirrors that for Arabic, nothing here flips it by hand.
            // The corner controls (the quick message button over the mic)
            // stand at the bottom end of the table, in thumb reach.
            // While my own roll queue is in the tray, the tray keeps the
            // whole row (its tiles stay 48 dp): the corner then holds the mic
            // alone, smaller, under the tray's row, and no reserve is taken
            // from the row.
            final bool trayUp = trayFaces != null && boardRecord == null;
            // The corner's room on a phone: from the painted board's bottom
            // (the board is the largest square in its rectangle, centred, so
            // a rectangle taller than it is wide leaves free height under
            // it) down to the notice line. Chat over a 64 dp mic when that
            // holds both; then over a 48 dp mic; else the two side by side
            // at 48 dp. Large screens always take the first, in their free
            // corner.
            final bool phone =
                MediaQuery.sizeOf(this.context).shortestSide <
                _largeScreenShortestSide;
            final double lowerHeight = metrics.noticeHeight + metrics.noticeGap;
            final double boardRect = constraints.hasBoundedHeight
                ? constraints.maxHeight -
                      metrics.headerHeight -
                      metrics.headerGap -
                      metrics.boardGap -
                      _dieRowHeight -
                      metrics.dieGap -
                      lowerHeight
                : 0;
            final double underBoard = math.max(
              0.0,
              (boardRect - math.min(constraints.maxWidth, boardRect)) / 2,
            );
            final double zone =
                underBoard + metrics.boardGap + _dieRowHeight + metrics.dieGap;
            final bool roomy = !phone || zone >= kCornerColumnHeight;
            final bool stacked =
                roomy || zone >= kCornerChatSize + kSpace2 + kCornerMicSmall;
            final double micSize = trayUp || !roomy
                ? kCornerMicSmall
                : kCornerMicSize;
            final bool cornerShows =
                !stale &&
                (_showsVoiceMic || _showsChatButton(widget.controller, room));
            final double trail = !cornerShows || trayUp
                ? 0
                : (stacked ? micSize : kCornerChatSize + kSpace2 + micSize) +
                      kSpace2;
            final bool cornerChat =
                !stale && !trayUp && _showsChatButton(widget.controller, room);
            final double cornerHeight = stacked && cornerChat
                ? kCornerChatSize + kSpace2 + micSize
                : micSize;
            // Where the mic's line stands: just over the corner, measured
            // from the foot of the screen's body (its padding included).
            _cornerTop =
                kSpace2 + (trayUp || !phone ? 0 : lowerHeight) + cornerHeight;
            Widget dieRow({bool wrapTray = false, double? sideMaxWidth}) =>
                _dieRow(
                  room,
                  seat,
                  loc,
                  turn,
                  fadeIdleDie,
                  dieFace,
                  dieSeatColor,
                  rollEnabled,
                  metrics,
                  trayFaces,
                  trayStates,
                  trayColor,
                  boardRecord,
                  trayOwnMove,
                  ownRollHeld,
                  wrapTray: wrapTray,
                  sideMaxWidth: sideMaxWidth,
                  trail: sideMaxWidth == null ? trail : 0,
                );
            final Widget notice = RepaintBoundary(
              child: _belowDieNoticeSlot(
                loc,
                offlineTurnSeat,
                names,
                clampScale: metrics.textScaleClamp,
                offerReserve: _isSharedRuleset(room.rules.ruleset)
                    ? _offerSlotHeight(
                        context,
                        _clampedScaler(context, metrics.textScaleClamp),
                        constraints.maxWidth,
                        loc,
                      )
                    : 0,
              ),
            );

            Widget column() => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                SizedBox(height: metrics.headerGap),
                Expanded(child: board),
                SizedBox(height: metrics.boardGap),
                dieRow(),
                SizedBox(height: metrics.dieGap),
                notice,
                SizedBox(height: metrics.noticeGap),
              ],
            );

            // The corner stands over the notice line, so the line keeps its
            // whole width; while my own roll queue holds the die row, at the
            // very foot, under the tray's row. Large screens: at the foot.
            if (!stale) {
              _planCorner(
                cornerShows
                    ? (
                        trayUp: trayUp,
                        stacked: stacked,
                        micSize: micSize,
                        bottom: trayUp || !phone ? 0.0 : lowerHeight,
                      )
                    : null,
              );
            }

            // C-667 D3: a phone keeps the column it always had.
            final Size screen = MediaQuery.sizeOf(this.context);
            if (screen.shortestSide < _largeScreenShortestSide) {
              return column();
            }
            // C-667 D1/D2 r2: both large layouts are one column of header,
            // play area, notice and the height a lift gives back, so the
            // header and the notice keep their place in the tree (and their
            // State) when the device turns. Only the play area differs, and
            // what it holds that carries State (the board, the die, the
            // tray, the hint control) is global-keyed.
            Widget largeColumn(Widget playArea, double lift) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                SizedBox(height: metrics.headerGap),
                Expanded(child: playArea),
                SizedBox(height: metrics.dieGap),
                notice,
                SizedBox(height: metrics.noticeGap),
                // C-667 D2: the height the lift gives back sits under the
                // notice, so the die band rides up by exactly that much.
                if (lift > 0) SizedBox(height: lift),
              ],
            );
            // Today's play area: the board over the die band.
            Widget stackedPlayArea() => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: board),
                SizedBox(height: metrics.boardGap),
                dieRow(),
              ],
            );
            // The body is the last thing in the screen's SafeArea, so the
            // column's bottom edge is the screen's bottom less the system
            // chrome that SafeArea and the keyboard take, and the padding
            // this column sits in.
            final double columnBottom =
                screen.height -
                MediaQuery.paddingOf(this.context).bottom -
                MediaQuery.viewInsetsOf(this.context).bottom -
                kSpace2;
            if (screen.height >= screen.width) {
              // C-667 D2: the die's bottom edge is at most 0.9 of the screen
              // height. Where today's column already honours that nothing
              // moves; otherwise the lift comes out of the board's own
              // rectangle (the painted board is the largest square in it,
              // so a rectangle taller than its square gives the lift away
              // without the board shrinking).
              final double dieBottom =
                  columnBottom -
                  metrics.noticeGap -
                  metrics.noticeHeight -
                  metrics.dieGap;
              final double over =
                  dieBottom - screen.height * _largeDieBottomFraction;
              final double boardHeight =
                  constraints.maxHeight -
                  metrics.headerHeight -
                  metrics.headerGap -
                  metrics.boardGap -
                  _dieRowHeight -
                  metrics.dieGap -
                  metrics.noticeHeight -
                  metrics.noticeGap;
              final double lift = over <= 0
                  ? 0
                  : math.min(
                      over + _liftRoundingMargin,
                      math.max(0.0, boardHeight - _boardFloor),
                    );
              return largeColumn(stackedPlayArea(), lift);
            }
            // C-667 D1: the band leaves the column for the free space beside
            // the board. The board region takes the height the band and its
            // gap used to take; when the end side cannot hold the band the
            // region is today's column of board, gap and band.
            final HintControlState? hintState = _hintControlState(room, seat);
            final bool hinted = hintState != null && seat != null;
            final double lead = hinted ? kHintHitWidth + kSpace2 : 0;
            return largeColumn(
              LayoutBuilder(
                builder: (BuildContext _, BoxConstraints region) {
                  final _SideBandPlan? plan = _planSideBand(
                    regionWidth: region.maxWidth,
                    regionHeight: region.maxHeight,
                    regionTop:
                        columnBottom -
                        metrics.noticeGap -
                        metrics.noticeHeight -
                        metrics.dieGap -
                        region.maxHeight,
                    screenHeight: screen.height,
                    lead: lead,
                  );
                  if (plan == null) {
                    return stackedPlayArea();
                  }
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Center(
                        child: SizedBox.square(
                          dimension: plan.boardSide,
                          child: board,
                        ),
                      ),
                      // The group is centred in the whole free space beside
                      // the board, from the board's end edge to the screen's
                      // (the column's padding included), and is as wide as
                      // what it shows.
                      PositionedDirectional(
                        end: -kSpace2,
                        // The group starts where the mark's headroom does,
                        // so the die itself stays at its planned height.
                        top: plan.dieTop - _noMoveMarkReach,
                        width: plan.sideSpace,
                        child: Center(
                          heightFactor: 1,
                          child: dieRow(
                            wrapTray: plan.wrapTray,
                            sideMaxWidth: plan.sideWidth,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              0,
            );
          },
        ),
      ),
    );
  }

  /// C-250 rule 1: one row between the pip strip and the board, the same
  /// height in every playing state and both locales -- rule 2's chip and
  /// rule 3's countdown ring are what the row holds, and both read
  /// straight off `room.turn`, so none of the die's own overlays (the
  /// tumble, the no-move mark) have to be threaded through here. The chip
  /// sits at the row's logical start and the ring at its end; a `Row`
  /// under the ambient `Directionality` mirrors that for Arabic on its
  /// own, nothing here flips anything by hand.
  ///
  /// C-339 decision 3: at the system's default text size this row is
  /// still exactly the old fixed 44 holding a one-line banner -- that
  /// case returns the literal constant, not a computed value, so it can
  /// never drift from it by a rounding hair. Above that scale the row's
  /// height grows, but only with the scale itself (`_headerRowHeightFor`
  /// never reads `room` or `turn`): the same number for a given scale in
  /// every state, so the board underneath never jumps as the turn
  /// changes. What it grows to is measured, not guessed -- the banner's
  /// own font at the ambient scale, two lines of it (decision 3's "the
  /// banner may take two lines there") plus the chip's fixed vertical
  /// padding, since two lines is what a banner that no longer fits one
  /// line at the chip's width (decision 3's own defect) can need, in
  /// every state alike. The countdown ring itself is untouched by any of
  /// this (the measurement found it "fine at every scale"); it keeps the
  /// old fixed 44 box under its own name, `_countdownRingSize`, below.
  ///
  /// C-391 decision 2: past the clamp the banner and the below-die notice
  /// stop growing -- both are laid out at the clamped scale
  /// [_PlayColumnMetrics.textScaleClamp] resolves to, never the raw system
  /// one, so a system scale past it no longer costs the board anything
  /// more than it already has. Every reader of the system scale on this
  /// row and on the notice is handed that same resolved clamp, so the
  /// row's own height and the banner's own painted size can never disagree
  /// about what scale either was laid out at.
  static const double _headerRowHeightAtRest = 44;
  static const double _countdownRingSize = 44;

  /// C-391's own clamp: the ceiling [_resolvePlayColumnMetrics] starts
  /// from and only comes down from under C-402 decision 3.
  static const double _playColumnTextScaleClamp = 1.5;

  /// C-402 decision 3: how far down from [_playColumnTextScaleClamp] the
  /// header and notice clamp is allowed to come, and no further, once the
  /// gaps alone (down to their own floor of 4 each) still leave the board
  /// short.
  static const double _playColumnTextScaleClampFloor = 1.3;

  /// The die row's own height never moves with the clamp or the shape:
  /// `GameDie` paints at a fixed 72dp regardless of text scale, and the
  /// tray's own dice are smaller still, so the `Row` around them always
  /// settles on the die's height. [_resolvePlayColumnMetrics] needs that
  /// number to know what the header, the gaps and the notice leave the
  /// board.
  static const double _dieRowHeight = 72;

  /// C-391's own floor, carried forward by C-402 decision 1.
  static const double _boardFloor = 324;

  /// C-667: the shortest side, in logical px, from which the screen counts as
  /// large. A phone is under it and keeps the column it always had (D3).
  static const double _largeScreenShortestSide = 600;

  /// C-667 D2: the die's bottom edge on a large portrait screen is at most
  /// this fraction of the screen height.
  static const double _largeDieBottomFraction = 0.9;

  /// C-667 D2: half a logical pixel on top of the lift, so a die that
  /// lands on the line by rounding still lands inside it.
  static const double _liftRoundingMargin = 0.5;

  /// C-667 D1 r2: how far the no-move mark hangs past the die's top and its
  /// physical right while it shows. C-679: the side group reserves this at
  /// all times, shown or not, so its width and the die's place never change
  /// when the mark comes and goes.
  double get _noMoveMarkReach =>
      deadBadgeRect(const Size.square(_dieRowHeight)).right - _dieRowHeight;

  /// C-667 D1: where the die's centre sits on a large landscape screen, as a
  /// fraction of the screen height, and the band it may move in when the
  /// board region leaves it no room at the preferred height.
  static const double _sideDieCentre = 0.65;
  static const double _sideDieCentreMin = 0.55;
  static const double _sideDieCentreMax = 0.75;

  /// C-667 D1: the widest tray the band is planned for, three tiles at their
  /// natural width. The side space is judged against this, not against the
  /// live queue, so the die does not move when the queue grows or empties.
  static const double _sideTrayWidth = 3 * kRollTraySlot + 2 * kSpace2;

  /// The one clamp every reader of the system scale on the header row and
  /// the notice goes through, at whatever `clampScale`
  /// [_resolvePlayColumnMetrics] settled this build on.
  TextScaler _clampedScaler(BuildContext context, double clampScale) {
    return MediaQuery.textScalerOf(context).clamp(maxScaleFactor: clampScale);
  }

  double _headerRowHeightFor(BuildContext context, TextScaler scaler) {
    final double scaleFactor = scaler.scale(100.0) / 100.0;
    if (scaleFactor <= 1.0) {
      return _headerRowHeightAtRest;
    }
    // The banner itself sets no fontSize of its own (only `fontWeight`), so
    // it paints at whatever the ambient `DefaultTextStyle` resolves to --
    // which, under the real tree, is the `Scaffold`'s own `Material`
    // setting it from `Theme.of(context).textTheme.bodyMedium`
    // (`Material.build`), not whatever `DefaultTextStyle.of(context)`
    // would answer from here, above that `Material`.
    final TextStyle bannerStyle = Theme.of(context).textTheme.bodyMedium!;
    final TextPainter template = TextPainter(
      text: TextSpan(text: ' ', style: bannerStyle),
      textDirection: Directionality.of(context),
      textScaler: scaler,
    );
    final double oneLine = template.preferredLineHeight;
    template.dispose();
    final double contentHeight = math.max(kSpace2, oneLine * 2);
    return contentHeight + kSpace1 * 2;
  }

  /// C-592 D3: the live room's host seat for the end card, or null when
  /// there is no room or the seat is not one of the four.
  int? _liveHostSeat(RoomController controller) {
    final int? host = controller.room?.hostSeat;
    return host != null && host >= 0 && host <= 3 ? host : null;
  }

  /// C-656: the line of a ruleset notice in the below-die slot. A place is
  /// a gold disc carrying its number, then the words; a release for me leads
  /// with the green ring the legal pieces wear; the rest are the words alone.
  /// Each fades in rather than appearing.
  Widget _rulesetNoticeRow(
    AppLocalizations loc,
    _RulesetNotice notice,
    TextScaler scaler,
  ) {
    final Widget? lead;
    switch (notice.kind) {
      case _RulesetNoticeKind.finishedMine:
      case _RulesetNoticeKind.finishedOther:
        lead = Container(
          width: _seatMovedDisc,
          height: _seatMovedDisc,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: LudoColors.gold,
            shape: BoxShape.circle,
          ),
          child: Text(
            notice.place.toString(),
            textScaler: TextScaler.noScaling,
            style: const TextStyle(
              color: LudoColors.ink,
              fontSize: _seatMovedDisc * 0.7,
              fontWeight: FontWeight.w800,
              height: 1,
            ),
          ),
        );
      case _RulesetNoticeKind.releaseMine:
        lead = Container(
          width: _seatMovedDisc,
          height: _seatMovedDisc,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: LudoColors.success, width: 3),
          ),
        );
      default:
        lead = null;
    }
    // The shared release's notices carry a name and a sentence: they may take
    // a second line. The slot reserves it in a 2026-12 room.
    final bool twoLines =
        notice.kind == _RulesetNoticeKind.releaseDeclined ||
        notice.kind == _RulesetNoticeKind.releaseTakenOthers ||
        notice.kind == _RulesetNoticeKind.releaseTakenGranted ||
        notice.kind == _RulesetNoticeKind.releaseBanked;
    final bool gold =
        notice.kind == _RulesetNoticeKind.finishedMine ||
        notice.kind == _RulesetNoticeKind.finishedOther;
    final Widget row = Row(
      key: notice.key,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (lead != null) ...<Widget>[lead, const SizedBox(width: kSpace1)],
        Flexible(
          child: Text(
            _rulesetNoticeLine(loc, notice),
            textAlign: TextAlign.center,
            textScaler: scaler,
            maxLines: twoLines ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: gold
                ? TextStyle(
                    color: LudoColors.goldInk,
                    fontWeight: FontWeight.w700,
                  )
                : null,
          ),
        ),
      ],
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      return row;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey<_RulesetNotice>(notice),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      // A small pop, never a fade: the notice is legible from its first
      // frame, the motion only says it has just happened.
      builder: (BuildContext context, double t, Widget? child) =>
          Transform.scale(scale: 0.9 + 0.1 * t, child: child),
      child: row,
    );
  }

  /// C-592 D2: the disc of the seat-moved row, like the ready chips of C-585.
  static const double _seatMovedDisc = 16;

  /// C-592 D2: the seat-moved line, the new seat's mark on a disc of its
  /// colour and then the words, one line. [key] is null for the invisible
  /// placeholder that reserves the slot's height.
  Widget _seatMovedRow(
    AppLocalizations loc,
    int seat,
    TextScaler scaler, {
    Key? key,
  }) {
    final Widget row = Row(
      key: key,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: _seatMovedDisc,
          height: _seatMovedDisc,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: LudoColors.seats[seat],
            shape: BoxShape.circle,
          ),
          child: SeatMark(seat: seat, size: 10),
        ),
        const SizedBox(width: kSpace1),
        Flexible(
          child: Text(
            loc.gameSeatMoved(kSeatColourWords[seat]!),
            textAlign: TextAlign.center,
            textScaler: scaler,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    if (key == null || MediaQuery.disableAnimationsOf(context)) {
      return row;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      builder: (BuildContext context, double opacity, Widget? child) =>
          Opacity(opacity: opacity, child: child),
      child: row,
    );
  }

  /// The below-die notice slot reserves whichever of its placeholder
  /// strings (C-250 rule 4; C-426 D5 adds the two timer-played lines)
  /// paints taller at the given scale and width -- the same strings and
  /// the same style `_belowDieNoticeSlot` lays them out with, so this
  /// never guesses a height Flutter would not itself have settled the
  /// real `Stack` on.
  double _noticeHeightFor(
    BuildContext context,
    TextScaler scaler,
    double maxWidth,
    AppLocalizations loc,
  ) {
    final TextStyle style = Theme.of(context).textTheme.bodyMedium!;
    final TextDirection direction = Directionality.of(context);
    double heightOf(String text, {int? maxLines}) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textAlign: TextAlign.center,
        textDirection: direction,
        textScaler: scaler,
        maxLines: maxLines,
        ellipsis: maxLines != null ? '…' : null,
      );
      painter.layout(maxWidth: maxWidth);
      final double height = painter.height;
      painter.dispose();
      return height;
    }

    return math.max(
      math.max(
        math.max(
          // C-474 A2: the reason lines are measured unbounded, exactly as
          // the plain line is, so the slot is the tallest of them (C-568 adds
          // the third-six line).
          math.max(heightOf(loc.gameNoMove), heightOf(loc.gameSeatOffline(''))),
          math.max(
            math.max(
              heightOf(loc.gameNoMoveNeedSix),
              heightOf(loc.gameNoMoveNeedExact),
            ),
            heightOf(loc.gameNoMoveThreeSixes),
          ),
        ),
        // C-426 D5 (order 428): these two measure at `maxLines: 1`, matching
        // the live Text widgets below -- the slot's own rest height must
        // never be able to grow from either one wrapping to a second line.
        math.max(
          heightOf(loc.gameTimerPlayedMine, maxLines: 1),
          heightOf(loc.gameTimerPlayedOther(''), maxLines: 1),
        ),
      ),
      math.max(
        // C-586 D3: the two other-seat dead-end lines, measured the same way.
        math.max(
          heightOf(loc.gameNoMoveOther(''), maxLines: 1),
          heightOf(loc.gameThreeSixesOther(''), maxLines: 1),
        ),
        // C-592 D2: the seat-moved row, one line beside its 16 dp disc.
        math.max(
          heightOf(loc.gameSeatMoved('yellow'), maxLines: 1),
          _seatMovedDisc,
        ),
      ),
    );
  }

  /// C-402 decision 2 replaces the scale-keyed ramp the old
  /// `_playColumnGap` used (tuned on one phone, so it gave back nothing on
  /// a short one and too little on a tall one) with a measured one: how
  /// much height the header, the die row and the notice leave out of what
  /// the column's own `LayoutBuilder` constraint actually has is compared
  /// against the 324 floor, and the four gaps give back exactly that
  /// shortfall -- shared in proportion to each gap's own room above the
  /// shared floor of 4, never below it. At or over the floor with every
  /// gap nominal, nothing shrinks (decision 6).
  ///
  /// C-402 decision 3: if the gaps at 4 each still leave the board short,
  /// the clamp itself is walked down from [_playColumnTextScaleClamp]
  /// toward [_playColumnTextScaleClampFloor] -- never further, and only as
  /// far as the floor needs -- which shrinks the header and the notice
  /// (both growers under C-391 decision 2) and gives the board back the
  /// rest. Both quantities only grow with the clamp, never shrink it, so
  /// a bisection against the one shortfall equation finds the highest
  /// clamp (the smallest shrink) that still reaches 324.
  _PlayColumnMetrics _resolvePlayColumnMetrics(
    BuildContext context,
    AppLocalizations loc,
    double maxWidth,
    double maxHeight,
  ) {
    const double headerGap = kSpace2;
    const double boardGap = kSpace4;
    const double dieGap = kSpace2;
    const double noticeGap = kSpace2;
    const double nominalSum = headerGap + boardGap + dieGap + noticeGap;
    const double gapFloorEach = 4.0;
    const double gapFloorSum = gapFloorEach * 4;

    if (!maxHeight.isFinite || !maxWidth.isFinite) {
      // Unbounded height (a test harness or a scrolling parent): nothing
      // to measure against, so nominal gaps at the ceiling clamp.
      return const _PlayColumnMetrics(
        textScaleClamp: _playColumnTextScaleClamp,
        headerGap: headerGap,
        boardGap: boardGap,
        dieGap: dieGap,
        noticeGap: noticeGap,
      );
    }

    final TextScaler systemScaler = MediaQuery.textScalerOf(context);
    double fixedCostAt(double clamp) {
      final TextScaler scaler = systemScaler.clamp(maxScaleFactor: clamp);
      return _headerRowHeightFor(context, scaler) +
          _dieRowHeight +
          _noticeHeightFor(context, scaler, maxWidth, loc);
    }

    final double neededForFloor = maxHeight - _boardFloor - gapFloorSum;
    double clamp = _playColumnTextScaleClamp;
    if (fixedCostAt(clamp) > neededForFloor) {
      double lo = _playColumnTextScaleClampFloor;
      double hi = clamp;
      if (fixedCostAt(lo) > neededForFloor) {
        // Even at the clamp's floor, with every gap at 4, this shape
        // cannot reach 324 (s6, width-bound anyway). Stop at 1.3.
        clamp = lo;
      } else {
        for (int i = 0; i < 32; i++) {
          final double mid = (lo + hi) / 2;
          if (fixedCostAt(mid) <= neededForFloor) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        clamp = lo;
      }
    }

    final double fixedCost = fixedCostAt(clamp);
    final double gapSum = (maxHeight - fixedCost - _boardFloor).clamp(
      gapFloorSum,
      nominalSum,
    );
    final double give = nominalSum - gapSum;
    const double room = nominalSum - gapFloorSum;
    double gapFor(double nominal) {
      if (give <= 0) {
        return nominal;
      }
      return nominal - give * ((nominal - gapFloorEach) / room);
    }

    final TextScaler settled = systemScaler.clamp(maxScaleFactor: clamp);
    return _PlayColumnMetrics(
      textScaleClamp: clamp,
      headerGap: gapFor(headerGap),
      boardGap: gapFor(boardGap),
      dieGap: gapFor(dieGap),
      noticeGap: gapFor(noticeGap),
      headerHeight: _headerRowHeightFor(context, settled),
      noticeHeight: _noticeHeightFor(context, settled, maxWidth, loc),
    );
  }

  /// C-667 D1. Where the die band goes on a large landscape screen: in the
  /// space the board leaves on the end side, the board centred in its region
  /// as the painted board always was. [lead] is what the band keeps clear at
  /// its start (the hint control). The tray stays beside the die when the side space holds die, tray and lead, and
  /// wraps under the die when it only holds die and lead; narrower than that
  /// is null, today's column. [regionTop] is the region's top edge in screen
  /// coordinates, which is what the die's height on the screen is measured
  /// from. The band keeps [kSpace2] clear of the board on its start side.
  static _SideBandPlan? _planSideBand({
    required double regionWidth,
    required double regionHeight,
    required double regionTop,
    required double screenHeight,
    required double lead,
  }) {
    if (!regionWidth.isFinite || !regionHeight.isFinite) {
      return null;
    }
    final double boardSide = math.min(regionWidth, regionHeight);
    final double sideWidth = (regionWidth - boardSide) / 2 - kSpace2;
    final bool beside =
        sideWidth >= lead + _dieRowHeight + kSpace2 + _sideTrayWidth;
    final bool wrapTray = !beside;
    if (wrapTray && sideWidth < lead + _dieRowHeight) {
      return null;
    }
    final double bandHeight = beside
        ? _dieRowHeight
        : _dieRowHeight + kSpace2 + kRollTraySlot;
    final double half = _dieRowHeight / 2;
    final double lowest = math.max(
      screenHeight * _sideDieCentreMin + _liftRoundingMargin,
      regionTop + half,
    );
    final double highest = math.min(
      screenHeight * _sideDieCentreMax - _liftRoundingMargin,
      regionTop + regionHeight - bandHeight + half,
    );
    if (lowest > highest) {
      return null;
    }
    final double centre = (screenHeight * _sideDieCentre).clamp(
      lowest,
      highest,
    );
    return _SideBandPlan(
      boardSide: boardSide,
      sideSpace: sideWidth + 2 * kSpace2,
      sideWidth: sideWidth,
      dieTop: centre - half - regionTop,
      wrapTray: wrapTray,
    );
  }

  Widget _playHeaderRow(
    AppLocalizations loc,
    RoomSnapshot room,
    int? seat,
    TurnState? turn,
    SeatState? offlineTurnSeat, {
    required double clampScale,
    bool stale = false,
    bool seatLost = false,
    bool gateShut = false,
  }) {
    // C-637 D5a: a lost seat has no turn to announce and no clock. The row
    // keeps its height so the board does not move.
    if (seatLost) {
      return SizedBox(
        height: _headerRowHeightFor(
          context,
          _clampedScaler(context, clampScale),
        ),
      );
    }
    // C-417 D4: the glow is visible exactly while `_autoMoveTimer` is the
    // real 1500ms countdown -- it is only armed (`_startAutoMoveTimer`)
    // once C-408's own wait for the held token's walk has let it start,
    // the same frame board.dart's own `atRestAtTruth` lets the glow (and
    // the arc nested inside it) actually draw.
    final bool autoMoveVisible = !_isEndHeld && _autoMoveTimer != null;
    final bool settling = turn?.settling ?? false;
    final String bannerText = _turnBannerText(
      loc,
      room,
      seat,
      seatLabelsFor(context, room.seats),
      stale: stale,
      timeUp: _myTimeUp,
      autoMoveVisible: autoMoveVisible,
      extraRoll: turn == null ? null : _extraRoll[turn.seat],
      held: _heldBannerText,
      gateShut: gateShut,
      previousSeat: _gatePreviousSeat,
    );
    // C-579 D5: the line a settling turn is allowed to hold is the one the
    // last build whose turn was not settling showed. C-660 M3: the line a
    // shut gate shows is not one a later turn may hold.
    if (!settling && !gateShut) {
      _heldBannerText = bannerText;
    }
    final int turnSeat = turn?.seat ?? seat ?? 0;
    // C-660 M3: on the new seat's own phone the row is drawn in the colour of
    // the seat whose turn just ended, with no my-turn styling, until the gate
    // opens. The countdown ring keeps the new seat's colour (C-657 G2).
    final int? previousSeat = _gatePreviousSeat;
    final bool shutForMe = gateShut && turn != null && turn.seat == seat;
    final Color ringSeatColor = LudoColors.seats[turnSeat.clamp(0, 3)];
    final Color seatColor = shutForMe && previousSeat != null
        ? LudoColors.seats[previousSeat.clamp(0, 3)]
        : ringSeatColor;
    final bool myTurn = !gateShut && turn != null && turn.seat == seat;
    final bool offline = offlineTurnSeat != null;
    final bool turnIsComputer =
        !gateShut && turn != null && _isComputerSeat(room, turn.seat);
    final TextScaler scaler = _clampedScaler(context, clampScale);
    final double headerRowHeight = _headerRowHeightFor(context, scaler);
    final int bannerMaxLines = headerRowHeight > _headerRowHeightAtRest ? 2 : 1;

    return SizedBox(
      height: headerRowHeight,
      child: Row(
        children: [
          Expanded(
            child: DecoratedBox(
              key: const Key('game-header-chip'),
              decoration: BoxDecoration(
                color: seatColor.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(kRadiusControl),
                // Rule 2's second signal on my own turn: an outline in my
                // own colour, on top of the chip's own tint, not only the
                // colour itself (doctrine P9).
                border: myTurn ? Border.all(color: seatColor, width: 2) : null,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: kSpace3,
                  vertical: kSpace1,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DecoratedBox(
                      key: const Key('game-header-chip-dot'),
                      decoration: BoxDecoration(
                        color: seatColor,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox(width: kSpace2, height: kSpace2),
                    ),
                    const SizedBox(width: kSpace2),
                    // Rule 4's last line: the chip also carries an offline
                    // icon while the turn seat is offline.
                    if (offline) ...[
                      Icon(Icons.wifi_off, size: kSpace4, color: seatColor),
                      const SizedBox(width: kSpace1),
                    ],
                    Expanded(
                      child: _turnLineText(
                        bannerText,
                        // C-708 (doctrine P3): a computer's turn line starts
                        // with the robot mark, so its turn is never read as
                        // a person's.
                        computerMark: turnIsComputer
                            ? Semantics(
                                key: const Key('game-header-chip-bot'),
                                label: loc.seatOriginBot,
                                child: ExcludeSemantics(
                                  child: Icon(
                                    Icons.smart_toy_rounded,
                                    size: kSpace4,
                                    color: seatColor,
                                  ),
                                ),
                              )
                            : null,
                        maxLines: bannerMaxLines,
                        // C-391 decision 2: the banner's own text is laid
                        // out at the clamped scale, not the ring's or the
                        // board's ambient one, so it never asks this row
                        // for more than `_headerRowHeightFor` already
                        // measured it at.
                        scaler: scaler,
                        style: TextStyle(
                          fontWeight: myTurn
                              ? FontWeight.w700
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (turn != null && room.state == RoomState.playing) ...[
            const SizedBox(width: kSpace2),
            ValueListenableBuilder<int>(
              valueListenable: _countdownRemaining,
              builder: (BuildContext context, int remaining, Widget? _) =>
                  RepaintBoundary(
                    child: _countdownBlock(
                      loc,
                      room,
                      turn,
                      ringSeatColor,
                      remaining,
                      isMine: myTurn && !stale,
                    ),
                  ),
            ),
          ],
        ],
      ),
    );
  }

  /// C-250 rule 3 / amendment run 72 (rule 9): the ring depletes with the
  /// turn and turns `LudoColors.error` for the last 10s (the last 3s when
  /// the running segment is itself 10s or shorter, C-495); the Text keyed
  /// `game-screen-turn-countdown` shows only the bare seconds so it fits on
  /// one line inside the ring, and the sentence that used to sit there
  /// moves to the `game-header-countdown-semantics` label, with the
  /// visible digits excluded so TalkBack does not read it twice.
  Widget _countdownBlock(
    AppLocalizations loc,
    RoomSnapshot room,
    TurnState turn,
    Color seatColor,
    int remaining, {
    required bool isMine,
  }) {
    // C-495 decision 3: the ring measures the segment that is running (an
    // away seat's is 10s, not the room's turn length). An old server sends
    // no segment, so the room's turn length stands in for it.
    final int? segmentMs = turn.segmentMs;
    final int budget = (segmentMs != null && segmentMs > 0)
        ? (segmentMs + 999) ~/ 1000
        : room.rules.turnSeconds;
    final bool shortClock = budget <= 10;
    final bool runningOut = shortClock ? remaining <= 3 : remaining <= 10;
    final Color ringColor = runningOut ? LudoColors.error : seatColor;
    final double remainingFraction = budget > 0
        ? (remaining / budget).clamp(0.0, 1.0)
        : 0.0;
    // C-554 D1: at zero the server has not yet moved on, so the digits give
    // way to a turning hourglass that says the time is up.
    final bool timeUp = remaining == 0;

    final double strokeWidth = runningOut
        ? _CountdownRingPainter.warningStrokeWidth
        : _CountdownRingPainter.restStrokeWidth;
    // C-610 D1: the digits' box must sit inside the ring's inner edge with
    // 1 dp to spare, at any text scale. A box of side
    // sqrt(2) * (inner radius - 1) has its whole diagonal inside that
    // circle, so the scaleDown FittedBox below shrinks the digits only
    // when the scaler has made them larger than that square, and never
    // grows them past what the scaler asked for.
    final double digitsSide =
        math.sqrt2 * (_countdownRingSize / 2 - strokeWidth - 1);

    final Widget face = Stack(
      alignment: Alignment.center,
      children: [
        _CountdownRing(
          key: const Key('game-header-countdown-ring'),
          color: ringColor,
          remainingFraction: remainingFraction,
          strokeWidth: strokeWidth,
        ),
        ExcludeSemantics(
          child: timeUp
              ? _TimeUpHourglass(color: ringColor)
              : SizedBox(
                  width: digitsSide,
                  height: digitsSide,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      loc.gameTurnCountdownDigits(remaining),
                      key: const Key('game-screen-turn-countdown'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: ringColor,
                        fontWeight: runningOut
                            ? FontWeight.w800
                            : FontWeight.w600,
                        fontSize: kTypeLabel,
                        height: 1,
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );

    return Semantics(
      key: const Key('game-header-countdown-semantics'),
      label: timeUp ? loc.gameTurnTimeUp : loc.gameTurnCountdown(remaining),
      child: SizedBox(
        width: _countdownRingSize,
        height: _countdownRingSize,
        // C-586 D6: in the last seconds the ring and the digits share one
        // wrapper that beats once per shown second, so the warning does not
        // rest on the colour switch alone (seat 0 is already red).
        child: runningOut
            ? _CountdownWarning(
                key: const Key('game-header-countdown-warning'),
                second: remaining,
                beats: !timeUp,
                isMine: isMine,
                child: face,
              )
            : face,
      ),
    );
  }

  /// C-250 rule 4: the fixed notice slot below the die, shared by the
  /// no-move notice and the seat-offline line rather than giving each its
  /// own reserved space above the board the way the pre-C-250 shape did.
  /// C-426 D5 (order 428) adds the two timer-played lines to the same
  /// slot, at a fixed priority, highest first: `game-no-move-notice`,
  /// `game-seat-moved-notice` (C-592 D2), `game-no-move-other-notice` (C-586 D3), `game-timer-played-other-notice`, `game-screen-turn-seat-offline`,
  /// `game-timer-played-notice`. A lower one comes back on its own the
  /// moment a higher one's own condition ends, since this method reads
  /// live state on every build rather than latching a choice. The slot is
  /// sized for the tallest of its placeholder strings (`_noticeHeightFor`)
  /// so switching between any of them never resizes anything underneath.
  /// D5's "each line is one line": the two timer-played lines (and their
  /// own placeholders, measured the same way in `_noticeHeightFor`) carry
  /// `maxLines: 1` and an ellipsis, so neither can ever claim a second
  /// line at rest and move the board underneath -- the two pre-existing
  /// lines are untouched.
  Widget _belowDieNoticeSlot(
    AppLocalizations loc,
    SeatState? offlineTurnSeat,
    Map<int, String> names, {
    required double clampScale,
    double offerReserve = 0,
  }) {
    // C-391 decision 2: this slot's own texts (the live notice and the
    // placeholders reserving its space) are laid out at the same clamped
    // scale as the header banner -- past the clamp the slot stops growing
    // with the system scale, and the text inside it is capped to match,
    // so the reserved space this Stack settles on from its invisible
    // children always covers whichever one is actually shown.
    final TextScaler scaler = _clampedScaler(context, clampScale);
    final String? timerPlayedOtherName = _timerPlayedOtherName;
    final int? seatMovedSeat = _seatMovedNoticeSeat;
    final int? watchDeadSeat = _watchDeadSeat;
    final String? watchDeadReason = _watchDeadReason;
    final String? watchDeadName = watchDeadSeat == null
        ? null
        : names[watchDeadSeat];
    final String? watchDeadLine =
        watchDeadReason != null && watchDeadName != null
        ? _watchDeadLine(loc, watchDeadReason, watchDeadName)
        : null;
    final RoomController controller = widget.controller;
    final TurnState? liveTurn = controller.room?.turn;
    final bool offerShown =
        offerReserve > 0 &&
        liveTurn != null &&
        liveTurn.offer &&
        !controller.hasDesynced;
    final bool offerMine = offerShown && liveTurn.seat == controller.seat;
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        if (offerReserve > 0)
          ExcludeSemantics(child: SizedBox(height: offerReserve, width: 1)),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameNoMove,
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameNoMoveNeedSix,
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameNoMoveNeedExact,
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameNoMoveThreeSixes,
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameSeatOffline(''),
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameTimerPlayedMine,
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameTimerPlayedOther(''),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameNoMoveOther(''),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(
            opacity: 0,
            child: Text(
              loc.gameThreeSixesOther(''),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        ExcludeSemantics(
          child: Opacity(opacity: 0, child: _seatMovedRow(loc, 2, scaler)),
        ),
        if (offerShown)
          Positioned.fill(
            child: offerMine
                ? _offerMineRow(loc, scaler)
                : Center(
                    child: Text(
                      loc.gameReleaseOfferOther(
                        names[liveTurn.seat] ??
                            _seatNameFor(liveTurn.seat) ??
                            '',
                      ),
                      key: const Key('game-release-offer-other'),
                      textAlign: TextAlign.center,
                      textScaler: scaler,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          )
        else if (_noMoveVisible)
          Positioned.fill(
            child: Text(
              _noMoveLine(loc, _noMoveReason),
              key: const Key('game-no-move-notice'),
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          )
        else if (_rulesetNotice != null)
          Positioned.fill(
            child: Center(
              child: _rulesetNoticeRow(loc, _rulesetNotice!, scaler),
            ),
          )
        else if (seatMovedSeat != null)
          Positioned.fill(
            child: Center(
              child: _seatMovedRow(
                loc,
                seatMovedSeat,
                scaler,
                key: const Key('game-seat-moved-notice'),
              ),
            ),
          )
        else if (watchDeadLine != null)
          Positioned.fill(
            child: Text(
              watchDeadLine,
              key: const Key('game-no-move-other-notice'),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          )
        else if (timerPlayedOtherName != null)
          Positioned.fill(
            child: Text(
              loc.gameTimerPlayedOther(timerPlayedOtherName),
              key: const Key('game-timer-played-other-notice'),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          )
        else if (offlineTurnSeat != null)
          Positioned.fill(
            child: Text(
              loc.gameSeatOffline(names[offlineTurnSeat.seat]!),
              key: const Key('game-screen-turn-seat-offline'),
              textAlign: TextAlign.center,
              textScaler: scaler,
            ),
          )
        else if (_timerPlayedMineVisible)
          Positioned.fill(
            child: Text(
              loc.gameTimerPlayedMine,
              key: const Key('game-timer-played-notice'),
              textAlign: TextAlign.center,
              textScaler: scaler,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  /// The widest the decline pill's label is laid out at, and the shortest
  /// its tap target is (doctrine P9).
  static const double _offerPillMinHeight = 48;

  /// The pill's padding either side of its label.
  static const double _offerPillPad = kSpace4;

  TextStyle _offerPillStyle() =>
      const TextStyle(fontWeight: FontWeight.w700, color: LudoColors.ink);

  /// The pill never takes more than this share of the slot's width; its label
  /// wraps to a second line before it would take more.
  static const double _offerPillShare = 0.45;

  /// The share a stacked pill may take, on its own line.
  static const double _offerPillStackedShare = 0.8;

  /// The pill's own size for a slot [maxWidth] wide: the label laid out on at
  /// most two lines inside [_offerPillShare] of the width.
  Size _offerPillSize(
    BuildContext context,
    TextScaler scaler,
    double maxWidth,
    AppLocalizations loc, {
    double share = _offerPillShare,
  }) {
    final TextPainter label = TextPainter(
      text: TextSpan(text: loc.gameReleaseDecline, style: _offerPillStyle()),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: math.max(1, maxWidth * share - 2 * _offerPillPad));
    final Size size = Size(
      math.min(maxWidth * share, label.width + 2 * _offerPillPad),
      math.max(_offerPillMinHeight, label.height + 2 * kSpace2),
    );
    label.dispose();
    return size;
  }

  /// True when my offer sentence does not fit whole on two lines beside the
  /// pill at this width and scale: the row then stacks, the sentence on the
  /// full width and the pill on its own line under it. The slot reserve and
  /// the row both decide through this one measurement.
  bool _offerStacked(
    BuildContext context,
    TextScaler scaler,
    double maxWidth,
    AppLocalizations loc,
  ) {
    final Size pill = _offerPillSize(context, scaler, maxWidth, loc);
    final TextPainter line = TextPainter(
      text: TextSpan(
        text: loc.gameReleaseOfferNotice,
        style: Theme.of(context).textTheme.bodyMedium!,
      ),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 2,
    )..layout(maxWidth: math.max(1, maxWidth - pill.width - kSpace2));
    final bool exceeds = line.didExceedMaxLines;
    line.dispose();
    return exceeds;
  }

  /// The height the notice slot keeps in a `2026-12` room so the offer and
  /// the pill fit without the board moving when an offer arrives.
  double _offerSlotHeight(
    BuildContext context,
    TextScaler scaler,
    double maxWidth,
    AppLocalizations loc,
  ) {
    final bool stacked = _offerStacked(context, scaler, maxWidth, loc);
    final Size pill = _offerPillSize(
      context,
      scaler,
      maxWidth,
      loc,
      share: stacked ? _offerPillStackedShare : _offerPillShare,
    );
    final TextPainter line =
        TextPainter(
          text: TextSpan(
            text: loc.gameReleaseOfferNotice,
            style: Theme.of(context).textTheme.bodyMedium!,
          ),
          textAlign: TextAlign.center,
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: stacked ? null : 2,
          ellipsis: stacked ? null : '…',
        )..layout(
          maxWidth: math.max(
            1,
            stacked ? maxWidth : maxWidth - pill.width - kSpace2,
          ),
        );
    final double height = stacked
        ? line.height + kSpace1 + pill.height
        : math.max(line.height, pill.height);
    line.dispose();
    // The shared release's own notices, each on at most two lines at the full
    // width; the longest name the room allows is measured with them.
    double notices = 0;
    for (final String text in <String>[
      loc.gameReleaseDeclinedOther('WWWWWWWWWWWW'),
      loc.gameReleaseTakenOthers('WWWWWWWWWWWW'),
      loc.gameReleaseTakenGranted('WWWWWWWWWWWW'),
      loc.gameReleaseOfferOther('WWWWWWWWWWWW'),
      loc.gameReleaseBanked,
    ]) {
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: text,
          style: Theme.of(context).textTheme.bodyMedium!,
        ),
        textAlign: TextAlign.center,
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: math.max(1, maxWidth));
      notices = math.max(notices, painter.height);
      painter.dispose();
    }
    return math.max(height, notices);
  }

  /// My offer: the words, and beside them the one control that declines. The
  /// answer that takes the release is on the board, tapping a ringed piece.
  Widget _offerMineRow(AppLocalizations loc, TextScaler scaler) {
    // My time is up: the server's timer takes the release, so the pill is
    // drawn dimmed and does nothing, rather than looking live.
    final bool live = !_myTimeUp;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final bool stacked = _offerStacked(context, scaler, box.maxWidth, loc);
        final Size pill = _offerPillSize(
          context,
          scaler,
          box.maxWidth,
          loc,
          share: stacked ? _offerPillStackedShare : _offerPillShare,
        );
        final Widget notice = Text(
          loc.gameReleaseOfferNotice,
          key: const Key('release-offer-notice'),
          textAlign: TextAlign.center,
          textScaler: scaler,
          maxLines: stacked ? null : 2,
          overflow: stacked ? TextOverflow.clip : TextOverflow.ellipsis,
        );
        final Widget button = Semantics(
          button: true,
          label: loc.gameReleaseDecline,
          excludeSemantics: true,
          enabled: live,
          onTap: live ? _declineRelease : null,
          child: Material(
            key: const Key('release-decline-button'),
            color: live
                ? LudoColors.paperElevated
                : LudoColors.paperElevated.withValues(alpha: 0.5),
            shape: const StadiumBorder(
              side: BorderSide(color: LudoColors.inkMuted, width: 2),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: live ? _declineRelease : null,
              child: SizedBox(
                width: pill.width,
                height: pill.height,
                child: Center(
                  child: Text(
                    loc.gameReleaseDecline,
                    textAlign: TextAlign.center,
                    textScaler: scaler,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: live
                        ? _offerPillStyle()
                        : _offerPillStyle().copyWith(
                            color: LudoColors.inkMuted,
                          ),
                  ),
                ),
              ),
            ),
          ),
        );
        if (stacked) {
          return Column(
            key: const Key('game-offer-row'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              notice,
              const SizedBox(height: kSpace1),
              Center(child: button),
            ],
          );
        }
        return Row(
          key: const Key('game-offer-row'),
          children: <Widget>[
            Expanded(child: notice),
            const SizedBox(width: kSpace2),
            button,
          ],
        );
      },
    );
  }

  /// The request that answered the offer has ended. If the offer is still
  /// pending (the request failed or was refused), the answer may be sent
  /// again; otherwise the server's frame has already moved the room on.
  void _reopenOfferIfPending() {
    if (!mounted) {
      return;
    }
    if (widget.controller.room?.turn?.offer ?? false) {
      setState(() => _offerAnswered = false);
    }
  }

  /// The decline pill's tap: the one intention `decline_release`, sent while
  /// the offer is still pending. Nothing on the board changes until the
  /// server's `release_declined` arrives.
  void _declineRelease() {
    final TurnState? turn = widget.controller.room?.turn;
    if (_myTimeUp ||
        turn == null ||
        !turn.offer ||
        turn.seat != widget.controller.seat) {
      return;
    }
    if (_offerAnswered) {
      return;
    }
    _offerAnswered = true;
    _playCue(FeedbackScope.of(context), FeedbackCue.tap);
    unawaited(
      widget.controller.declineRelease().whenComplete(_reopenOfferIfPending),
    );
  }

  /// C-250 rule 5: `game-screen-dice-value` moves off a visible line and
  /// onto a `Semantics` wrapping the die, present under exactly the
  /// condition the old visible line was (`turn.value` non-null) -- the
  /// die's own face already says it to a sighted player, so nothing
  /// visible repeats it.
  Widget _diceValueWrap(AppLocalizations loc, TurnState? turn, Widget die) {
    if (turn == null || turn.value == null) {
      return die;
    }
    return Semantics(
      key: const Key('game-screen-dice-value'),
      label: loc.gameDieValue(turn.value!),
      child: die,
    );
  }

  /// With no throw up, [_diceValueWrap] exactly as before. While one is
  /// travelling the value is left unannounced (D2). Once it has landed,
  /// the announcement is that throw's face, which is what the die shows.
  /// With a seat of my own the throw never sets this die (C-465 D1).
  /// The node follows the face the die is showing: my turn's value, or
  /// the held face during the no-move hold. While another seat holds the
  /// turn and that hold is not up, the node is absent.
  Widget _boardDieSlot(
    AppLocalizations loc,
    TurnState? turn,
    int? ownRollHeld,
    Widget die,
  ) {
    final int? mySeat = widget.controller.seat;
    if (mySeat != null) {
      // C-653 D1: the face held on my die is announced like any face it
      // shows, though `turn.value` is already gone under it.
      if (!_noMoveVisible && ownRollHeld != null) {
        return Semantics(
          key: const Key('game-screen-dice-value'),
          label: loc.gameDieValue(ownRollHeld),
          child: die,
        );
      }
      if (_noMoveVisible) {
        final int? held = _noMoveFace;
        if (held == null) {
          return die;
        }
        return Semantics(
          key: const Key('game-screen-dice-value'),
          label: loc.gameDieValue(held),
          child: die,
        );
      }
      if (turn != null && turn.seat == mySeat) {
        return _diceValueWrap(loc, turn, die);
      }
      return die;
    }
    final _QueuedThrow? active = _activeThrow;
    if (active == null) {
      return _diceValueWrap(loc, turn, die);
    }
    if (_throwConcealsFace) {
      return die;
    }
    return Semantics(
      key: const Key('game-screen-dice-value'),
      label: loc.gameDieValue(active.face),
      child: die,
    );
  }

  /// C-310 rule 2: the snapshot the end card presents. When a rematch is open
  /// in LOBBY, or a FINISHED room names the game [RoomController.lastFinished]
  /// holds, that last FINISHED snapshot; otherwise [room] itself.
  RoomSnapshot _finishedOf(RoomController controller, RoomSnapshot room) {
    final RoomSnapshot? lastFinished = controller.lastFinished;
    return (lastFinished != null &&
            ((room.state == RoomState.lobby && room.rematch != null) ||
                (room.state == RoomState.finished &&
                    room.gameId == lastFinished.gameId)))
        ? lastFinished
        : room;
  }

  /// C-316 rule 2: which seats of the game just played are no longer in the
  /// room, in seat order, whether none of the others remain, and whether the
  /// seat that asked for the rematch is one of the departed. Shared by the
  /// end card and by the announcements that follow its changes (C-554 D4), so
  /// both read the same names.
  _EndDepartures _departuresOf(RoomController controller, RoomSnapshot room) {
    final RoomSnapshot? lastFinished = controller.lastFinished;
    final RoomSnapshot? baseline =
        lastFinished ?? (room.state == RoomState.finished ? room : null);
    final List<int> seats = <int>[];
    final List<String> names = <String>[];
    bool everyoneLeft = false;
    bool rematchByDeparted = false;
    if (baseline != null) {
      final Set<int> liveSeats = room.seats
          .map((SeatState s) => s.seat)
          .toSet();
      final List<SeatState> pastSeats = List<SeatState>.from(baseline.seats)
        ..sort((SeatState a, SeatState b) => a.seat.compareTo(b.seat));
      final Map<int, String> pastNames = seatLabelsFor(context, pastSeats);
      for (final SeatState s in pastSeats) {
        if (s.seat != controller.seat && !liveSeats.contains(s.seat)) {
          seats.add(s.seat);
          names.add(pastNames[s.seat]!);
        }
      }
      final bool otherSeatPresent = liveSeats.any(
        (int seat) => seat != controller.seat,
      );
      if (names.isNotEmpty && !otherSeatPresent) {
        everyoneLeft = true;
      }
      final RematchState? rematch = room.rematch;
      if (rematch != null && !liveSeats.contains(rematch.by)) {
        rematchByDeparted = true;
      }
    }
    return _EndDepartures(seats, names, everyoneLeft, rematchByDeparted);
  }

  /// C-246 rule 4: the ask line names `rematch.by`, resolved against live
  /// room.seats, falling back to [finished].seats if that seat has since
  /// left. Null when there is no rematch open, or when `by` is in neither.
  String? _rematchByNameOf(
    BuildContext context,
    RoomSnapshot room,
    RoomSnapshot finished,
  ) {
    final RematchState? rematch = room.rematch;
    if (rematch == null) {
      return null;
    }
    final Map<int, String> roomNames = seatLabelsFor(context, room.seats);
    for (final SeatState seatState in room.seats) {
      if (seatState.seat == rematch.by) {
        return roomNames[seatState.seat];
      }
    }
    final Map<int, String> finishedNames = seatLabelsFor(
      context,
      finished.seats,
    );
    for (final SeatState seatState in finished.seats) {
      if (seatState.seat == rematch.by) {
        return finishedNames[seatState.seat];
      }
    }
    return null;
  }

  /// H6.2 and H7: the game has finished. C-243's `EndCard` carries the
  /// title, the winner's celebration or the loser's warmth, the honest
  /// numbers and the fairness line; this method's own job is only to
  /// resolve the plain values `EndCard` needs and hand them across --
  /// `EndCard` never reads `room` or `controller` itself. The board (when
  /// there are still at least two seats to draw it from) stays visible
  /// underneath, per contract rule 8; roll history is unchanged, the last
  /// three faces. The Roll button and the four token buttons are absent,
  /// not merely disabled, because there is nothing left to press.
  Widget _gameOverBody(
    AppLocalizations loc,
    RoomController controller,
    RoomSnapshot room, {
    bool rematchGone = false,
    bool isOffline = false,
  }) {
    // C-310 rule 2: when a rematch is open in LOBBY, resolve the finished
    // game's presentation (winner, numbers, loser line, verify link, board)
    // from the last FINISHED snapshot held by the controller.
    // Rule 4: when lastFinished is null (the process was killed and resumed
    // straight into the rematch LOBBY), falling back to room keeps today's
    // ended variant. That is the honest fallback, not a gap to paper over.
    // C-316 rule 2: on a FINISHED room whose gameId equals
    // controller.lastFinished?.gameId, finished is lastFinished so a departed
    // seat does not clear the winner, numbers or board.
    final RoomSnapshot finished = _finishedOf(controller, room);

    // C-316 rule 2: departed seats on the end card.
    final _EndDepartures departures = _departuresOf(controller, room);
    final List<String> departedNames = departures.names;
    final bool everyoneLeft = departures.everyoneLeft;
    final bool rematchByDeparted = departures.rematchByDeparted;

    final bool hasBoard = finished.seats.length >= 2;

    // C-656 S4: the places the game was played out to, and where I stand in
    // them. Read off the finished game, which keeps `placings` and `retired`
    // after the retired seats are freed from the room.
    final int? finishedMySeat = controller.seat;
    final int myPlaceIndex = finishedMySeat == null
        ? -1
        : finished.placings.indexOf(finishedMySeat);
    final int? myPlace = myPlaceIndex == -1 ? null : myPlaceIndex + 1;
    final bool iAmOut =
        finishedMySeat != null && finished.retired.contains(finishedMySeat);

    // Rule 4: a winner naming a seat absent from room.seats reads the same
    // as no winner at all (H7.21's own fallback, carried forward).
    // C-310 rule 2: the winner's name comes from finished.seats, so a winner
    // who left after asking is still named.
    final Map<int, String> finishedNames = seatLabelsFor(
      context,
      finished.seats,
    );
    String? winnerName;
    if (finished.winner != null) {
      for (final SeatState seatState in finished.seats) {
        if (seatState.seat == finished.winner) {
          winnerName = finishedNames[seatState.seat];
          break;
        }
      }
    }
    final int? winnerSeat = winnerName == null ? null : finished.winner;

    // C-606 D1: the ready chips and the sits-out list name whoever holds the
    // seat now. A seat the live room does not name keeps the finished game's
    // name; every other line on the card stays on finishedNames.
    final Map<int, String> rematchSeatNames = <int, String>{
      ...finishedNames,
      for (final MapEntry<int, String> live in seatLabelsFor(
        context,
        room.seats,
      ).entries)
        if (live.value.trim().isNotEmpty) live.key: live.value,
    };

    final RematchState? rematch = room.rematch;
    final String? rematchByName = _rematchByNameOf(context, room, finished);

    // C-293 rule 2, amended by C-304 rules 3 and 5, and C-310 rule 2: this
    // seat's numbers, computed from controller's gameTranscript when complete,
    // or from the server's game_log when fetched. Final tokens and steps left
    // come from finished.seats, and the fetched-stats cache is keyed on
    // finished.gameId. The fetch gate stays on live room.state. An incomplete
    // transcript falls back to "N home" alone while the fetch is in flight
    // or if it fails.
    GameStats? stats;
    int? stepsLeft;
    final int? mySeat = controller.seat;
    if (mySeat != null) {
      for (final SeatState seatState in finished.seats) {
        if (seatState.seat == mySeat) {
          stepsLeft = stepsLeftOf(seatState.tokens);
          final GameStats localStats = computeGameStats(
            frames: controller.gameTranscript,
            seat: mySeat,
            finalTokens: seatState.tokens,
          );
          if (localStats.complete) {
            stats = localStats;
          } else if (_fetchedStats != null &&
              _fetchedStatsGameId == finished.gameId) {
            stats = _fetchedStats;
          } else {
            stats = localStats;
            if (room.state == RoomState.finished &&
                !_gameLogFetchInFlight &&
                (_gameLogRequestsCount == 0 ||
                    (_gameLogRequestsCount == 1 &&
                        _gameLogFailedSocketDown &&
                        controller.phase == RoomPhase.connected))) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _maybeFetchGameLog();
              });
            }
          }
          break;
        }
      }
    }

    // The card alone, win or lose, already carries more content than the
    // pre-C-243 single line of text did (a celebration or nudge, up to
    // four stat tiles, the fairness line and two buttons), so this body
    // scrolls rather than being forced into one unscrollable screen the
    // way the playing body is: nothing here is time-pressured the way a
    // turn is, and a RenderFlex overflow would hide content rather than
    // merely look cramped. C-398 pulls the action area out of that scroll
    // and pins it to the bottom of the safe area. The board keeps its own
    // square shape via AspectRatio instead of Expanded, which needs a
    // bounded height a scroll view does not give its children.
    final bool showSeries =
        controller.series.gamesPlayed >= 2 ||
        (controller.series.gamesPlayed >= 1 && rematch != null);
    final List<SeriesStanding> seriesStandings = showSeries
        ? controller.series.standingsFor(
            // C-606 D1: the card reads the finished game's players, even
            // after someone in the rematch lobby has left or sat down.
            seats: finished.seats,
            displayNames: finishedNames,
            mySeat: mySeat,
          )
        : const <SeriesStanding>[];
    final bool canInviteRematchFriend =
        !rematchGone &&
        !isOffline &&
        !everyoneLeft &&
        !iAmOut &&
        room.state == RoomState.lobby &&
        rematch != null &&
        room.seats.length < room.players;

    return EndCardFrame(
      card: EndCard(
        mySeat: mySeat,
        winnerSeat: winnerSeat,
        winnerName: winnerName,
        seatColors: LudoColors.seats,
        stats: stats,
        stepsLeft: stepsLeft,
        verifyUrl: finished.verifyUrl,
        onVerify: _openVerifyUrl,
        onNewTable: _requestNewTable,
        rematch: rematch,
        rematchByName: rematchByName,
        occupiedSeats: <int>[
          for (final int seatOf in _seatedSeatsOf(room))
            if (!room.retired.contains(seatOf)) seatOf,
        ],
        seatNames: rematchSeatNames,
        isHost: controller.isHost,
        hostSeat: _liveHostSeat(controller),
        rematchGone: rematchGone,
        departedNames: departedNames,
        everyoneLeft: everyoneLeft,
        rematchByDeparted: rematchByDeparted,
        isOffline: isOffline,
        onRematch: _rematchInFlight ? null : () => _onRematchTap(),
        rematchRefused: _rematchRefused,
        onStartReady: controller.isHost ? controller.startGame : null,
        onInviteFriend: canInviteRematchFriend
            ? () => unawaited(
                shareRoomInvite(
                  context,
                  room: room,
                  loc: loc,
                  shareText: widget.shareInviteText,
                ),
              )
            : null,
        seriesGamesPlayed: showSeries ? controller.series.gamesPlayed : 0,
        seriesStandings: seriesStandings,
        shareResult: widget.shareResult,
        quickReplies: mySeat == null || isOffline || rematchGone || everyoneLeft
            ? const <String>[]
            : winnerSeat == null
            ? const <String>['good_game']
            : winnerSeat == mySeat
            ? const <String>['good_game', 'ha_ha']
            : const <String>['good_game', 'revenge', 'lucky'],
        onQuickReply: _onChatPick,
        quickReplyCooling: _chatCooling,
        onFairHintRoute: (Route<void> route) => _fairHintRoute = route,
        friendJoined: _rematchJoin,
        places: _endCardPlaces(finished, rematchSeatNames),
        // C-708: the places rows are the finished game's seats, the ready
        // chips whoever holds each seat now; each reads its own computers.
        computerSeats: <int>{
          for (final SeatState s in finished.seats)
            if (s.bot != null) s.seat,
        },
        seatCountries: <int, String>{
          for (final SeatState s in finished.seats)
            if (s.country != null) s.seat: s.country!,
        },
        computerReadySeats: <int>{
          for (final SeatState s in room.seats)
            if (s.bot != null) s.seat,
        },
        myPlace: myPlace,
        iAmOut: iAmOut,
        fairCheck: _fairSourceOf(finished),
        // Section 44.7: null for a guest, so a guest's card is unchanged.
        accountStrip: mySeat == null
            ? null
            : endCardAccountStripFor(
                account: accountService,
                gameId: finished.gameId,
                verifyUrl: finished.verifyUrl,
                offers: <EndCardFriendOffer>[
                  for (final FriendRef ref in controller.friendRefsFor(
                    finished.gameId,
                  ))
                    if (ref.seat != mySeat)
                      EndCardFriendOffer(
                        seat: ref.seat,
                        name: finishedNames[ref.seat] ?? '',
                        ref: ref.ref,
                        color:
                            LudoColors.seats[ref.seat.clamp(
                              0,
                              LudoColors.seats.length - 1,
                            )],
                      ),
                ],
              ),
      ),
      trailing: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasBoard) ...[
            const SizedBox(height: kSpace4),
            AspectRatio(
              aspectRatio: 1,
              child: LudoBoard(
                key: const Key('game-screen-board'),
                tokens: _tokensOf(finished),
                seatsInPlay: _seatedSeatsOf(finished),
                retiredSeats: finished.retired.toSet(),
                seatPlaces: _placesOf(finished),
                seatNames: finishedNames,
                computerSeats: <int>{
                  for (final SeatState s in finished.seats)
                    if (s.bot != null) s.seat,
                },
                seatCountries: <int, String>{
                  for (final SeatState s in finished.seats)
                    if (s.country != null) s.seat: s.country!,
                },
                youLabel: loc.seatYou,
                turnSeat: null,
                mySeat: mySeat,
                interactive: false,
                onTokenStep: (int stepSeat, int token) =>
                    _onBoardTokenStep(controller, stepSeat),
                onMoveLanded: _onBoardMoveLanded,
                onTravelReset: _onBoardTravelReset,
              ),
            ),
          ],
          if (_showsRollHistory(finished)) ...[
            const SizedBox(height: kSpace4),
            _rollHistory(loc, finished, finishedNames, mySeat),
          ],
        ],
      ),
    );
  }

  /// C-656 S4: one row per seat in `placings` order, then in `retired` order.
  /// Empty for a game that was not played out to places.
  List<EndCardPlace> _endCardPlaces(
    RoomSnapshot finished,
    Map<int, String> names,
  ) {
    if (finished.placings.isEmpty) {
      return const <EndCardPlace>[];
    }
    return <EndCardPlace>[
      for (int i = 0; i < finished.placings.length; i++)
        EndCardPlace(
          seat: finished.placings[i],
          name: names[finished.placings[i]] ?? '',
          place: i + 1,
          out: false,
        ),
      for (final int seatOf in finished.retired)
        EndCardPlace(
          seat: seatOf,
          name: names[seatOf] ?? '',
          place: null,
          out: true,
        ),
    ];
  }

  /// C-529 D6: a snapshot carries no recent rolls, so an end card reached by
  /// a resume has none to list. Under a game that was played, "No rolls to
  /// show yet." is false; the block is absent and the verify link is the way
  /// to the rolls. A room still PLAYING keeps the line, true before the
  /// first roll.
  bool _showsRollHistory(RoomSnapshot room) {
    return room.recentRolls.isNotEmpty || room.state == RoomState.playing;
  }

  /// Last faces with their `k` on the finished board. Empty when no `rolled`
  /// frames landed on this controller before game-over. C-601: each row says
  /// whose roll it was, the seat's shape and name before the `k: face` text;
  /// [names] is the finished game's [seatLabelsFor] and [mySeat] reads as the
  /// "you" label, the way the board chips do.
  Widget _rollHistory(
    AppLocalizations loc,
    RoomSnapshot room,
    Map<int, String> names,
    int? mySeat,
  ) {
    final List<(int k, int face)> rolls = room.recentRolls;
    final List<int> rollSeats = room.recentRollSeats;
    return Column(
      key: const Key('game-screen-roll-history'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          loc.gameRollHistoryHeading,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(fontSize: kTypeLabel, color: LudoColors.inkMuted),
        ),
        if (rolls.isEmpty)
          Text(loc.gameRollHistoryEmpty, textAlign: TextAlign.center)
        else
          for (int i = 0; i < rolls.length; i++) ...[
            const SizedBox(height: kSpace1),
            _rollHistoryRow(
              loc,
              rolls[i].$1,
              rolls[i].$2,
              i < rollSeats.length ? rollSeats[i] : null,
              names,
              mySeat,
            ),
          ],
      ],
    );
  }

  /// C-601 D2: one recent roll. The seat's mark sits on a 22 dp disc of the
  /// seat's colour, the way the end card's ready chips draw it. The name
  /// ellipsizes on one line; the `k: face` text is laid out first and never
  /// cut. Without a seat, or a name for it, the row is the bare text it was
  /// before.
  Widget _rollHistoryRow(
    AppLocalizations loc,
    int k,
    int face,
    int? seat,
    Map<int, String> names,
    int? mySeat,
  ) {
    final Text entry = Text(
      loc.gameRollHistoryEntry(k, face),
      textAlign: TextAlign.center,
      style: const TextStyle(
        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
    final String? name = seat == null
        ? null
        : (seat == mySeat ? loc.seatYou : names[seat]);
    if (seat == null || seat < 0 || seat > 3 || name == null) {
      return entry;
    }
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: loc.gameRollHistoryEntrySpoken(k, name, face),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: LudoColors.seats[seat],
              shape: BoxShape.circle,
            ),
            child: SeatMark(seat: seat, size: 14),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
          const SizedBox(width: kSpace2),
          entry,
        ],
      ),
    );
  }

  /// H8: additive to whatever body the switch above chose. The rest of the
  /// screen keeps rendering the last state it knew.
  Widget _desyncBanner(BuildContext context, AppLocalizations loc) {
    return Container(
      color: Theme.of(context).colorScheme.errorContainer,
      padding: const EdgeInsets.symmetric(
        horizontal: kSpace4,
        vertical: kSpace2,
      ),
      width: double.infinity,
      child: Text(
        loc.gameCatchingUp,
        key: const Key('game-screen-desync-banner'),
        style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
      ),
    );
  }

  /// C-704: the end card's fair check for [finished], or null when it names
  /// no finished game (a rematch LOBBY with no finished snapshot held).
  EndCardFairSource? _fairSourceOf(RoomSnapshot finished) {
    final String? gameId = finished.gameId;
    if (finished.state != RoomState.finished ||
        gameId == null ||
        gameId.isEmpty) {
      return null;
    }
    EndCardFairSource? overridden;
    bool overrideSet = false;
    assert(() {
      final EndCardFairSource? Function(String, String)? seam =
          debugFairSourceOverride;
      if (seam != null) {
        overrideSet = true;
        overridden = seam(gameId, finished.chainCommit);
      }
      return true;
    }());
    if (overrideSet) {
      return overridden;
    }
    return EndCardFairSource(
      gameId: gameId,
      chainCommit: finished.chainCommit,
      loadFrames: () => _fairCheckFrames(gameId),
      serverSeats: <int>{
        for (final SeatState s in finished.seats)
          if (s.seedOrigin == SeedOrigin.server) s.seat,
      },
      pin: widget.controller.seedPinOf(finished),
      mySeat: widget.controller.seat,
    );
  }

  /// C-704: the frames of game [gameId] for the fair check. The whole game as
  /// this device received it when nothing is missing, with no request at
  /// all; otherwise the game log, through C-304's own request when one is out
  /// for this game, so the card never adds a second.
  Future<List<Frame>> _fairCheckFrames(String gameId) {
    final List<Frame>? whole = wholeGameFrames(
      widget.controller.gameTranscript,
      gameId: gameId,
    );
    if (whole != null) {
      return Future<List<Frame>>.value(whole);
    }
    _maybeFetchGameLog();
    final Future<List<Frame>>? pending = _gameLogRequest;
    if (pending != null &&
        _gameLogFetchInFlight &&
        _gameLogTargetId == gameId) {
      return pending;
    }
    return widget.controller.fetchGameLog();
  }

  /// C-304 rules 3, 4, 5: when the end card is up and local gameTranscript
  /// stats are incomplete, requests game_log from the server at most once,
  /// plus one more only if the first failed because the socket was down and
  /// a later reconnect succeeded while the card is still up.
  void _maybeFetchGameLog() {
    if (!mounted) {
      return;
    }
    final RoomController controller = widget.controller;
    final RoomSnapshot? room = controller.room;
    if (room == null) {
      return;
    }
    final String? gameId = room.gameId;
    if (gameId == null || gameId.isEmpty) {
      return;
    }
    final bool endCardUp = !_isEndHeld && room.state == RoomState.finished;
    if (!endCardUp) {
      return;
    }
    final int? mySeat = controller.seat;
    if (mySeat == null) {
      return;
    }
    SeatState? mySeatState;
    for (final SeatState s in room.seats) {
      if (s.seat == mySeat) {
        mySeatState = s;
        break;
      }
    }
    if (mySeatState == null) {
      return;
    }

    // Rule 5: No request when the transcript is complete.
    final GameStats localStats = computeGameStats(
      frames: controller.gameTranscript,
      seat: mySeat,
      finalTokens: mySeatState.tokens,
    );
    if (localStats.complete) {
      return;
    }

    if (_fetchedStats != null && _fetchedStatsGameId == gameId) {
      return;
    }

    // Rule 4: at most one request per game, plus one more only if the first
    // failed because the socket was down and a later reconnect succeeded
    // while the card is still up. Never a retry loop.
    if (_gameLogFetchInFlight) {
      return;
    }
    if (_gameLogRequestsCount >= 2) {
      return;
    }
    if (_gameLogRequestsCount == 1) {
      if (!_gameLogFailedSocketDown ||
          controller.phase != RoomPhase.connected) {
        return;
      }
    } else {
      if (controller.phase != RoomPhase.connected) {
        return;
      }
    }

    _fetchGameLog(gameId, mySeat, mySeatState.tokens);
  }

  Future<void> _fetchGameLog(
    String targetGameId,
    int mySeat,
    List<int> finalTokens,
  ) async {
    _gameLogFetchInFlight = true;
    _gameLogTargetId = targetGameId;
    _gameLogRequestsCount++;
    try {
      final Future<List<Frame>> request = widget.controller.fetchGameLog();
      _gameLogRequest = request;
      final List<Frame> frames = await request;
      if (!mounted) {
        return;
      }
      final RoomSnapshot? room = widget.controller.room;
      // C-316 rule 5: the answer is kept when its game is the finished game
      // the card shows (lastFinished.gameId, or the FINISHED room's own id
      // when the fetch started); discarded only when a new game has started
      // since.
      final String? showingGameId =
          widget.controller.lastFinished?.gameId ?? room?.gameId;
      if (showingGameId != targetGameId) {
        return;
      }
      if (room != null &&
          room.state == RoomState.playing &&
          room.gameId != targetGameId) {
        return;
      }
      if (frames.isEmpty) {
        return;
      }
      final Frame first = frames.first;
      if (first.type != 'game_started') {
        return;
      }
      final Object? logGameId = first.data['game_id'];
      if (logGameId is! String || logGameId != targetGameId) {
        return;
      }
      final RoomSnapshot? finished = widget.controller.lastFinished;
      SeatState? currentSeatState;
      if (finished != null) {
        for (final SeatState s in finished.seats) {
          if (s.seat == mySeat) {
            currentSeatState = s;
            break;
          }
        }
      } else if (room != null) {
        for (final SeatState s in room.seats) {
          if (s.seat == mySeat) {
            currentSeatState = s;
            break;
          }
        }
      }
      final List<int> tokens = currentSeatState?.tokens ?? finalTokens;
      final GameStats stats = computeGameStats(
        frames: frames,
        seat: mySeat,
        finalTokens: tokens,
      );
      setState(() {
        _fetchedStats = stats;
        _fetchedStatsGameId = targetGameId;
      });
    } on ConnectionClosedException {
      _gameLogFailedSocketDown = true;
    } on ProtocolErrorException {
      _gameLogFailedSocketDown = widget.controller.phase != RoomPhase.connected;
    } on RequestTimeoutException {
      _gameLogFailedSocketDown = widget.controller.phase != RoomPhase.connected;
    } on FrameFormatException {
      _gameLogFailedSocketDown = widget.controller.phase != RoomPhase.connected;
    } finally {
      _gameLogFetchInFlight = false;
    }
  }
}

/// C-586 D6, D7. The wrapper the countdown's ring and digits sit under in
/// the warning window. It beats (scale 1.0 to 1.15 and back over 300 ms)
/// each time [second] changes, and once when it first appears. The beat is
/// a paint transform, so the ring's size and the header row never change.
/// Under `disableAnimations`, and while [beats] is false (the time-up
/// hourglass), the scale is exactly 1.0 at every frame.
///
/// Extended for my own turn ([isMine]): paints [TimerUrgencyPulse] around the
/// ring (static under reduced motion) and fires a selection-click haptic on
/// each of the last 3 seconds. Never active for other seats' timers.
class _CountdownWarning extends StatefulWidget {
  const _CountdownWarning({
    super.key,
    required this.second,
    required this.beats,
    this.isMine = false,
    required this.child,
  });

  final int second;
  final bool beats;
  final bool isMine;
  final Widget child;

  @override
  State<_CountdownWarning> createState() => _CountdownWarningState();
}

class _CountdownWarningState extends State<_CountdownWarning>
    with SingleTickerProviderStateMixin {
  static const Duration _beat = Duration(milliseconds: 300);
  static const double _peak = 0.15;

  late final AnimationController _pulse;
  bool _reduced = false;
  bool _appeared = false;
  int? _lastHapticSecond;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: _beat);
  }

  void _rest() {
    if (_pulse.value != 0) {
      _pulse.value = 0;
    }
  }

  void _maybeFireUrgencyHaptic() {
    if (!widget.isMine || !widget.beats) {
      return;
    }
    final int s = widget.second;
    if (s < 1 || s > 3 || _lastHapticSecond == s) {
      return;
    }
    _lastHapticSecond = s;
    playEffectHaptic(context, EffectHaptic.timerTick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced || !widget.beats) {
      _rest();
    } else if (!_appeared) {
      _pulse.forward(from: 0);
    }
    if (!_appeared) {
      _maybeFireUrgencyHaptic();
    }
    _appeared = true;
  }

  @override
  void didUpdateWidget(_CountdownWarning oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isMine || !widget.beats || widget.second > oldWidget.second) {
      _lastHapticSecond = null;
    }
    if (!widget.beats || _reduced) {
      _rest();
    } else if (widget.second != oldWidget.second) {
      _pulse.forward(from: 0);
    }
    if (widget.second != oldWidget.second ||
        (widget.isMine && !oldWidget.isMine) ||
        (widget.beats && !oldWidget.beats)) {
      _maybeFireUrgencyHaptic();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget scaled = AnimatedBuilder(
      animation: _pulse,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double scale = widget.beats && !_reduced
            ? 1 + _peak * math.sin(_pulse.value * math.pi)
            : 1.0;
        return Transform.scale(scale: scale, child: child);
      },
    );
    // One tree shape whether or not the urgency ring shows, so the ring
    // face below never loses its element when my turn starts or ends.
    final bool urgent = widget.isMine && widget.beats;
    return Stack(
      alignment: Alignment.center,
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned.fill(
          child: urgent
              ? TimerUrgencyPulse(
                  key: const Key('game-header-timer-urgency'),
                  animation: _pulse,
                  reduced: _reduced,
                )
              : const SizedBox.shrink(),
        ),
        scaled,
      ],
    );
  }
}

/// C-554 D1. The hourglass that takes the digits' place in the countdown ring
/// once the count is at zero: one half turn every 600 ms, over and over, for
/// as long as it is in the tree. Under `disableAnimations` it stands still.
/// It owns its ticker and gives it up when the count leaves zero, the turn
/// goes or the screen is disposed.
class _TimeUpHourglass extends StatefulWidget {
  const _TimeUpHourglass({required this.color});

  final Color color;

  @override
  State<_TimeUpHourglass> createState() => _TimeUpHourglassState();
}

class _TimeUpHourglassState extends State<_TimeUpHourglass>
    with SingleTickerProviderStateMixin {
  static const Duration _halfTurn = Duration(milliseconds: 600);

  // One controller for the full cycle of two eased half turns, repeated with
  // no restart gap, so the turn stays periodic whatever the frame timing.
  late final AnimationController _turn;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    _turn = AnimationController(vsync: this, duration: _halfTurn * 2);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) {
      return;
    }
    _reduced = reduced;
    if (reduced) {
      _turn.stop();
    } else {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  // Half turns finished so far within the cycle (0 or 1) plus the eased
  // progress through the current one.
  double _turns(double t) {
    final double half = t * 2;
    final int whole = half.floor().clamp(0, 1);
    return whole + Curves.easeInOut.transform(half - whole);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _turn,
      builder: (BuildContext context, Widget? child) {
        return Transform.rotate(
          angle: _turns(_turn.value) * math.pi,
          child: child,
        );
      },
      child: Icon(
        Icons.hourglass_bottom_rounded,
        key: const Key('game-screen-turn-timeup'),
        color: widget.color,
        size: 24,
      ),
    );
  }
}

/// C-554 D4: the facts of the end card that the announcements compare from
/// one controller change to the next.
class _EndCardSeen {
  const _EndCardSeen({
    required this.rematchOpen,
    required this.departedSeats,
    required this.departedNames,
    required this.everyoneLeft,
    required this.isHost,
  });

  final bool rematchOpen;

  /// The departed seat numbers, and their labels in the same order.
  final List<int> departedSeats;
  final List<String> departedNames;
  final bool everyoneLeft;
  final bool isHost;
}

/// C-316 rule 2: the departed seats an end card is told about.
class _EndDepartures {
  const _EndDepartures(
    this.seats,
    this.names,
    this.everyoneLeft,
    this.rematchByDeparted,
  );

  /// The departed seat numbers, parallel to [names].
  final List<int> seats;
  final List<String> names;
  final bool everyoneLeft;
  final bool rematchByDeparted;
}

/// C-250 rule 8: the countdown's own ring, key `game-header-countdown-ring`,
/// exposing the colour it is currently painted with as a plain public
/// field rather than making a caller re-derive it from the seconds left.
/// Amendment run 72 (rule 9a): it expands to fill whatever box the
/// countdown block gives it, rather than staying a childless `CustomPaint`
/// that would otherwise paint at `Size.zero`. The depleting sweep itself is
/// Canvas work (`_CountdownRingPainter`); nothing about "is it red yet"
/// lives there, only "what colour was I given".
class _CountdownRing extends StatelessWidget {
  const _CountdownRing({
    super.key,
    required this.color,
    required this.remainingFraction,
    required this.strokeWidth,
  });

  /// The turn seat's own colour, `LudoColors.error` at 10s left and below
  /// on a segment longer than 10s, at 3s and below on a segment of 10s or
  /// less (C-250 rule 8, C-495 decision 3).
  final Color color;

  /// 0.0 (deadline reached) to 1.0 (a fresh turn): how much of the turn is
  /// still left, the fraction of the ring the sweep still covers.
  final double remainingFraction;

  /// The ring's stroke: twice the resting width in the warning window
  /// (C-586 D6), so the last seconds read without colour.
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: CustomPaint(
        painter: _CountdownRingPainter(
          color: color,
          remainingFraction: remainingFraction,
          strokeWidth: strokeWidth,
        ),
      ),
    );
  }
}

class _CountdownRingPainter extends CustomPainter {
  const _CountdownRingPainter({
    required this.color,
    required this.remainingFraction,
    required this.strokeWidth,
  });

  final Color color;
  final double remainingFraction;
  final double strokeWidth;

  static const double restStrokeWidth = 3.5;
  static const double warningStrokeWidth = restStrokeWidth * 2;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect bounds = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final Paint track = Paint()
      ..color = LudoColors.inkMuted.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawOval(bounds, track);

    if (remainingFraction <= 0) {
      return;
    }
    final Paint sweep = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      bounds,
      -math.pi / 2,
      2 * math.pi * remainingFraction,
      false,
      sweep,
    );
  }

  @override
  bool shouldRepaint(covariant _CountdownRingPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.remainingFraction != remainingFraction;
}

/// H1: a map from each seat's `seat` to that seat's `tokens` list, taken
/// straight from `room.seats`.
Map<int, List<int>> _tokensOf(RoomSnapshot room) {
  return <int, List<int>>{
    for (final SeatState seatState in room.seats)
      seatState.seat: seatState.tokens,
  };
}

/// C-568: why a seat is to roll again. One meaning per banner line.
enum _ExtraRoll { six, capture, home }

/// H1, C-656 S3: the seats still playing: in `room.seats` and in neither
/// `room.placings` nor `room.retired`, in the order they appear. The one
/// answer to "who is still in this game": "you're next", the seat dice, the
/// pip strip, the banner's three-seat gate and the legal-kick check all
/// read it. With both lists empty (a 2026-10 room) it is every seated seat.
List<int> _seatsInPlayOf(RoomSnapshot room) {
  return <int>[
    for (final SeatState seatState in room.seats)
      if (!room.placings.contains(seatState.seat) &&
          !room.retired.contains(seatState.seat))
        seatState.seat,
  ];
}

/// Every seat at the table, finished and retired ones included, in the order
/// they appear in `room.seats`. What the board draws its four corners for and
/// what a rematch is offered to, as opposed to [_seatsInPlayOf].
List<int> _seatedSeatsOf(RoomSnapshot room) {
  return <int>[for (final SeatState seatState in room.seats) seatState.seat];
}

/// C-656 S2: seat -> place for the seats that finished, first place first.
Map<int, int> _placesOf(RoomSnapshot room) {
  return <int, int>{
    for (int i = 0; i < room.placings.length; i++) room.placings[i]: i + 1,
  };
}

/// H2, decided in the order given there, first match wins.
/// C-290 rule 2: finished beats every other case, including stale.
/// C-417 D4: inside the awaitMove branch, stale still beats the auto-move
/// line (stale is a connection problem, C-290's own order over it is
/// unchanged), but once the unique-legal hold's glow is actually visible
/// [autoMoveVisible] beats the plain move line under it.
/// C-560 D1: [timeUp] (my own countdown at zero) comes after stale, since a
/// connection problem explains more than the clock, and before the auto-move
/// line and the roll / move lines.
/// C-568 D1/D2: [extraRoll] is why the seat on turn is to roll again, if the
/// screen saw it happen. On my own roll it comes after the auto-move line
/// and before the plain roll line (timeUp and stale still beat it); for a
/// watcher it replaces the waiting line.
/// C-590 D3: not my turn, three or more seats in play and mine is the seat
/// after the current one: the line says so, after the earlier branches.
/// C-579 D5: [held] is the text of the last settled build. It stands in for
/// the plain roll line, and only there, while the turn is the controller's
/// settling placeholder.
/// C-660 M3: while the X192 gate is shut ([gateShut]) the new seat's own
/// phone reads "You're next, after" and the name of [previousSeat], the seat
/// whose turn just ended, or the waiting line when that seat has no name.
String _turnBannerText(
  AppLocalizations loc,
  RoomSnapshot room,
  int? seat,
  Map<int, String> names, {
  bool stale = false,
  bool timeUp = false,
  bool autoMoveVisible = false,
  _ExtraRoll? extraRoll,
  String? held,
  bool gateShut = false,
  int? previousSeat,
}) {
  if (room.state == RoomState.finished ||
      room.turn?.phase == TurnPhase.finished) {
    return loc.gameOverEnded;
  }
  // C-656 S2, S5: a seat that finished or was taken out is a watcher for the
  // rest of the game, and the banner says so instead of naming a turn.
  if (seat != null) {
    final int placeIndex = room.placings.indexOf(seat);
    if (placeIndex != -1) {
      return loc.gameBannerFinishedWatching(placeWord(loc, placeIndex + 1));
    }
    if (room.retired.contains(seat)) {
      return loc.gameBannerOutWatching;
    }
  }
  final TurnState? turn = room.turn;
  if (turn == null) {
    return loc.gameWaitingForTurn;
  }
  // C-660 M3: the turn is told and has not begun. On the new seat's own phone
  // the banner says who it follows and names no action; every other phone
  // keeps the line it shows today.
  if (gateShut && turn.seat == seat) {
    final String? previousName = previousSeat == null
        ? null
        : names[previousSeat];
    return previousName == null
        ? loc.gameWaitingForTurn
        : loc.gameYouAreNextAfter(previousName);
  }
  if (turn.seat == seat) {
    if (turn.phase == TurnPhase.awaitRoll) {
      if (stale) {
        return loc.gameYourTurnStale;
      }
      if (timeUp) {
        return loc.gameYourTurnTimeUp;
      }
      switch (extraRoll) {
        case _ExtraRoll.six:
          return loc.gameRollAgainSix;
        case _ExtraRoll.capture:
          return loc.gameRollAgainCapture;
        case _ExtraRoll.home:
          return loc.gameRollAgainHome;
        case null:
          // C-579 D5: a settling turn is the controller's placeholder, not
          // the server's word that it is time to roll. The line the screen
          // last showed for a settled turn stays.
          if (turn.settling && held != null) {
            return held;
          }
          return loc.gameYourTurnRoll;
      }
    }
    if (turn.phase == TurnPhase.awaitMove) {
      if (stale) {
        return loc.gameYourTurnStale;
      }
      if (timeUp) {
        return loc.gameYourTurnTimeUp;
      }
      if (autoMoveVisible) {
        return loc.gameAutoMoving;
      }
      return loc.gameYourTurnMove;
    }
  }
  // C-590 D3: at a table of three or more, the seat that plays after the
  // current one is told so. Two seats in play, a spectator and every other
  // seat keep the plain waiting line.
  final List<int> inPlay = _seatsInPlayOf(room);
  if (seat != null &&
      inPlay.toSet().length >= 3 &&
      nextSeatInPlay(inPlay, turn.seat) == seat) {
    final String? name = names[turn.seat];
    if (name != null) {
      return extraRoll != null
          ? loc.gameYouAreNextGoesAgain(name)
          : loc.gameYouAreNextAfter(name);
    }
  }
  return _waitingForSeatText(
    loc,
    room,
    turn.seat,
    names,
    goesAgain: extraRoll != null,
  );
}

/// Names the seat `turnSeat` the same way [_turnBannerText] does once it
/// has decided the turn is not this player's own: the matching seat's
/// `name` in `loc.gameWaitingForPlayer`, or `loc.gameWaitingForTurn` if no
/// entry in `room.seats` carries `turnSeat`. Called from [_turnBannerText].
String _waitingForSeatText(
  AppLocalizations loc,
  RoomSnapshot room,
  int turnSeat,
  Map<int, String> names, {
  bool goesAgain = false,
}) {
  for (final SeatState seatState in room.seats) {
    if (seatState.seat == turnSeat) {
      final String name = names[seatState.seat]!;
      return goesAgain
          ? loc.gameGoesAgain(name)
          : loc.gameWaitingForPlayer(name);
    }
  }
  return loc.gameWaitingForTurn;
}

/// The seat whose turn it currently is, when that seat's socket has
/// dropped: `room.turn` names a seat, that seat has an entry in
/// `room.seats`, and that entry is away ([_seatIsAway]). Null in every
/// other case, including when there is no current turn at all or when the
/// turn names a seat absent from `room.seats`. Backs the offline line
/// `_playingBody` renders under the turn banner; does not touch
/// [_turnBannerText] or [_waitingForSeatText].
SeatState? _offlineTurnSeat(RoomSnapshot room) {
  final TurnState? turn = room.turn;
  if (turn == null) {
    return null;
  }
  for (final SeatState seatState in room.seats) {
    if (seatState.seat == turn.seat) {
      return _seatIsAway(seatState) ? seatState : null;
    }
  }
  return null;
}

/// The turn line as drawn (`game-screen-turn-banner`) from the words
/// [_turnBannerText] chose. With [computerMark] the mark leads the line
/// inside the same text, so it wraps and mirrors with it; without one it is
/// the plain text it has always been.
Widget _turnLineText(
  String text, {
  Widget? computerMark,
  required int maxLines,
  required TextScaler scaler,
  required TextStyle style,
}) {
  const Key key = Key('game-screen-turn-banner');
  if (computerMark == null) {
    return Text(
      text,
      key: key,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textScaler: scaler,
      style: style,
    );
  }
  return Text.rich(
    TextSpan(
      children: <InlineSpan>[
        WidgetSpan(alignment: PlaceholderAlignment.middle, child: computerMark),
        const WidgetSpan(child: SizedBox(width: kSpace1)),
        TextSpan(text: text),
      ],
    ),
    key: key,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    textScaler: scaler,
    style: style,
  );
}

/// C-708: a seat drawn as away, its phone down. A computer seat is played by
/// the server and is never away, whatever `connected` says.
bool _seatIsAway(SeatState seat) => seat.bot == null && !seat.connected;

/// C-708: [seat] is a computer seat in [room] (PROTOCOL 34 item 1).
bool _isComputerSeat(RoomSnapshot? room, int seat) {
  if (room == null) {
    return false;
  }
  for (final SeatState s in room.seats) {
    if (s.seat == seat) {
      return s.bot != null;
    }
  }
  return false;
}

/// `data[key]` from a frame's `d`, when present and an `int`; null
/// otherwise. Mirrors feedback.dart's own private `_intAt` -- duplicated
/// here rather than exported, since this screen's one use of it (reading
/// the face a `rolled` carried, to arm or drop the no-move hold) has
/// nothing to do with cue derivation.
int? _intAt(Map<String, Object?> data, String key) {
  final Object? value = data[key];
  return value is int ? value : null;
}

/// `data[key]` from a frame's `d`, when present and a `String`; null
/// otherwise. C-246: reads `game_started`'s own `game_id` to decide
/// whether a new game has begun.
String? _stringAt(Map<String, Object?> data, String key) {
  final Object? value = data[key];
  return value is String ? value : null;
}

/// What `_resolvePlayColumnMetrics` settled this build on: the clamp the
/// header and the notice are laid out at (C-402 decision 3), and the four
/// play-column gaps (C-402 decision 2), in the same order they appear in
/// the column -- after the header, after the board, after the die row,
/// after the notice.
/// See [_GameScreenState._cornerPlanShown].
typedef _CornerPlan = ({
  bool trayUp,
  bool stacked,
  double micSize,
  double bottom,
});

class _PlayColumnMetrics {
  const _PlayColumnMetrics({
    required this.textScaleClamp,
    required this.headerGap,
    required this.boardGap,
    required this.dieGap,
    required this.noticeGap,
    this.headerHeight = 0,
    this.noticeHeight = 0,
  });

  final double textScaleClamp;
  final double headerGap;
  final double boardGap;
  final double dieGap;
  final double noticeGap;

  /// C-667: the header row and the notice slot at the clamp this build
  /// settled on, so a large-screen layout can place the die band from them.
  /// Zero where the column has no bounded size to measure against.
  final double headerHeight;
  final double noticeHeight;
}

/// C-667 D1: where the die band sits on a large landscape screen. [dieTop] is
/// measured from the top of the board region.
class _SideBandPlan {
  const _SideBandPlan({
    required this.boardSide,
    required this.sideSpace,
    required this.sideWidth,
    required this.dieTop,
    required this.wrapTray,
  });

  final double boardSide;

  /// The free width beside the board, from its end edge to the end of the
  /// column's padding; the group is centred in it. [sideWidth] is what the
  /// group may fill, [kSpace2] clear of the board and of the edge.
  final double sideSpace;
  final double sideWidth;
  final double dieTop;
  final bool wrapTray;
}

/// One opponent roll waiting to be thrown, or the one currently in flight.
class _QueuedThrow {
  _QueuedThrow({required this.k, required this.seat, required this.face});

  final int k;
  final int seat;
  final int face;

  /// C-468 D4: set the moment this throw's landing is heard, so a later
  /// phase of the same throw does not play it again.
  bool dieLandPlayed = false;
}

/// Pairs in [next] that were appended to [prev], or null when [next] is
/// not an append (the ring was replaced). The ring keeps three and drops
/// from the front, so an append shares a suffix of [prev] with a prefix
/// of [next]. The empty suffix only counts when [prev] itself is empty.
List<(int k, int face)>? _appendedRolls(
  List<(int k, int face)> prev,
  List<(int k, int face)> next,
) {
  for (int drop = 0; drop <= prev.length; drop++) {
    final int keep = prev.length - drop;
    if (keep > next.length) {
      continue;
    }
    bool match = true;
    for (int i = 0; i < keep; i++) {
      if (prev[drop + i] != next[i]) {
        match = false;
        break;
      }
    }
    if (!match) {
      continue;
    }
    if (drop == prev.length && prev.isNotEmpty) {
      return null;
    }
    return next.sublist(keep);
  }
  return null;
}

/// C-571. The room is over: the state says so, or the last turn does.
bool _roomIsFinished(RoomSnapshot room) =>
    room.state == RoomState.finished || room.turn?.phase == TurnPhase.finished;

/// Another seat already stands on the mover's destination. Progress
/// outside the main track is not an absolute square, so it does not count.
bool _otherSeatOnSquare(RoomSnapshot room, int moverSeat, int to) {
  final BoardCell dest = cellFor(seat: moverSeat, progress: to);
  for (final SeatState seatState in room.seats) {
    if (seatState.seat == moverSeat) {
      continue;
    }
    for (final int progress in seatState.tokens) {
      if (progress < 0 || progress > 51) {
        continue;
      }
      if (cellFor(seat: seatState.seat, progress: progress) == dest) {
        return true;
      }
    }
  }
  return false;
}

bool _cellIsSafe(BoardCell cell) {
  for (final int absolute in safeTrackSquares) {
    if (safeSquareCell(absolute) == cell) {
      return true;
    }
  }
  return false;
}

/// C-384: one qualifying move waiting for its landing.
class _PendingSafeCue {
  _PendingSafeCue({
    required this.seat,
    required this.token,
    required this.progress,
    required this.star,
  });

  final int seat;
  final int token;
  final int progress;
  final bool star;
  Timer? fallbackTimer;
}

/// C-511 D2. Places the die row's content in the row's own width: where
/// it, centred, stays clear of the hint's reserved extent, exactly as the
/// `Center` it replaces; otherwise its start edge sits at the extent's
/// end. [reserved] is the hint's box plus the gap; [overhang] is how far
/// the no-move mark hangs past the die on the start side (RTL only), which
/// counts as content. The child is laid out in what the band leaves, so
/// the tray's `Flexible` is handed the width after the extent, the die and
/// the gap (D3).
class _DieBand extends SingleChildRenderObjectWidget {
  const _DieBand({
    required this.reserved,
    required this.overhang,
    required this.textDirection,
    this.trail = 0,
    required super.child,
  });

  final double reserved;
  final double overhang;
  final TextDirection textDirection;

  /// The room kept free at the band's end: the corner controls' column.
  final double trail;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderDieBand(reserved, overhang, textDirection, trail);

  @override
  void updateRenderObject(BuildContext context, _RenderDieBand renderObject) {
    renderObject
      ..reserved = reserved
      ..overhang = overhang
      ..textDirection = textDirection
      ..trail = trail;
  }
}

class _RenderDieBand extends RenderShiftedBox {
  _RenderDieBand(
    this._reserved,
    this._overhang,
    this._textDirection,
    this._trail,
  ) : super(null);

  double _reserved;
  double _overhang;
  TextDirection _textDirection;
  double _trail;

  set trail(double value) {
    if (value != _trail) {
      _trail = value;
      markNeedsLayout();
    }
  }

  set reserved(double value) {
    if (value != _reserved) {
      _reserved = value;
      markNeedsLayout();
    }
  }

  set overhang(double value) {
    if (value != _overhang) {
      _overhang = value;
      markNeedsLayout();
    }
  }

  set textDirection(TextDirection value) {
    if (value != _textDirection) {
      _textDirection = value;
      markNeedsLayout();
    }
  }

  double get _lead => _reserved + _overhang;

  BoxConstraints _childConstraints(BoxConstraints constraints) {
    if (!constraints.hasBoundedWidth) {
      return constraints.loosen();
    }
    return BoxConstraints(
      maxWidth: math.max(0, constraints.maxWidth - _lead - _trail),
      maxHeight: constraints.maxHeight,
    );
  }

  Size _sizeFor(BoxConstraints constraints, Size childSize) {
    if (!constraints.hasBoundedWidth) {
      return constraints.constrain(childSize);
    }
    return constraints.constrain(Size(constraints.maxWidth, childSize.height));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    return _sizeFor(
      constraints,
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = _sizeFor(constraints, child.size);
    double start = (size.width - child.size.width) / 2;
    // Centred while it fits; otherwise kept clear of the corner controls at
    // the end first, then of the hint control at the start.
    if (start + child.size.width > size.width - _trail) {
      start = size.width - _trail - child.size.width;
    }
    if (start < _lead) {
      start = _lead;
    }
    final double dx = _textDirection == TextDirection.ltr
        ? start
        : size.width - start - child.size.width;
    (child.parentData! as BoxParentData).offset = Offset(dx, 0);
  }
}

/// C-492 D6: centres the header band's line on the row. A line that fits is
/// centred vertically; a taller one starts at the row's top and paints down
/// over the body. The row's own size is kept, so the line takes no space.
class _HeaderBandLine extends SingleChildLayoutDelegate {
  _HeaderBandLine(this.maxWidth);

  final double maxWidth;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(maxWidth: maxWidth);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    return Offset(
      (size.width - childSize.width) / 2,
      math.max(0, (size.height - childSize.height) / 2),
    );
  }

  @override
  bool shouldRelayout(_HeaderBandLine oldDelegate) {
    return oldDelegate.maxWidth != maxWidth;
  }
}

/// The quick message line: the preset id, the seat that said it, the start
/// serial the bubble and the chip pop restart on, and the timer that takes it
/// down.
class _ChatEntry {
  _ChatEntry({
    required this.id,
    this.text,
    required this.seat,
    required this.serial,
    required this.clearOfChatButton,
    required this.timer,
  });

  final String id;

  /// A typed line, as received. Null for a quick message.
  final String? text;
  final int seat;
  final int serial;

  /// Whether the chat button was on the header row when the line was born, so
  /// the line keeps clear of it after the button goes. C-500 D4.
  final bool clearOfChatButton;
  final Timer timer;
}

/// C-596 D2: a quick message that arrived inside the line up's minimum dwell
/// and waits for its turn.
class _WaitingChat {
  const _WaitingChat({required this.id, required this.seat, this.text});

  final String id;
  final String? text;
  final int seat;
}

/// C-468 D5: one capture waiting for the mover's landing.
class _PendingGloat {
  _PendingGloat({
    required this.seat,
    required this.token,
    required this.capturedSeats,
    required this.stickerSeed,
  });

  final int seat;
  final int token;
  final List<int> capturedSeats;
  final int stickerSeed;
  Timer? fallbackTimer;
}

/// C-268 rules 3 to 5: landing cues held for mover (seat, token).
class _PendingLandingCues {
  _PendingLandingCues({
    required this.seat,
    required this.token,
    required this.cues,
    this.victimSeat,
  });

  final int seat;
  final int token;
  final List<FeedbackCue> cues;

  /// The seat of the first captured token, named by the capture lines.
  final int? victimSeat;
  Timer? fallbackTimer;
}

/// C-520 D3. The 300 ms horizontal shake a refused tap on the chat button
/// gets: the hint control's rule (sin(t * 4 pi), 0.18 of the visual size,
/// decaying). Always mounted; a new [serial] starts one shake. Motion off
/// holds still; the mark carries it then.
class _ChatShake extends StatefulWidget {
  const _ChatShake({required this.serial, required this.child});

  final int serial;
  final Widget child;

  @override
  State<_ChatShake> createState() => _ChatShakeState();
}

class _ChatShakeState extends State<_ChatShake>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shake;

  @override
  void initState() {
    super.initState();
    _shake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
      value: 1,
    );
  }

  @override
  void didUpdateWidget(_ChatShake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.serial != oldWidget.serial &&
        !MediaQuery.disableAnimationsOf(context)) {
      _shake.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _shake,
      child: widget.child,
      builder: (BuildContext context, Widget? staticChild) {
        final double t = _shake.value;
        final double dx = math.sin(t * math.pi * 4) * 48 * 0.18 * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: staticChild);
      },
    );
  }
}

/// C-520 D2. The ring around the resting chat button: full when the rest
/// starts, empty when it ends. [span] is the rest's whole length. The screen
/// mounts it for one rest under a new key each time and drops it when the
/// button is ready. Motion on, the arc drains smoothly; under
/// `disableAnimations` it steps once a second.
class _ChatRestRing extends StatefulWidget {
  const _ChatRestRing({super.key, required this.span});

  final Duration span;

  @override
  State<_ChatRestRing> createState() => _ChatRestRingState();
}

class _ChatRestRingState extends State<_ChatRestRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drain;
  // The share of the rest still to run; the painter repaints on it.
  final ValueNotifier<double> _left = ValueNotifier<double>(1);
  late final _RestRingPainter _painter = _RestRingPainter(_left);
  Timer? _step;
  int _steps = 0;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    _drain = AnimationController(vsync: this, duration: widget.span);
    _drain.addListener(() {
      if (_reduced != true) {
        _left.value = _share(1 - _drain.value);
      }
    });
  }

  double _share(double left) => widget.span.inMilliseconds <= 0 ? 0 : left;

  void _pushSteps() {
    final int spanMs = widget.span.inMilliseconds;
    _left.value = _share(math.max(0, spanMs - _steps * 1000) / spanMs);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced == _reduced) {
      return;
    }
    final bool first = _reduced == null;
    _reduced = reduced;
    if (reduced) {
      _steps = first
          ? 0
          : (_drain.value * widget.span.inMilliseconds / 1000).floor();
      _drain.stop();
      _pushSteps();
      _step?.cancel();
      _step = Timer.periodic(const Duration(seconds: 1), (Timer timer) {
        if (!mounted) {
          return;
        }
        _steps += 1;
        _pushSteps();
        if (_steps * 1000 >= widget.span.inMilliseconds) {
          timer.cancel();
        }
      });
    } else {
      _step?.cancel();
      _step = null;
      _drain.forward(
        from: first ? 0 : _steps * 1000 / widget.span.inMilliseconds,
      );
    }
  }

  @override
  void dispose() {
    _step?.cancel();
    _drain.dispose();
    _left.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        key: const Key('game-chat-rest-ring'),
        size: const Size.square(48),
        painter: _painter,
      ),
    );
  }
}

class _RestRingPainter extends CustomPainter {
  _RestRingPainter(this.share) : super(repaint: share);

  /// The share of the rest still to run, 1 down to 0.
  final ValueNotifier<double> share;

  @override
  void paint(Canvas canvas, Size size) {
    final double left = share.value;
    if (left <= 0) {
      return;
    }
    const double width = 2.5;
    final Rect box = (Offset.zero & size).deflate(width / 2);
    canvas.drawArc(
      box,
      -math.pi / 2,
      2 * math.pi * left,
      false,
      Paint()
        ..color = LudoColors.inkMuted
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _RestRingPainter oldDelegate) =>
      oldDelegate.share != share;
}

/// C-656: the events the 2026-11 ruleset adds to the below-die slot.
enum _RulesetNoticeKind {
  releaseMine,
  releaseOther,
  releaseDeclined,
  releaseTakenOthers,
  releaseTakenGranted,
  releaseBanked,
  finishedMine,
  finishedOther,
  retiredLeft,
  retiredAbsent,
  retiredKicked,
  kickBack,
  kickFailed,
}

/// One such notice: what happened, to whom (the name as the room showed it
/// when it happened) and, for a place, which.
class _RulesetNotice {
  const _RulesetNotice(this.kind, {this.name = '', this.place});

  final _RulesetNoticeKind kind;
  final String name;
  final int? place;

  Key get key {
    switch (kind) {
      case _RulesetNoticeKind.releaseMine:
      case _RulesetNoticeKind.releaseOther:
      case _RulesetNoticeKind.releaseDeclined:
      case _RulesetNoticeKind.releaseTakenOthers:
      case _RulesetNoticeKind.releaseTakenGranted:
      case _RulesetNoticeKind.releaseBanked:
        return const Key('game-release-notice');
      case _RulesetNoticeKind.finishedMine:
      case _RulesetNoticeKind.finishedOther:
        return const Key('game-seat-finished-notice');
      case _RulesetNoticeKind.retiredLeft:
      case _RulesetNoticeKind.retiredAbsent:
      case _RulesetNoticeKind.retiredKicked:
        return const Key('game-seat-retired-notice');
      case _RulesetNoticeKind.kickBack:
      case _RulesetNoticeKind.kickFailed:
        return const Key('game-kick-refused-notice');
    }
  }
}

/// C-656 S6, C-682: the host's remove question in the board's own colours,
/// one place for the game's away mark and the lobby's seat card. Resolves
/// true when Remove was chosen (the route goes without an exit animation, so
/// the change that follows is the only motion) and false or null otherwise.
/// [onRoute] receives the sheet's route so a caller can close it when the
/// seat it asks about changes under the host's finger.
Future<bool?> showKickSheet(
  BuildContext context, {
  required int seat,
  required String name,
  required bool seatPresent,
  bool computer = false,
  void Function(Route<bool> route)? onRoute,
}) {
  final AppLocalizations loc = AppLocalizations.of(context);
  return showModalBottomSheet<bool>(
    context: context,
    backgroundColor: LudoColors.paperElevated,
    barrierColor: LudoColors.ink.withValues(alpha: 0.45),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (BuildContext sheetContext) {
      final ModalRoute<bool>? sheetRoute = ModalRoute.of<bool>(sheetContext);
      if (sheetRoute != null) {
        onRoute?.call(sheetRoute);
      }
      return KickSheet(
        seat: seat,
        computer: computer,
        computerLabel: loc.seatOriginBot,
        title: loc.kickSheetTitle(name),
        removeLabel: loc.kickSheetRemove,
        waitLabel: seatPresent ? loc.kickSheetKeep : loc.kickSheetWait,
        onRemove: () =>
            Navigator.of(sheetContext).removeRoute(sheetRoute!, true),
        onWait: () => Navigator.of(sheetContext).pop(false),
      );
    },
  );
}

/// C-656 S6: the host's remove sheet. The absent seat's mark on a disc of its
/// colour, one question, two big buttons. Remove is the filled one; Wait is
/// the way back and is as easy to reach. C-708: a computer seat's title
/// carries the robot mark ahead of its name.
class KickSheet extends StatelessWidget {
  const KickSheet({
    super.key,
    required this.seat,
    this.computer = false,
    this.computerLabel = '',
    required this.title,
    required this.removeLabel,
    required this.waitLabel,
    required this.onRemove,
    required this.onWait,
  });

  final int seat;

  /// The seat is a computer's: the title wears the robot mark.
  final bool computer;

  /// What the robot mark says to a screen reader.
  final String computerLabel;
  final String title;
  final String removeLabel;
  final String waitLabel;
  final VoidCallback onRemove;
  final VoidCallback onWait;

  @override
  Widget build(BuildContext context) {
    final Color seatColor = LudoColors.seats[seat.clamp(0, 3)];
    return SafeArea(
      // C-661 S3: scrolls only when the content is taller than the sheet.
      child: SingleChildScrollView(
        child: Padding(
          key: Key('kick-sheet-$seat'),
          padding: const EdgeInsets.fromLTRB(
            kSpace5,
            kSpace4,
            kSpace5,
            kSpace4,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: seatColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: LudoColors.dieFace, width: 3),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: LudoColors.ink.withValues(alpha: 0.2),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: SeatMark(seat: seat, size: 28),
                ),
              ),
              const SizedBox(height: kSpace3),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  if (computer) ...<Widget>[
                    Semantics(
                      key: Key('kick-sheet-bot-$seat'),
                      label: computerLabel,
                      child: ExcludeSemantics(
                        child: Icon(
                          Icons.smart_toy_rounded,
                          size: 24,
                          color: seatColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: kSpace2),
                  ],
                  Flexible(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: LudoColors.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: kSpace4),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('kick-sheet-wait'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(56),
                        foregroundColor: LudoColors.ink,
                        side: const BorderSide(color: LudoColors.ink, width: 2),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: onWait,
                      child: Text(waitLabel),
                    ),
                  ),
                  const SizedBox(width: kSpace3),
                  Expanded(
                    child: FilledButton(
                      key: const Key('kick-sheet-remove'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(56),
                        backgroundColor: LudoColors.action,
                        foregroundColor: LudoColors.actionOn,
                        shape: const StadiumBorder(),
                      ),
                      onPressed: onRemove,
                      child: Text(removeLabel),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
