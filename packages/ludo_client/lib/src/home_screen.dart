import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/gen/app_localizations.dart';
import 'account.dart';
import 'account_record.dart';
import 'account_sheet.dart';
import 'ads/ad_pacer.dart';
import 'ads/ad_service.dart';
import 'app_floor.dart';
import 'app_notice.dart';
import 'code_ban_notice.dart';
import 'create_room_sheet.dart';
import 'deep_link.dart';
import 'die_mark.dart' show dieMarkSize, homeDieMarkSize;
import 'feedback.dart';
import 'google_mark.dart';
import 'game_screen.dart' show GameScreenResult;
import 'home_brand.dart';
import 'home_logo_panel.dart';
import 'home_style.dart';
import 'level_frame.dart';
import 'lobby_screen.dart' show LobbyAction;
import 'net/connection.dart' show RoomToggles;
import 'net/room_controller.dart';
import 'net/snapshot.dart';
import 'photo_avatar.dart';
import 'photo_controls.dart';
import 'profile_photo.dart' show devicePhotoStore;
import 'profile_screen.dart';
import 'queue_sheet.dart';
import 'join_sheet.dart';
import 'room_code.dart';
import 'room_route.dart';
import 'server_config.dart';
import 'refused_shake.dart';
import 'session_memory.dart';
import 'sound_toggle.dart';
import 'system_bars.dart';
import 'theme.dart';
import 'update_required_view.dart' show UpdateLauncher, openUpdateStore;
import 'verify_link.dart';

/// How long the name dialog's field shakes when it is saved with no name, the
/// same small shake every refused tap in the app gets.
const Duration kNameShakeDuration = Duration(milliseconds: 260);

/// The name chip's avatar across, and across inside the level frame (X308e),
/// small enough that the framed avatar stays within the chip's height.
const double _kNameChipAvatar = 36;
const double _kNameChipFramedAvatar = 30;

/// Home screen: one branded composition (wordmark, tagline, die mark), the
/// player's name on a chip at the top, and three play buttons: Random game
/// joins the waiting line in one tap, Play with friends opens the sheet that
/// creates a room or joins one by code, and Play the computer opens the 2 or
/// 4 player choice. A play button tapped with no name asks for one first.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onToggleLocale,
    this.controllerFactory = defaultRoomControllerFactory,
    this.initialLinkReader = noInitialLink,
    this.linkStream = noLinkStream,
    this.clock,
    this.appFloorFetcher = defaultAppFloorFetcher,
    this.appNoticeFetcher = defaultAppNoticeFetcher,
    this.appFloorInfoFetcher,
    this.appBuildReader = defaultAppBuildReader,
    this.updateLauncher,
    this.softUpdateDismissals = const PrefsSoftUpdateDismissals(),
  });

  /// Flips the app between its two supported locales.
  final VoidCallback onToggleLocale;

  /// Builds the [RoomController] a Create Room or Join Room tap pushes a
  /// [LobbyScreen] with. The real default opens a real socket; a test
  /// substitutes one built over a fake transport.
  final RoomControllerFactory controllerFactory;

  /// Reads the link that launched the app, if any (the cold-start path).
  /// Defaults to a reader that never finds one, so a widget pumped with no
  /// arguments never touches a real platform channel.
  final InitialLinkReader initialLinkReader;

  /// A stream of links arriving while the app is already running (the
  /// warm-start path). Defaults to a stream that never emits, for the same
  /// reason as [initialLinkReader].
  final LinkStreamOpener linkStream;

  /// C-322 rule 2: the "now" a finished game is recorded at, and rule 4's
  /// 90-day window is measured against the same clock, so a test can
  /// inject a fixed time instead of depending on the wall clock.
  /// Null means the wall clock.
  final DateTime Function()? clock;

  /// Section 40 rule 2: asks the server for its update floor. Defaults to the
  /// real request; a test substitutes a fake.
  final AppFloorFetcher appFloorFetcher;

  /// Section 48.3: asks the server for its notice (maintenance, switches, the
  /// announcement). Defaults to the real request; a test substitutes a fake.
  final AppNoticeFetcher appNoticeFetcher;

  /// Section 40 rule 9: the floor and the newest live build in one answer.
  /// When null, the screen uses [defaultAppFloorInfoFetcher] if
  /// [appFloorFetcher] is the default, and otherwise reads [appFloorFetcher]
  /// with the latest taken to be the floor (no soft notice).
  final AppFloorInfoFetcher? appFloorInfoFetcher;

  /// Section 40 rule 9: where a closed soft notice is remembered.
  final SoftUpdateDismissals softUpdateDismissals;

  /// Section 40 rule 4: this app's own build, compared with the floor.
  final AppBuildReader appBuildReader;

  /// How the update banner's button opens a store address. Null means
  /// `url_launcher`.
  final UpdateLauncher? updateLauncher;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// C-682: the lines home can show after a join that ended without a seat.
enum _AccountNotice { failed, unavailable, deleted }

enum _KnockNotice { notJoined, full, switchedOff, kicked }

class _HomeScreenState extends State<HomeScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // C-701: the room code lives in the join sheet now; home keeps the text and
  // its error line so both survive the sheet closing and opening again.
  final TextEditingController _codeController = TextEditingController();
  // The player's name. Shown on the name chip at the top of home and changed
  // only through the name dialog the chip opens.
  final TextEditingController _nameController = TextEditingController();
  final ValueNotifier<String?> _codeError = ValueNotifier<String?>(null);
  // True while the name dialog is up, so a second ask does not stack another.
  bool _nameDialogUp = false;

  // Refused-tap motion counters (X255): each bump plays one shake or pulse.
  final RefusedMotionTrigger _floorShakeRejoin = RefusedMotionTrigger();
  final RefusedMotionTrigger _floorShakeRandom = RefusedMotionTrigger();
  final RefusedMotionTrigger _floorShakeFriends = RefusedMotionTrigger();
  final RefusedMotionTrigger _floorShakeComputer = RefusedMotionTrigger();
  final RefusedMotionTrigger _floorBannerPulse = RefusedMotionTrigger();
  final RefusedMotionTrigger _googleShake = RefusedMotionTrigger();
  // C-701: a tapped room link that arrived with no name. Joined as soon as a
  // name is saved in the name dialog.
  String? _linkWaitingForName;
  // C-701: an incoming room link this app cannot read. Shown as a home notice,
  // since the code field it used to mark is no longer on home.
  bool _linkInvalidNotice = false;
  // C-701: the waiting line or a computer game ended without a seat; the
  // controller's error code, worded by [_lineErrorText].
  String? _lineErrorCode;
  bool _removedNotice = false;
  // C-447 D4: shown in the same slot as [_removedNotice] after a resume the
  // server refused (the room was reaped or the seat taken back).
  bool _gameGoneNotice = false;
  // Section 43 item 5: the room code an ALREADY_IN_ROOM refusal named, read
  // off the controller before it is retired, until the follow-up has run.
  String? _alreadyInCode;
  // C-529 D3: the lobby's room closed while the player was away. Null when
  // there is no such notice, otherwise which of the two lines it carries.
  GameScreenResult? _roomClosedNotice;
  // C-682: how a typed-code knock ended without a seat, or the lobby kick that
  // sent this player home. Null when there is no such line.
  _KnockNotice? _knockNotice;
  // Section 32 item 12: the ban a typed-code join, a rejected knock or a host
  // removal just told this phone about. Null when there is none to show.
  CodeBan? _codeBan;
  // Section 36.6: the account service this screen listens to, whether a
  // sign-in or a deletion is in flight, and the line the last one left.
  late final AccountService _account;
  bool _accountBusy = false;
  _AccountNotice? _accountNotice;
  // X308e: the signed-in player's level on the name chip, read from the
  // profile the server already serves (`GET /account/profile`, section
  // 44.4). Null for a guest, before the answer comes, and after a failed
  // read: the chip then shows no level at all, never a stand-in number.
  int? _level;
  // The account key [_level] was read under. A sign out or another account
  // drops the level; an answer for a key no longer current is ignored.
  String? _levelKey;
  // Counts reads, so only the newest answer is kept.
  int _levelRead = 0;
  // C-701: the ban a CODE_BANNED answer gave the code typed in the join
  // sheet. Shown in the sheet, where the code was typed, while it is up.
  final ValueNotifier<CodeBan?> _sheetCodeBan = ValueNotifier<CodeBan?>(null);
  // C-701: true while the join sheet is up, so a typed-code ban lands in it.
  bool _joinSheetUp = false;
  // C-701: the join sheet's route while it is up. The sheet reads home's code
  // controller and notifiers; if home goes first, the sheet is taken down and
  // those are released only once it is gone.
  Route<Object?>? _joinSheetRoute;
  // C-529 D4: the code a room link filled into the code field, kept only
  // while the field still holds exactly it. A Join tap on it is a link join.
  String? _linkFilledCode;
  // C-447 D3: the one automatic resume this screen state ever starts.
  bool _autoResumeStarted = false;
  // C-447 D3b: the initial link reader has answered (a link, null or an
  // error), so a cold link has had its say before the stored seat resumes.
  bool _initialLinkSettled = false;
  // C-447 D3b: a valid room link was decided by this screen, whichever path
  // delivered it; the link then wins and the stored seat does not resume.
  bool _linkHadSay = false;
  // C-447 D3b: the stored seat waiting for the reader, with the bound that
  // stops the wait (the same 500 ms as the link hold, measured from the
  // moment the session-memory load completed).
  SessionMemory? _autoResumeWaiting;
  Timer? _autoResumeTimer;
  StreamSubscription<Uri>? _linkSubscription;
  late final AnimationController _enter;
  bool _enterMotionArmed = false;
  List<String> _recentCodes = const <String>[];
  RoomController? _ownedController;
  // H3: the seat rejoin button shows exactly when this is non-null. C-669 R1:
  // always the last record this screen wrote to or cleared from storage, set
  // by the one-time load, by every write of H1 and cleared by H2.
  SeatRecord? _seatRecord;
  // C-669 r2 D2: when [_seatRecord] was saved, so the trust age (C-447 D2)
  // holds inside one app life as it does at the load: from the load's own
  // saved time, or from this screen's write. Null with no record, or for a
  // record whose stored time was absent (kept as the load keeps it).
  DateTime? _seatSavedAt;
  // C-669 r2 D1: bumped by every write or clear of [_seatRecord], so a walk-off
  // that sat in leave() can tell that a newer controller changed the record
  // while it waited, and then leaves the record alone.
  int _seatGeneration = 0;
  // C-322 rule 3: home-last-game shows exactly when this is non-null and
  // not yet past rule 4's window. Set from _restoreSessionMemory's one-time
  // load, and again by _maybeRecordLastGame the moment a finished game is
  // observed, so the entry is there the instant the game route pops.
  LastGame? _lastGame;
  // C-322 rule 2's own dedupe, independent of which controller is owned:
  // the gameId of the last LastGame this screen itself wrote, so a second
  // controller later observing the same already-recorded game (a resumed
  // finished room, say) never overwrites a true finishedAt with a later
  // one. Seeded from storage on restore, not reset per controller.
  String? _lastGameWrittenId;
  // H1's per-controller dedupe: the last record written to SessionMemory
  // for the controller currently owned, so a chatty controller does not
  // write the same seat on every notification. Reset whenever a new
  // controller is watched.
  SeatRecord? _lastRecordedSeatWritten;
  // C-451 D6: when this state last wrote the seat record, by widget.clock,
  // so a long game keeps the stored saved time within kSeatRecordRefresh of
  // now. Reset with _lastRecordedSeatWritten.
  DateTime? _lastSeatWriteAt;
  // H2's per-controller dedupe for the finished/seat-gone clear, reset the
  // same way.
  bool _seatClearedForOwned = false;
  // C-669 R3: the clear above was because the room finished, so a rematch
  // lobby or game of the same controller writes the seat again at once and
  // re-arms the clear. A seat that is gone for good never re-arms.
  bool _seatClearedByFinish = false;
  // Order 296: session memory must finish loading before deciding whether a
  // link joins or leaves the code filled for a first-time player.
  bool _sessionMemoryLoaded = false;
  // Order 296 rule 5: a link arriving before session memory loads is held
  // until the load finishes, with the latest link winning.
  Uri? _pendingLinkUri;
  // Order 296 rule 5b: bounded hold on a pending link before falling back to
  // the first-time player behaviour.
  Timer? _linkHoldTimer;
  // Order 296 rule 6: guards against pushing duplicate routes when Android
  // delivers the same link through both initial link reader and the stream.
  bool _linkJoinInFlight = false;
  // Set as the first line of dispose(), before anything else runs.
  // _retireOwnedController's own setState guard reads this alongside
  // `mounted`, synchronously true from the top of dispose() rather than
  // depending on the framework's own unmount bookkeeping.
  bool _screenDisposed = false;
  // Section 40 rule 3: the floor the server last gave. Null until one answer
  // was read, and a later request that gives none leaves it as it is.
  int? _floor;
  // Section 40 rule 9: the newest live build the server last gave, and the
  // latest the player closed the soft notice for. The notice waits until
  // the dismissal was read, so a closed notice never flashes back.
  int? _latest;
  int? _softDismissed;
  bool _softDismissedLoaded = false;
  bool _softDismissedLoading = false;
  // Section 40 rule 2: at most one request for the floor in flight.
  bool _floorInFlight = false;
  // Section 48.3: at most one request for the notice in flight.
  bool _noticeInFlight = false;
  // The announcement the player closed, as `en + '\n' + ar`. Null until the
  // stored one is read, or when none was closed.
  String? _dismissedAnnouncement;
  bool _announcementMemoryLoaded = false;
  bool _announcementMemoryRequested = false;
  // True while a store open is in flight, so a double tap opens it once.
  bool _updateOpening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshFloor();
      _refreshNotice();
    });
    currentAppNotice.addListener(_onNoticeChanged);
    _adService = adService;
    _adService.privacyChoicesNeeded.addListener(_onPrivacyChoicesChanged);
    _readAnnouncementMemoryIfNeeded();
    _codeController.addListener(_clearErrorOnEdit);
    _account = accountService;
    _account.addListener(_onAccountChanged);
    _syncLevel();
    unawaited(_restoreSessionMemory());
    // Duration and reduced-motion short-circuit need Theme / MediaQuery, which
    // are not available until [didChangeDependencies].
    _enter = AnimationController(vsync: this);
    try {
      widget.initialLinkReader().then(
        (uri) {
          if (uri != null) {
            _handleLink(uri);
          }
          _settleInitialLink();
        },
        onError: (Object error, StackTrace stackTrace) {
          _reportLinkError(error, stackTrace, 'reading the initial link');
          _settleInitialLink();
        },
      );
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'reading the initial link');
      _initialLinkSettled = true;
    }
    try {
      _linkSubscription = widget.linkStream().listen(
        _handleLink,
        onError: (Object error, StackTrace stackTrace) {
          _reportLinkError(error, stackTrace, 'listening to the link stream');
        },
      );
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'listening to the link stream');
    }
  }

  /// Reports a failure on either deep-link path through the framework's
  /// non-fatal channel. Neither path is allowed to show anything to the
  /// player: a link that could not be read leaves home as it was, and the
  /// player can still type the code in the join sheet.
  void _reportLinkError(Object error, StackTrace stackTrace, String context) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'ludo client',
        context: ErrorDescription(context),
      ),
    );
  }

  /// Joins or rejoins the room an incoming link names when Home is the
  /// current route (order 296, C-394).
  ///
  /// A stored seat for that room resumes, whether or not a name is stored.
  /// Otherwise a non-empty name joins with that name. With no name the link
  /// is kept, the name dialog opens, and the join goes as soon as a name is
  /// saved.
  ///
  /// Nothing happens while another route (a lobby, a game, a sheet) is above
  /// Home (rule B5). A link id that cannot be read shows the invalid-code
  /// line as a home notice.
  void _handleLink(Uri uri) {
    if (!mounted) {
      return;
    }
    if (!isAppRoomLinkUri(uri)) {
      // Not a room link at all: wrong scheme, wrong host or wrong path
      // shape. That is not the player's mistake, so it gets the documented
      // fallback on _reportLinkError above -- the code field is left for
      // the player to fill in by hand -- and nothing here touches it.
      return;
    }
    // Section 31: a room link carries a link id, never a code. A six-letter
    // code in /r/ is not one of ours and reads as an unreadable link.
    final String? linkId = roomLinkIdFromUri(uri);
    final bool codeIsValid = linkId != null;
    setState(() {
      _linkInvalidNotice = !codeIsValid;
    });
    if (!codeIsValid) {
      // Rule 4: an invalid code never joins and clears any link pending on
      // session memory (the latest link wins).
      _pendingLinkUri = null;
      _linkHoldTimer?.cancel();
      _linkHoldTimer = null;
      return;
    }
    if (!_sessionMemoryLoaded) {
      // Rule 5: held until session memory finishes loading; the latest
      // incoming link wins.
      // Rule 5b: bounded to 500 ms, so a store that never answers cannot
      // hold a link forever; past that it is treated as a first-time player.
      _pendingLinkUri = uri;
      _linkHoldTimer ??= Timer(
        const Duration(milliseconds: 500),
        _onLinkHoldTimeout,
      );
      return;
    }
    _decideLinkAction(linkId);
  }

  /// Evaluates whether an incoming link with valid [code] can push into the
  /// room or should leave the code filled in place (order 296, C-394).
  ///
  /// The seat-record check stands on its own, ahead of the stored-name
  /// check: resume needs no name, and neither check is the last-table chip.
  void _decideLinkAction(String linkId) {
    if (!mounted) {
      return;
    }
    _linkHadSay = true;
    final bool isCurrent = ModalRoute.of(context)?.isCurrent ?? false;
    if (isCurrent && !_linkJoinInFlight) {
      // C-681 R1: a link for a room this phone still holds a seat in takes
      // that seat back, the same as a typed code equal to the stored code.
      final SeatRecord? held = _seatRecordForLink(linkId);
      if (held != null) {
        _linkJoinInFlight = true;
        unawaited(
          _rejoinRoom(held).whenComplete(() => _linkJoinInFlight = false),
        );
        return;
      }
      // The tapped link is the one tap. C-701 (X226): with no name there is
      // nothing to send, so the link waits for one.
      if (_typedName.isEmpty) {
        _waitForNameThenJoin(linkId);
        return;
      }
      unawaited(_joinFromLink(linkId));
    }
    // Home under another route (rule 3), or a join already in flight
    // (rule 6): the link does not navigate.
  }

  /// A link arrived with no name. The link is kept and the name dialog opens;
  /// [_joinWaitingLink] joins once a name is saved there.
  void _waitForNameThenJoin(String linkId) {
    setState(() {
      _linkWaitingForName = linkId;
    });
    unawaited(_askForName());
  }

  /// A link waiting for a name joins now that one is saved.
  Future<void> _joinWaitingLink() async {
    final String? linkId = _linkWaitingForName;
    if (linkId == null || _typedName.isEmpty || !mounted) {
      return;
    }
    setState(() {
      _linkWaitingForName = null;
    });
    if (_linkJoinInFlight) {
      return;
    }
    await _joinFromLink(linkId);
  }

  /// The trimmed name; empty when none was given. Never stands in a default
  /// (C-701, X226).
  String get _typedName => _nameController.text.trim();

  /// Opens the name dialog over home. [then] is the play action a tap with
  /// no name asked for: it runs as soon as a valid name is saved, and the
  /// dialog's button says so. With no [then], a link waiting for a name
  /// joins once one is saved. Cancel keeps the name as it was and runs
  /// nothing. A saved name is kept at once in session memory, as a name used
  /// for a game is.
  Future<void> _askForName({Future<void> Function()? then}) async {
    if (_nameDialogUp || !mounted) {
      return;
    }
    _nameDialogUp = true;
    final String? saved;
    try {
      saved = await showDialog<String>(
        context: context,
        builder: (BuildContext dialogContext) => Theme(
          data: homeTheme(Theme.of(dialogContext)),
          child: _NameDialog(
            initial: _nameController.text,
            continues: then != null || _linkWaitingForName != null,
            // Section 51: a guest who opened the dialog from the name chip
            // can also set a photo, kept on this phone only. A play button
            // that asked for a name keeps the dialog to the name.
            guestPhoto:
                then == null && _linkWaitingForName == null && !googleSignedIn,
          ),
        ),
      );
    } finally {
      _nameDialogUp = false;
    }
    final String name = saved ?? '';
    if (!mounted || name.isEmpty) {
      return;
    }
    setState(() {
      _nameController.text = name;
    });
    unawaited(SessionMemory.recordName(name));
    if (then != null) {
      await then();
    } else {
      await _joinWaitingLink();
    }
  }

  /// The name chip's tap: change the name.
  void _onNameChip() {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    unawaited(_askForName());
  }

  /// X255: a tap on a control that is off below the update floor. The cue
  /// plays, the control shakes and the banner that says why pulses. Nothing
  /// opens and nothing is sent.
  void _refuseBelowFloor(String which) {
    FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    switch (which) {
      case 'rejoin':
        _floorShakeRejoin.fire();
      case 'random':
        _floorShakeRandom.fire();
      case 'friends':
        _floorShakeFriends.fire();
      case 'computer':
        _floorShakeComputer.fire();
    }
    _floorBannerPulse.fire();
  }

  /// Wraps a control that is off below the floor: it keeps its dimmed look
  /// and its disabled semantics but receives the tap.
  Widget _floorRefusing({
    required String which,
    required RefusedMotionTrigger trigger,
    required Widget child,
  }) {
    return RefusedMotion(
      key: ValueKey<String>('home-floor-shake-$which'),
      trigger: trigger,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () => _refuseBelowFloor(which),
        child: child,
      ),
    );
  }

  /// Resolves any pending link held while session memory was loading
  /// (rule 5). Returns true when a link with a valid code was decided, so
  /// the caller knows the link, not the stored seat, has the say on what
  /// Home does next (C-447 D3).
  bool _drainPendingLink() {
    _linkHoldTimer?.cancel();
    _linkHoldTimer = null;
    final Uri? uri = _pendingLinkUri;
    _pendingLinkUri = null;
    if (uri == null) {
      return false;
    }
    final String? linkId = roomLinkIdFromUri(uri);
    if (linkId == null) {
      return false;
    }
    _decideLinkAction(linkId);
    return true;
  }

  /// C-447 D3: starts the resume a tap on `home-rejoin-button` would start,
  /// once, when the stored seat is fresh. Called only from the completion of
  /// the session-memory load, after the pending link had its turn. Does
  /// nothing when a link was decided in that completion (a link for the same
  /// code made its own rejoin, a link for another code wins and leaves the
  /// button), when Home is not the current route, or when a link join is
  /// already in flight.
  void _maybeAutoResume(SeatRecord? record, DateTime? savedAt) {
    if (record == null || savedAt == null || _autoResumeStarted) {
      return;
    }
    if (!mounted || _linkJoinInFlight || _linkHadSay) {
      return;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    _autoResumeStarted = true;
    unawaited(_rejoinRoom(record));
  }

  /// C-447 D3b: the initial link reader answered. Any link it returned has
  /// already been handled by the caller, so a stored seat that was waiting
  /// for the reader may now decide.
  void _settleInitialLink() {
    _initialLinkSettled = true;
    _finishAutoResumeWait();
  }

  /// C-447 D3b: ends the wait for the initial link reader, because it
  /// answered or because 500 ms passed since the load completed, and runs
  /// the one auto-resume decision.
  void _finishAutoResumeWait() {
    final SessionMemory? memory = _autoResumeWaiting;
    if (memory == null) {
      return;
    }
    _autoResumeWaiting = null;
    _autoResumeTimer?.cancel();
    _autoResumeTimer = null;
    _maybeAutoResume(memory.seatRecord, memory.seatSavedAt);
  }

  /// Decides a pending link held while session memory was loading as a
  /// first-time player when the 500 ms hold bound expires (order 296 rule 5b).
  void _onLinkHoldTimeout() {
    _linkHoldTimer = null;
    if (!mounted) {
      return;
    }
    final Uri? uri = _pendingLinkUri;
    _pendingLinkUri = null;
    if (uri == null) {
      return;
    }
    final String? linkId = roomLinkIdFromUri(uri);
    if (linkId != null) {
      _decideLinkAction(linkId);
    }
  }

  /// Runs a link-driven join, guarding against duplicate pushes while the
  /// route is in flight (rule 6).
  Future<void> _joinFromLink(String linkId) async {
    if (_belowFloor) {
      return;
    }
    _linkJoinInFlight = true;
    try {
      await _joinByLink(linkId);
    } finally {
      _linkJoinInFlight = false;
    }
  }

  /// Clears a standing code error on every edit, so a message raised by a
  /// failed Join tap does not sit under a code the player has since
  /// corrected.
  void _clearErrorOnEdit() {
    if (_linkFilledCode != null &&
        normalizeRoomCode(_codeController.text) != _linkFilledCode) {
      _linkFilledCode = null;
    }
    _codeError.value = null;
  }

  /// Restores a stored name (from the name dialog, a create or a join), last
  /// successful-create
  /// seats, the last-table chip, recent join codes, a seat record held
  /// across a process kill (H3), and the last finished game's verify link
  /// (C-322 rule 3) from [SessionMemory]. An empty or unreadable store
  /// leaves the name empty, the four-seat disclosure, no recent
  /// chips, no rejoin button and no home-last-game entry as they are. The
  /// load itself returns empty on failure, so nothing is caught here.
  /// Completing the load marks session memory as loaded, drains any
  /// pending room link (order 296) and, when no link was decided and the
  /// stored seat is fresh, resumes it on its own once (C-447 D3). A stored
  /// name fills the name chip on its own; the last-table chip still requires
  /// a seat count too.
  Future<void> _restoreSessionMemory() async {
    SessionMemory? memory;
    try {
      final SessionMemory loaded = await SessionMemory.load(
        clock: widget.clock,
      );
      memory = loaded;
      if (!mounted) {
        return;
      }
      final bool hasTable = loaded.hasLastTable;
      final bool hasCodes = loaded.recentCodes.isNotEmpty;
      final SeatRecord? seatRecord = loaded.seatRecord;
      final LastGame? lastGame = loaded.lastGame;
      final String? storedName = loaded.lastName;
      final bool hasStoredName = storedName != null && storedName.isNotEmpty;
      if (lastGame != null) {
        // C-322 rule 2's dedupe is per screen life, not per load: seed it
        // here so a controller later observing this same already-recorded
        // game never overwrites its true finishedAt with a later one.
        _lastGameWrittenId = lastGame.gameId;
      }
      if (hasTable ||
          hasCodes ||
          seatRecord != null ||
          lastGame != null ||
          hasStoredName) {
        setState(() {
          if (hasCodes) {
            _recentCodes = List<String>.from(loaded.recentCodes);
          }
          if (storedName != null && storedName.isNotEmpty) {
            _nameController.text = storedName;
          }
          if (hasTable) {
            final String name = loaded.lastName!;
            _nameController.text = name;
          }
          if (seatRecord != null) {
            _setSeat(seatRecord, loaded.seatSavedAt);
          }
          if (lastGame != null) {
            _lastGame = lastGame;
          }
        });
      }
    } finally {
      _linkHoldTimer?.cancel();
      _linkHoldTimer = null;
      _sessionMemoryLoaded = true;
      if (mounted) {
        final bool linkDecided = _drainPendingLink();
        if (!linkDecided && memory != null) {
          if (_initialLinkSettled) {
            _maybeAutoResume(memory.seatRecord, memory.seatSavedAt);
          } else {
            // D3b: the reader has not answered yet. Wait for it, bounded.
            _autoResumeWaiting = memory;
            _autoResumeTimer = Timer(
              const Duration(milliseconds: 500),
              _finishAutoResumeWait,
            );
          }
        }
      }
    }
  }

  /// C-701 (X226): the name starts empty; no default name is ever filled in
  /// or sent.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _armEnterMotion();
  }

  /// Wires [_enter] to [LudoBrand.motionLong] once, and jumps to completed
  /// immediately when [MediaQuery.disableAnimationsOf] is true.
  ///
  /// Falls back to [kMotionLong] when a harness mounts [HomeScreen] without
  /// [buildAppTheme] (no [LudoBrand] extension).
  void _armEnterMotion() {
    if (_enterMotionArmed) {
      return;
    }
    _enterMotionArmed = true;
    final LudoBrand? brand = Theme.of(context).extension<LudoBrand>();
    _enter.duration = brand?.motionLong ?? kMotionLong;
    if (MediaQuery.disableAnimationsOf(context)) {
      _enter.value = 1.0;
    } else {
      _enter.forward();
    }
  }

  @override
  void dispose() {
    _screenDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _adService.privacyChoicesNeeded.removeListener(_onPrivacyChoicesChanged);
    _linkSubscription?.cancel();
    _linkHoldTimer?.cancel();
    _autoResumeTimer?.cancel();
    _autoResumeTimer = null;
    _autoResumeWaiting = null;
    _codeController.removeListener(_clearErrorOnEdit);
    _account.removeListener(_onAccountChanged);
    final Route<Object?>? sheet = _joinSheetRoute;
    if (_joinSheetUp && sheet != null) {
      // Released in [_onFriendsTapped] once the sheet's future completes.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final NavigatorState? navigator = sheet.navigator;
        if (sheet.isActive && navigator != null) {
          navigator.removeRoute(sheet);
        }
      });
    } else {
      _releaseCodeEntry();
    }
    currentAppNotice.removeListener(_onNoticeChanged);
    _nameController.dispose();
    _floorShakeRejoin.dispose();
    _floorShakeRandom.dispose();
    _floorShakeFriends.dispose();
    _floorShakeComputer.dispose();
    _floorBannerPulse.dispose();
    _googleShake.dispose();
    _enter.dispose();
    _pendingLinkUri = null;
    final RoomController? owned = _ownedController;
    _ownedController = null;
    // H1/H2: this screen's own life is the other end of the "as long as
    // HomeScreen owns a controller" window; stop watching before it goes.
    owned?.removeListener(_onOwnedControllerChanged);
    super.dispose();
  }

  void _watchOwnedController(RoomController controller) {
    _ownedController = controller;
    _lastRecordedSeatWritten = null;
    _lastSeatWriteAt = null;
    _seatClearedForOwned = false;
    _seatClearedByFinish = false;
    _ownedFinishSeen = false;
    _gamesFinishedInRoute = 0;
    controller.addListener(_onOwnedControllerChanged);
  }

  /// H1: writes the seat this controller currently holds the moment it is
  /// worth resuming -- connected, a room snapshot, that room not finished,
  /// a seat and a seat token both present -- at most once per distinct
  /// record for as long as this controller is the one owned, plus (C-451 D6)
  /// one rewrite of the same record with a new saved time whenever a
  /// notification arrives and [kSeatRecordRefresh] has passed since this
  /// state last wrote it, so the record's age measures time since the seat
  /// was last held while connected. No timer: the rewrite rides controller
  /// notifications. Covers create,
  /// join and H4's resume alike, since all three route through
  /// [_watchOwnedController].
  ///
  /// H2(a)/(c): clears that same record, and hides the H3 button in the
  /// same frame, the moment the owned controller's room is observed
  /// finished or the controller is observed failed with a seat or room
  /// that is gone for good. H2(b), the "the player left" clear, runs from
  /// [_retireOwnedController] instead, since walking off the route is not
  /// something a notification on the controller ever announces on its own.
  void _onOwnedControllerChanged() {
    final RoomController? controller = _ownedController;
    if (controller == null) {
      return;
    }
    _maybeRecordLastGame(controller);
    _noteFinishForAds(controller);
    final RoomSnapshot? room = controller.room;
    if (controller.phase == RoomPhase.connected &&
        !controller.seatTakenOver &&
        !controller.updateRequired &&
        room != null &&
        room.state != RoomState.finished) {
      final int? seat = controller.seat;
      final String? seatToken = controller.seatToken;
      if (seat != null && seatToken != null) {
        final SeatRecord record = SeatRecord(
          code: room.code,
          seat: seat,
          seatToken: seatToken,
          linkId: room.linkId,
        );
        final DateTime now = (widget.clock ?? DateTime.now)();
        final DateTime? lastWriteAt = _lastSeatWriteAt;
        // C-669 R3: the first sight of a live, non-finished room after a
        // finish clear is written at once, not after kSeatRecordRefresh: a
        // phone killed in that minute must still find the seat.
        final bool afterFinishClear = _seatClearedByFinish;
        if (afterFinishClear ||
            record != _lastRecordedSeatWritten ||
            lastWriteAt == null ||
            now.difference(lastWriteAt) >= kSeatRecordRefresh) {
          _lastRecordedSeatWritten = record;
          _lastSeatWriteAt = now;
          if (afterFinishClear) {
            _seatClearedForOwned = false;
            _seatClearedByFinish = false;
          }
          unawaited(SessionMemory.recordSeat(record, clock: widget.clock));
          // C-669 R1: the Rejoin control and the by-code paths read this.
          if (mounted) {
            setState(() {
              _setSeat(record, now);
            });
          }
        }
      }
    }
    final bool finished = room != null && room.state == RoomState.finished;
    if ((finished || _seatIsGone(controller)) && !_seatClearedForOwned) {
      _seatClearedForOwned = true;
      _seatClearedByFinish = finished;
      unawaited(SessionMemory.clearSeat());
      if (mounted) {
        setState(() {
          _setSeat(null, null);
        });
      }
    }
  }

  /// C-669 R1: the one place [_seatRecord] changes, so its saved time and the
  /// generation move with it. Called inside setState where the screen is
  /// mounted.
  void _setSeat(SeatRecord? record, DateTime? savedAt) {
    _seatRecord = record;
    _seatSavedAt = record == null ? null : savedAt;
    _seatGeneration++;
  }

  /// C-669 r2 D2: whether the held record is at least [kSeatRecordMaxAge] old
  /// by the injected clock, the rule [SessionMemory.load] applies at startup.
  bool _seatIsStale() {
    final DateTime? savedAt = _seatSavedAt;
    return _seatRecord != null &&
        savedAt != null &&
        (widget.clock ?? DateTime.now)().difference(savedAt) >=
            kSeatRecordMaxAge;
  }

  /// C-669 r2 D2: the held record, or null once it is past the trust age, in
  /// which case it is dropped from memory and, if storage still holds that
  /// very record, from storage too. The Rejoin render and every by-code path
  /// read the record through here. Does not call setState: the build reads it,
  /// and the other callers rebuild on their own.
  SeatRecord? _trustedSeat() {
    final SeatRecord? record = _seatRecord;
    if (record == null || !_seatIsStale()) {
      return record;
    }
    _setSeat(null, null);
    unawaited(SessionMemory.clearSeatIf(record));
    return null;
  }

  /// C-669 R4: the seat [controller] holds right now, in the shape H1 writes.
  SeatRecord? _recordOf(RoomController controller) {
    final String? code = controller.room?.code;
    final int? seat = controller.seat;
    final String? seatToken = controller.seatToken;
    if (code == null || seat == null || seatToken == null) {
      return null;
    }
    return SeatRecord(
      code: code,
      seat: seat,
      seatToken: seatToken,
      linkId: controller.room?.linkId ?? '',
    );
  }

  /// C-547 D4: a seat another phone took over is gone for this phone too;
  /// keeping the record would let a relaunch resume and take it back.
  /// Section 27 rule 6: a refused build says nothing about the seat. The
  /// record stays, so the same seat resumes after the update.
  bool _seatIsGone(RoomController controller) {
    return !controller.updateRequired &&
        (controller.seatTakenOver ||
            controller.wasKicked ||
            controller.lobbyTimedOut ||
            (controller.phase == RoomPhase.failed &&
                (controller.errorCode == 'BAD_SEAT_TOKEN' ||
                    controller.errorCode == 'NO_SUCH_ROOM')));
  }

  /// C-322 rule 2: the finished snapshot F is [controller]'s own room when
  /// it is FINISHED, otherwise [RoomController.lastFinished] when the room
  /// has already moved on to a rematch LOBBY. The moment F carries a
  /// gameId, a non-empty verifyUrl on the http(s) scheme, and that gameId
  /// is not the one this screen already wrote, the verify link is kept so
  /// home can show it after the route pops -- without a reload, since the
  /// screen's own copy is set in the same [setState]. Only the four
  /// [LastGame] fields are kept; nothing else about the game (names,
  /// stats) is persisted here.
  void _maybeRecordLastGame(RoomController controller) {
    final RoomSnapshot? room = controller.room;
    RoomSnapshot? finished;
    if (room != null && room.state == RoomState.finished) {
      finished = room;
    } else if (room != null &&
        room.state == RoomState.lobby &&
        room.rematch != null) {
      finished = controller.lastFinished;
    }
    if (finished == null) {
      return;
    }
    final String? gameId = finished.gameId;
    final String? verifyUrl = finished.verifyUrl;
    if (gameId == null || verifyUrl == null || verifyUrl.isEmpty) {
      return;
    }
    if (gameId == _lastGameWrittenId) {
      return;
    }
    final Uri? uri = Uri.tryParse(verifyUrl);
    if (uri == null || (!uri.isScheme('https') && !uri.isScheme('http'))) {
      return;
    }
    _lastGameWrittenId = gameId;
    final LastGame game = LastGame(
      gameId: gameId,
      verifyUrl: verifyUrl,
      finishedAt: (widget.clock ?? DateTime.now)(),
      won: finished.winner == controller.seat,
    );
    unawaited(SessionMemory.recordLastGame(game));
    if (mounted) {
      setState(() {
        _lastGame = game;
      });
    }
  }

  /// C-322 rule 4: home-last-game shows a held [LastGame] only while it is
  /// no older than [kVerifyRetention] by [widget.clock]'s "now". The record
  /// itself is left in storage past the window; only the home entry hides.
  bool get _showLastGame {
    final LastGame? game = _lastGame;
    if (game == null) {
      return false;
    }
    final DateTime now = (widget.clock ?? DateTime.now)();
    final DateTime expiry = game.finishedAt.add(kVerifyRetention);
    return !expiry.isBefore(now);
  }

  /// C-322 rule 5: opens the remembered game's verify link the same way the
  /// end card's own verify button does -- the real `url_launcher` plugin,
  /// no wrapper -- so this entry is observable on the same method channel.
  /// Never sends a frame and never opens a room: this is a meta action on a
  /// game that is already over.
  Future<void> _openLastGameVerifyUrl() async {
    final LastGame? game = _lastGame;
    if (game == null) {
      return;
    }
    final Uri? parsed = Uri.tryParse(game.verifyUrl);
    if (parsed == null ||
        (!parsed.isScheme('https') && !parsed.isScheme('http'))) {
      _showLastGameVerifyOpenFailed();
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
      _showLastGameVerifyOpenFailed();
    }
  }

  void _showLastGameVerifyOpenFailed() {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).gameVerifyOpenFailed),
      ),
    );
  }

  /// C11: the app returning to the foreground is the other trigger, besides
  /// a drop, that should retry a dead connection without the player having
  /// to find the reconnect button themselves. This screen stays mounted
  /// underneath the pushed lobby or game route for the whole life of a room
  /// (see [_watchOwnedController], [_retireOwnedController]), which is why
  /// the hook lives here rather than on either of those screens. A no-op on
  /// every other lifecycle state, and a no-op on [RoomController.onAppResumed]
  /// itself when there is nothing to resume.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshFloor();
      _refreshNotice();
      _syncLevel(refresh: true);
      _ownedController?.onAppResumed();
      // C-669 r2 D2: a phone back after more than the trust age shows no
      // Rejoin for a seat the server has long since played on.
      if (mounted && _seatIsStale()) {
        setState(_trustedSeat);
      }
    }
  }

  /// Section 40 rule 1: below the floor, this app cannot play on the server.
  /// The server's refusal at the socket (section 27) is the authority; this
  /// is the same test, made early.
  bool get _belowFloor =>
      isBelowAppFloor(build: widget.appBuildReader(), floor: _floor);

  /// Asks for the floor once. A request in flight, a screen that is gone and
  /// an answer that gives no floor all change nothing.
  Future<void> _refreshFloor() async {
    if (_screenDisposed || _floorInFlight) {
      return;
    }
    _floorInFlight = true;
    AppFloorInfo? answer;
    try {
      answer = await _fetchFloorInfo();
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'reading the update floor');
    } finally {
      _floorInFlight = false;
    }
    if (_screenDisposed || !mounted || answer == null) {
      return;
    }
    final AppFloorInfo info = answer;
    if (info.floor != _floor || info.latest != _latest) {
      setState(() {
        _floor = info.floor;
        _latest = info.latest;
      });
    }
    await _loadSoftDismissedIfNeeded();
  }

  Future<AppFloorInfo?> _fetchFloorInfo() async {
    final AppFloorInfoFetcher? info = widget.appFloorInfoFetcher;
    if (info != null) {
      return info();
    }
    if (identical(widget.appFloorFetcher, defaultAppFloorFetcher)) {
      return defaultAppFloorInfoFetcher();
    }
    final int? floor = await widget.appFloorFetcher();
    return floor == null ? null : AppFloorInfo(floor: floor);
  }

  AppFloorInfo? get _floorInfo =>
      _floor == null ? null : AppFloorInfo(floor: _floor!, latest: _latest);

  /// Reads the stored dismissal once, and only when a notice could show, so
  /// a screen with nothing newer never touches the device's storage.
  Future<void> _loadSoftDismissedIfNeeded() async {
    if (_softDismissedLoaded || _softDismissedLoading) {
      return;
    }
    if (!isSoftUpdateDue(
      build: widget.appBuildReader(),
      info: _floorInfo,
      dismissedLatest: null,
    )) {
      return;
    }
    _softDismissedLoading = true;
    int? dismissed;
    try {
      dismissed = await widget.softUpdateDismissals.read();
    } catch (_) {
      dismissed = null;
    } finally {
      _softDismissedLoading = false;
    }
    if (_screenDisposed || !mounted) {
      return;
    }
    setState(() {
      _softDismissed = dismissed;
      _softDismissedLoaded = true;
    });
  }

  /// Section 40 rule 9: the soft notice is on screen.
  bool get _softUpdateDue =>
      _softDismissedLoaded &&
      isSoftUpdateDue(
        build: widget.appBuildReader(),
        info: _floorInfo,
        dismissedLatest: _softDismissed,
      );

  void _dismissSoftUpdate() {
    final int? latest = _latest;
    if (latest == null) {
      return;
    }
    setState(() => _softDismissed = latest);
    unawaited(widget.softUpdateDismissals.write(latest));
  }

  /// Order 782: whether the server is in maintenance and this app can still
  /// say so. Below the floor the update banner is the one that speaks, and
  /// the floor gate already refuses what maintenance would.
  bool get _maintenanceOn => currentAppNotice.value.maintenance && !_belowFloor;

  /// Order 782: the server's matching and computer switches. A switch that is
  /// off takes its play button away, unless the floor or maintenance already
  /// shows every play button dimmed with the reason above them.
  bool get _matchingOn => currentAppNotice.value.matching;
  bool get _computerOn => currentAppNotice.value.computer;
  bool _offeredBySwitch(bool on) => on || _belowFloor || _maintenanceOn;

  void _onNoticeChanged() {
    if (_screenDisposed || !mounted) {
      return;
    }
    _readAnnouncementMemoryIfNeeded();
    // Section 55: the ad service starts (consent first) only once the server
    // says ads are on. Off, nothing of the SDK is asked for.
    if (currentAppNotice.value.ads != null) {
      unawaited(_adService.prepare());
    }
    setState(() {});
  }

  /// The ad service this screen subscribed to, so dispose removes the same
  /// listener even if a test swaps [adService] meanwhile.
  late final AdService _adService;

  void _onPrivacyChoicesChanged() {
    if (_screenDisposed || !mounted) {
      return;
    }
    setState(() {});
  }

  /// Section 55: the consent choices, offered only where Google's consent
  /// form says the player must be able to change them.
  Widget _privacyChoicesButton(AppLocalizations loc) {
    return HomeGoldFrame(
      radius: kHomeRadiusPill,
      tone: HomeTone.glass,
      child: IconButton(
        key: const Key('home-privacy-choices'),
        onPressed: () => unawaited(_adService.showPrivacyChoices()),
        style: homeGoldIconStyle(),
        tooltip: loc.homePrivacyChoices,
        icon: const Icon(Icons.privacy_tip_outlined),
      ),
    );
  }

  /// The closed-announcement memory is read once, the first time an
  /// announcement is present, so a home with none never touches storage.
  void _readAnnouncementMemoryIfNeeded() {
    if (_announcementMemoryRequested ||
        currentAppNotice.value.announcement == null) {
      return;
    }
    _announcementMemoryRequested = true;
    unawaited(_restoreDismissedAnnouncement());
  }

  /// Section 48.3: asks for the notice once and keeps a readable answer in
  /// [currentAppNotice]. A request in flight, a screen that is gone and an
  /// answer that gives nothing all change nothing. It is never awaited by the
  /// build: home paints with what [currentAppNotice] holds.
  Future<void> _refreshNotice() async {
    if (_screenDisposed || _noticeInFlight) {
      return;
    }
    _noticeInFlight = true;
    AppNotice? answer;
    try {
      answer = await widget.appNoticeFetcher();
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'reading the app notice');
    } finally {
      _noticeInFlight = false;
    }
    if (_screenDisposed || !mounted || answer == null) {
      return;
    }
    currentAppNotice.value = answer;
  }

  /// The key a closed announcement is remembered under.
  static const String _dismissedAnnouncementKey = 'dismissed_announcement';

  Future<void> _restoreDismissedAnnouncement() async {
    String? stored;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      stored = prefs.getString(_dismissedAnnouncementKey);
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'reading the closed announcement');
    }
    if (_screenDisposed || !mounted) {
      return;
    }
    setState(() {
      _dismissedAnnouncement ??= stored;
      _announcementMemoryLoaded = true;
    });
  }

  /// One tap on the announcement's close: it goes at once and stays away for
  /// as long as the server sends the same two texts.
  Future<void> _dismissAnnouncement(AppNoticeAnnouncement announcement) async {
    final String value = '${announcement.en}\n${announcement.ar}';
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() => _dismissedAnnouncement = value);
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString(_dismissedAnnouncementKey, value);
    } catch (error, stackTrace) {
      _reportLinkError(error, stackTrace, 'storing the closed announcement');
    }
  }

  Future<void> _openUpdateStore() async {
    if (_updateOpening) {
      return;
    }
    _updateOpening = true;
    try {
      await openUpdateStore(widget.updateLauncher);
    } finally {
      _updateOpening = false;
    }
  }

  /// [leave] then [RoomController.dispose], unless [dispose] already retired
  /// this instance while the pushed route was still up.
  ///
  /// H2(b): once [leave] completes, the seat record is cleared and the H3
  /// button hidden, whether or not a record was ever written for this
  /// controller. C-669 R4: only when the server heard the leave, or the room
  /// is finished, or the seat is gone for good ([_seatIsGone], or [result]
  /// says the route left because the seat was removed or the room reaped).
  /// A leave that never reached the server (no live connection, timed out,
  /// refused for a reason that is not a gone seat) leaves the seat held there
  /// as a dropped one, so the record, and the Rejoin control with it, stay;
  /// the trust age expires them.
  ///
  /// C-669 r2 D1: the record is hidden in memory from the first line, so the
  /// Rejoin control never shows for the seat being left while [leave] waits
  /// for its answer. It comes back only if the leave was not delivered and
  /// nothing wrote or cleared the record meanwhile; storage is cleared only
  /// if it still holds the record being left. A newer controller's record
  /// is never touched.
  Future<void> _retireOwnedController(
    RoomController controller, {
    Object? result,
  }) async {
    if (!identical(_ownedController, controller)) {
      return;
    }
    final int finished = _gamesFinishedInRoute;
    _gamesFinishedInRoute = 0;
    try {
      await _retireOwned(controller, result: result);
    } finally {
      unawaited(_maybeShowAd(result, finished));
    }
  }

  /// Section 55: the player's own seat saw a game end, once per game (a
  /// rematch that starts again arms the next one).
  bool _ownedFinishSeen = false;

  /// Games the owned controller's seat played to the end in this route.
  int _gamesFinishedInRoute = 0;

  /// Every write of the ad counts, in order, so two never interleave.
  Future<void> _adCounts = Future<void>.value();

  void _noteFinishForAds(RoomController controller) {
    final RoomState? state = controller.room?.state;
    if (state == RoomState.playing) {
      _ownedFinishSeen = false;
      return;
    }
    if (state != RoomState.finished ||
        _ownedFinishSeen ||
        controller.seat == null) {
      return;
    }
    _ownedFinishSeen = true;
    _gamesFinishedInRoute += 1;
    _adCounts = _adCounts.then(
      (_) async => AdPacer.store(afterFinishedGame(await AdPacer.load())),
    );
    if (currentAppNotice.value.ads != null) {
      // Loaded while the end card is up, so leaving never waits for it.
      _adService.preloadInterstitial();
    }
  }

  /// Section 55.5: one full-screen ad, at most, once the player has left a
  /// room in which at least one game was played to the end. Only on a plain
  /// walk home or a closed room: never when the player was removed, when the
  /// game vanished, or when the route left to start or join another room. By
  /// now the room's socket and its voice are closed and no turn runs; a new
  /// room or sheet opened meanwhile also stops it.
  Future<void> _maybeShowAd(Object? result, int finished) async {
    final AdLimits? limits = currentAppNotice.value.ads;
    if (finished == 0 || limits == null || !_adService.ready) {
      return;
    }
    if (result != null &&
        result != GameScreenResult.roomClosedHost &&
        result != GameScreenResult.roomClosedGuest) {
      return;
    }
    await _adCounts;
    final DateTime now = (widget.clock ?? DateTime.now)();
    if (!adDue(limits, await AdPacer.load(), now)) {
      return;
    }
    if (_screenDisposed || !mounted || _ownedController != null) {
      return;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    if (await _adService.showInterstitial()) {
      _adCounts = _adCounts.then(
        (_) async => AdPacer.store(afterAdShown(await AdPacer.load(), now)),
      );
    }
  }

  Future<void> _retireOwned(
    RoomController controller, {
    Object? result,
  }) async {
    controller.removeListener(_onOwnedControllerChanged);
    _ownedController = null;
    // Read before leave(), which moves the phase on to closed.
    final bool seatEnded =
        controller.room?.state == RoomState.finished ||
        _seatIsGone(controller) ||
        result == GameScreenResult.removed ||
        result == GameScreenResult.gameGone;
    final SeatRecord? held = _seatRecord;
    final DateTime? heldSavedAt = _seatSavedAt;
    final SeatRecord? leaving = held ?? _recordOf(controller);
    if (held != null) {
      if (!_screenDisposed && mounted) {
        setState(() {
          _setSeat(null, null);
        });
      } else {
        _setSeat(null, null);
      }
    }
    final int generation = _seatGeneration;
    final bool delivered = await controller.leave();
    // Section 27 rule 6: a build the server refused walks home with its seat
    // record intact, so the same seat resumes once the app is updated.
    final bool refusedBuild = controller.updateRequired;
    controller.dispose();
    // A write or a clear since the hide came from a newer controller or a
    // refused resume: the record is theirs, not this walk-off's.
    final bool untouched = generation == _seatGeneration;
    if (!untouched) {
      return;
    }
    if (refusedBuild || (!delivered && !seatEnded)) {
      if (held != null && !_screenDisposed && mounted) {
        setState(() {
          _setSeat(held, heldSavedAt);
        });
      }
      return;
    }
    if (leaving != null) {
      unawaited(SessionMemory.clearSeatIf(leaving));
    }
  }

  bool get _hasNotice =>
      _accountNotice != null ||
      _removedNotice ||
      _gameGoneNotice ||
      _roomClosedNotice != null ||
      _knockNotice != null ||
      _linkInvalidNotice ||
      _lineErrorCode != null ||
      _codeBan != null;

  bool get _hasPlainNotice =>
      _accountNotice != null ||
      _removedNotice ||
      _gameGoneNotice ||
      _roomClosedNotice != null ||
      _knockNotice != null ||
      _linkInvalidNotice ||
      _lineErrorCode != null;

  /// D2 of C-449: the player closes the notice by hand. Every other event
  /// that hides it (create, join, rejoin) is handled where it starts.
  void _dismissNotice() {
    setState(_clearNotices);
  }

  /// Every home notice off. Called inside setState.
  void _clearNotices() {
    _accountNotice = null;
    _removedNotice = false;
    _gameGoneNotice = false;
    _roomClosedNotice = null;
    _knockNotice = null;
    _linkInvalidNotice = false;
    _lineErrorCode = null;
    _codeBan = null;
  }

  /// C-701: the line the home notice carries when the waiting line or a
  /// computer game ended without a seat, by the class of the failure.
  String _lineErrorText(AppLocalizations loc, String code) {
    return switch (code) {
      'RATE_LIMITED' => loc.lobbyErrorRateLimited,
      'ALREADY_IN_ROOM' => loc.homeAlreadyInGame,
      'transport' || 'closed' || 'timeout' => loc.lobbyErrorTransport,
      'MAINTENANCE' => loc.errorMaintenance,
      'MATCHING_UNAVAILABLE' => loc.errorMatchingUnavailable,
      'COMPUTER_UNAVAILABLE' => loc.errorComputerUnavailable,
      _ => loc.lobbyErrorGeneric,
    };
  }

  /// Shows the home notice a pushed route's [result] asks for, and no other.
  /// A null or `newTable` result leaves whatever notice is up alone. C-529
  /// D3 adds the room-closed lines, and [GameScreenResult.gameGone] now also
  /// arrives from a create or join route whose game was reaped.
  void _showNoticeFor(Object? result) {
    if (!mounted) {
      return;
    }
    // Every return from a room comes through here: a finished game may have
    // moved the level on the name chip.
    _syncLevel(refresh: true);
    switch (result) {
      case GameScreenResult.removed:
        setState(() {
          _clearNotices();
          _removedNotice = true;
          _gameGoneNotice = false;
          _roomClosedNotice = null;
          _knockNotice = null;
        });
      case GameScreenResult.gameGone:
        setState(() {
          _clearNotices();
          _removedNotice = false;
          _gameGoneNotice = true;
          _roomClosedNotice = null;
          _knockNotice = null;
        });
      case GameScreenResult.roomClosedHost:
      case GameScreenResult.roomClosedGuest:
        setState(() {
          _clearNotices();
          _roomClosedNotice = result as GameScreenResult;
        });
      default:
        break;
    }
  }

  /// C-682: read once from a join route that has just returned, before the
  /// controller is retired: how this phone's knock ended, or that the host
  /// removed it. The rejected and timed-out outcomes say the same thing, so a
  /// stranger learns nothing; a withdrawn knock was this player's own Cancel
  /// and says nothing. Sets nothing when neither happened.
  ///
  /// Returns true when the outcome was a typed code refused with a ban and
  /// [toSheet] is set: the ban then goes to the join sheet's notice, not to
  /// home's, and home's notices are left as they are.
  bool _noteKnockOutcome(RoomController controller, {bool toSheet = false}) {
    if (!mounted) {
      return false;
    }
    _noteAlreadyIn(controller);
    if (toSheet &&
        !controller.wasKicked &&
        controller.errorCode == 'CODE_BANNED') {
      final CodeBan? sheetBan = controller.ban;
      if (sheetBan != null) {
        _sheetCodeBan.value = sheetBan;
        return true;
      }
    }
    final _KnockNotice? notice = controller.wasKicked
        ? _KnockNotice.kicked
        : switch (controller.knockState.phase) {
            KnockPhase.rejected ||
            KnockPhase.timedOut => _KnockNotice.notJoined,
            KnockPhase.full => _KnockNotice.full,
            KnockPhase.switchedOff => _KnockNotice.switchedOff,
            _ => null,
          };
    // Section 32 item 12: the ban rides on the frame that fired it, or on a
    // CODE_BANNED answer to a typed code. Shown whatever else is shown.
    final CodeBan? ban =
        controller.wasKicked ||
            controller.knockState.phase == KnockPhase.rejected ||
            controller.errorCode == 'CODE_BANNED'
        ? controller.ban
        : null;
    if (notice == null && ban == null) {
      return false;
    }
    setState(() {
      _clearNotices();
      _knockNotice = notice;
      _codeBan = ban;
    });
    return false;
  }

  /// Section 43 item 5: remembers the room an ALREADY_IN_ROOM refusal named.
  void _noteAlreadyIn(RoomController controller) {
    if (controller.errorCode == 'ALREADY_IN_ROOM') {
      _alreadyInCode = controller.alreadyInRoomCode ?? '';
    }
  }

  /// Section 43 item 5: the stored seat names the room the server says this
  /// install is still in, so it is resumed at once with its token. Without
  /// such a record the home line says so and nothing else happens.
  Future<void> _followAlreadyIn() async {
    final String code = _alreadyInCode ?? '';
    _alreadyInCode = null;
    final SeatRecord? record = _trustedSeat();
    if (record != null && code.isNotEmpty && record.code == code) {
      await _rejoinRoom(record);
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _clearNotices();
      _lineErrorCode = 'ALREADY_IN_ROOM';
    });
  }

  /// C-529 D4: a join that came back refused NO_SUCH_ROOM or ROOM_STARTED
  /// leaves a code that can never work. Clearing it means the join sheet
  /// opens on an empty field next time, and drops any link-filled state. A1.2: only when the field
  /// still holds [joinedCode]; a code typed or filled by a link while the
  /// route was up stays, with its link state.
  void _clearDeadJoinCode(RoomController controller, String joinedCode) {
    if (!mounted ||
        controller.phase != RoomPhase.failed ||
        !(controller.errorCode == 'NO_SUCH_ROOM' ||
            controller.errorCode == 'ROOM_STARTED') ||
        normalizeRoomCode(_codeController.text) != joinedCode) {
      return;
    }
    _linkFilledCode = null;
    _codeController.clear();
  }

  /// Whether the code in the field is the one a room link filled in and the
  /// player has not touched since (C-529 D4).
  bool get _codeIsFromLink =>
      _linkFilledCode != null &&
      normalizeRoomCode(_codeController.text) == _linkFilledCode;

  /// Random game: one tap into the waiting line. With no name the name
  /// dialog opens first and the line follows once a name is saved.
  Future<void> _onRandomTapped() async {
    if (_belowFloor || _maintenanceOn || !_matchingOn) {
      return;
    }
    if (_typedName.isEmpty) {
      await _askForName(then: _onRandomTapped);
      return;
    }
    await _findGame();
  }

  /// Play the computer: opens the 2 or 4 player choice; a pick starts the
  /// game. With no name the name dialog opens first.
  Future<void> _onComputerTapped() async {
    if (_belowFloor || _maintenanceOn || !_computerOn) {
      return;
    }
    if (_typedName.isEmpty) {
      await _askForName(then: _onComputerTapped);
      return;
    }
    await _runQueue(computerOnly: true);
  }

  /// Play with friends. With a name, opens the friends sheet: the create
  /// tile goes on to the create sheet (who can join), whose tile creates the
  /// room at once; the code tile leads to the typed-code join. With no name
  /// the name dialog opens first and the sheet follows once a name is saved.
  Future<void> _onFriendsTapped() async {
    if (_belowFloor) {
      return;
    }
    if (_typedName.isEmpty) {
      await _askForName(then: _onFriendsTapped);
      return;
    }
    _sheetCodeBan.value = null;
    _joinSheetUp = true;
    final JoinChoice? choice;
    try {
      choice = await showJoinSheet(
        context,
        codeController: _codeController,
        errorText: _codeError,
        codeBan: _sheetCodeBan,
        checkCode: _checkCode,
        onJoinCode: _joinFromSheet,
        onDismissBan: () => _sheetCodeBan.value = null,
        onRoute: (Route<Object?> route) => _joinSheetRoute = route,
        onCreateRefused: _floorBannerPulse.fire,
      );
    } finally {
      _joinSheetUp = false;
      _joinSheetRoute = null;
      if (_screenDisposed) {
        _releaseCodeEntry();
      }
    }
    if (!mounted) {
      return;
    }
    _sheetCodeBan.value = null;
    switch (choice) {
      case JoinChoice.create:
        final bool? open = await showCreateRoomSheet(context);
        if (!mounted || open == null) {
          return;
        }
        await _createRoom(open: open);
      case JoinChoice.code:
      case null:
        // The typed-code join already ran from the sheet.
        break;
    }
  }

  /// The code entry's controller and notifiers, which the join sheet reads.
  void _releaseCodeEntry() {
    _codeController.dispose();
    _codeError.dispose();
    _sheetCodeBan.dispose();
  }

  /// The join sheet's Join on a code [_checkCode] accepted. The join runs
  /// with the sheet still up under the room's route; the returned future
  /// completes as soon as that route has come back, true when the server
  /// refused the code with a ban that the sheet now shows (the sheet stays),
  /// false when the sheet should close. The rest of the join (retiring the
  /// controller, a new table) goes on after it. An accepted join has taken
  /// the sheet away before then ([_dropJoinSheetUnder]).
  Future<bool> _joinFromSheet() {
    final Completer<bool> returned = Completer<bool>();
    void answer(bool stay) {
      if (!returned.isCompleted) {
        returned.complete(stay);
      }
    }

    _sheetCodeBan.value = null;
    unawaited(
      _joinRoom(
        fromLink: _codeIsFromLink,
        onRouteReturned: answer,
      ).whenComplete(() => answer(false)),
    );
    return returned.future;
  }

  /// C-714: takes the join sheet out from under [roomRoute] once the join it
  /// started is accepted (the controller holds a room on a live connection)
  /// and [roomRoute] has finished coming in, so it covers the sheet. Removed
  /// with no motion, since nobody can see it; coming back from the room then
  /// shows home at once. Until both hold, the sheet stays: a ban comes back
  /// to it, and any other refusal closes it with its usual motion once the
  /// route has returned. Does nothing when the sheet is not up.
  void _dropJoinSheetUnder(
    ModalRoute<Object?> roomRoute,
    RoomController controller,
  ) {
    final Route<Object?>? sheet = _joinSheetRoute;
    final Animation<double>? coming = roomRoute.animation;
    if (!_joinSheetUp || sheet == null || coming == null) {
      return;
    }
    bool watching = true;
    late final VoidCallback check;
    void onStatus(AnimationStatus status) => check();
    void stop() {
      if (!watching) {
        return;
      }
      watching = false;
      coming.removeStatusListener(onStatus);
      controller.removeListener(check);
    }

    check = () {
      if (!watching) {
        return;
      }
      if (!mounted ||
          !roomRoute.isActive ||
          !sheet.isActive ||
          !identical(_joinSheetRoute, sheet)) {
        stop();
        return;
      }
      // Finished coming in and not yet leaving: the opaque room route, or
      // a screen it pushed, is drawn over the sheet.
      final bool covered = coming.status == AnimationStatus.completed;
      final bool accepted =
          controller.phase == RoomPhase.connected && controller.room != null;
      if (!covered || !accepted) {
        return;
      }
      stop();
      sheet.navigator?.removeRoute(sheet, JoinChoice.code);
    };
    coming.addStatusListener(onStatus);
    controller.addListener(check);
    unawaited(roomRoute.popped.whenComplete(stop));
    check();
  }

  /// The join sheet's Join: false, with the invalid-code line, for a code that
  /// cannot be sent; true when the typed-code join may go.
  bool _checkCode() {
    if (isValidRoomCode(normalizeRoomCode(_codeController.text))) {
      _codeError.value = null;
      return true;
    }
    _codeError.value = AppLocalizations.of(context).homeRoomCodeInvalid;
    return false;
  }

  /// [open] is section 33 item 1's flag: true lets the server seat strangers
  /// from the waiting line. Every other step is the create flow as it was.
  Future<void> _createRoom({required bool open}) async {
    if (_belowFloor) {
      return;
    }
    final String name = _typedName;
    if (name.isEmpty) {
      await _askForName(then: () => _createRoom(open: open));
      return;
    }
    if (_hasNotice) {
      setState(_clearNotices);
    }
    // C-666 D1: every table seats four; the host starts once a friend sits.
    const int players = 4;
    // C-523 D1: every room is created with the fixed rules.
    const RoomToggles toggles = RoomToggles();
    final RoomController controller = widget.controllerFactory();
    _watchOwnedController(controller);
    // LobbyScreen/RoomRoute must not take a store dependency. Listen here
    // while create is in flight: connected + a room snapshot is a
    // successful create, and that is when last name/seats are recorded.
    bool recordedCreate = false;
    void persistSuccessfulCreate() {
      if (recordedCreate) {
        return;
      }
      if (controller.phase != RoomPhase.connected || controller.room == null) {
        return;
      }
      recordedCreate = true;
      unawaited(
        SessionMemory.recordSuccessfulCreate(name: name, seats: players),
      );
    }

    controller.addListener(persistSuccessfulCreate);
    persistSuccessfulCreate();
    final Object? result;
    try {
      result = await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => RoomRoute(
            controller: controller,
            action: LobbyAction.create,
            playerName: name,
            players: players,
            toggles: toggles,
            open: open,
          ),
        ),
      );
    } finally {
      controller.removeListener(persistSuccessfulCreate);
    }
    // C-316 rule 3: a removed player must see home-removed-notice as soon
    // as the route returns, not after the controller has retired. Set the
    // notice here, before the retire below, which can sit for up to the
    // 10 second request timeout on a dead socket.
    _showNoticeFor(result);
    _noteAlreadyIn(controller);
    // Rule 2 of order 080: LobbyScreen never disposes a controller it did
    // not create. This screen created it, so this screen retires it once
    // the player has walked away from the pushed route.
    //
    // leave() must run and complete before dispose(): dispose() tears the
    // connection down without telling the server, and the server treats a
    // dropped socket as a reconnect candidate rather than a released seat.
    // On a socket that already died, this can sit for up to the 10 second
    // request timeout before leave()'s own catch swallows it; that wait is
    // bounded and deliberate and is not visible to the player, since the
    // route has already popped by the time we get here.
    await _retireOwnedController(controller, result: result);
    if (!mounted) {
      return;
    }
    if (await _followLobbyResult(result)) {
      return;
    }
    if (result == GameScreenResult.newTable) {
      await _createRoom(open: open);
    }
  }

  /// [fromLink] is true only for a join of the code a room link filled in and
  /// the player has not changed: the lobby then words a vanished room in the
  /// link's terms (C-447 D4b, C-529 D4). A join from a typed code leaves it
  /// false.
  ///
  /// [onRouteReturned] hears, once, as soon as the join's route has come
  /// back (or the join ended before pushing one): true when a ban for this
  /// code was handed to the join sheet.
  Future<void> _joinRoom({
    bool fromLink = false,
    void Function(bool bannedInSheet)? onRouteReturned,
  }) async {
    if (_belowFloor) {
      // The join sheet may be up when the floor arrives; let it close.
      onRouteReturned?.call(false);
      return;
    }
    final AppLocalizations loc = AppLocalizations.of(context);
    final String normalized = normalizeRoomCode(_codeController.text);
    if (!isValidRoomCode(normalized)) {
      _codeError.value = loc.homeRoomCodeInvalid;
      onRouteReturned?.call(false);
      return;
    }
    _codeError.value = null;
    setState(_clearNotices);
    // C-669 R2: a code this phone holds a seat for is a seat to take back, not
    // a room to join: join_room would be refused ROOM_STARTED while the game
    // runs. A stale record is safe, a refused resume clears it and says so.
    final SeatRecord? held = _seatRecordFor(normalized);
    if (held != null) {
      await _rejoinRoom(held, onRouteReturned: onRouteReturned);
      return;
    }
    final String name = _typedName;
    if (name.isEmpty) {
      onRouteReturned?.call(false);
      unawaited(_askForName());
      return;
    }
    final RoomController controller = widget.controllerFactory();
    _watchOwnedController(controller);
    // LobbyScreen/RoomRoute must not take a store dependency. Listen here
    // while join is in flight: connected + a room snapshot is a
    // successful join, and that is when the typed code is recorded.
    bool recordedJoin = false;
    void persistSuccessfulJoin() {
      if (recordedJoin) {
        return;
      }
      if (controller.phase != RoomPhase.connected || controller.room == null) {
        return;
      }
      recordedJoin = true;
      unawaited(SessionMemory.recordSuccessfulJoin(normalized, name: name));
      if (mounted) {
        setState(() {
          _recentCodes = SessionMemory.prependRecentCode(
            _recentCodes,
            normalized,
          );
        });
      }
    }

    controller.addListener(persistSuccessfulJoin);
    persistSuccessfulJoin();
    final MaterialPageRoute<Object?> roomRoute = MaterialPageRoute<Object?>(
      builder: (context) => RoomRoute(
        controller: controller,
        action: LobbyAction.join,
        code: normalized,
        playerName: name,
        fromLink: fromLink,
      ),
    );
    final Object? result;
    try {
      final Future<Object?> returned = Navigator.of(context)
          .push<Object?>(roomRoute);
      _dropJoinSheetUnder(roomRoute, controller);
      result = await returned;
    } finally {
      controller.removeListener(persistSuccessfulJoin);
    }
    // C-316 rule 3: set the notice before the retire below; see the
    // matching comment in _createRoom.
    _showNoticeFor(result);
    final bool bannedInSheet = _noteKnockOutcome(
      controller,
      toSheet: _joinSheetUp,
    );
    // C-529 D4: read before the retire below, which ends the controller.
    _clearDeadJoinCode(controller, normalized);
    onRouteReturned?.call(bannedInSheet);
    // See the matching comment in _createRoom: leave() must be awaited
    // before dispose() so a leave_room request actually reaches the wire,
    // and the up-to-10-second worst case on a dead socket is bounded and
    // deliberate, not a bug.
    await _retireOwnedController(controller, result: result);
    if (!mounted) {
      return;
    }
    if (await _followLobbyResult(result)) {
      return;
    }
    if (result == GameScreenResult.newTable) {
      // A new table for the same friends: friends only, as before C-701.
      await _createRoom(open: false);
    }
  }

  /// Section 31: joins the room a tapped link names, by link id. The same
  /// route and the same bookkeeping as [_joinRoom], with no code to check or
  /// remember until the server has answered with the room.
  Future<void> _joinByLink(String linkId) async {
    if (_belowFloor) {
      return;
    }
    final String name = _typedName;
    if (name.isEmpty) {
      _waitForNameThenJoin(linkId);
      return;
    }
    setState(() {
      _clearNotices();
      _linkWaitingForName = null;
    });
    final RoomController controller = widget.controllerFactory();
    _watchOwnedController(controller);
    bool recordedJoin = false;
    void persistSuccessfulJoin() {
      if (recordedJoin) {
        return;
      }
      final RoomSnapshot? room = controller.room;
      if (controller.phase != RoomPhase.connected || room == null) {
        return;
      }
      recordedJoin = true;
      unawaited(SessionMemory.recordSuccessfulJoin(room.code, name: name));
      if (mounted) {
        setState(() {
          _recentCodes = SessionMemory.prependRecentCode(
            _recentCodes,
            room.code,
          );
        });
      }
    }

    controller.addListener(persistSuccessfulJoin);
    // Started here, from a handler, so the first notification is not raised
    // while a route builds. The lobby's own join request then finds the
    // controller already connecting and does nothing (its code is empty).
    unawaited(controller.joinByLink(link: linkId, name: name));
    final Object? result;
    try {
      result = await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (context) => RoomRoute(
            controller: controller,
            action: LobbyAction.join,
            code: '',
            playerName: name,
            fromLink: true,
          ),
        ),
      );
    } finally {
      controller.removeListener(persistSuccessfulJoin);
    }
    _showNoticeFor(result);
    _noteKnockOutcome(controller);
    await _retireOwnedController(controller, result: result);
    if (!mounted) {
      return;
    }
    if (await _followLobbyResult(result)) {
      return;
    }
    if (result == GameScreenResult.newTable) {
      // A new table for the same friends: friends only, as before C-701.
      await _createRoom(open: false);
    }
  }

  /// C-701: Random players. Joins the server's waiting line and holds the
  /// waiting window up until the server seats this phone (then the lobby, as
  /// after a join), the player leaves the line, or the line fails (then the
  /// home notice for that class of failure). A computer game started from the
  /// window lands the same way as a seat from the line.
  Future<void> _findGame() => _runQueue(computerOnly: false);

  /// The waiting window over a fresh controller: the line ([computerOnly]
  /// false, [_findGame]) or home's computer choice ([computerOnly] true),
  /// which sends nothing until a player count is picked. A seat or a computer
  /// game lands in the room's route the same way either way.
  Future<void> _runQueue({required bool computerOnly}) async {
    if (_belowFloor || _maintenanceOn) {
      return;
    }
    final String name = _typedName;
    if (name.isEmpty) {
      await _askForName(then: () => _runQueue(computerOnly: computerOnly));
      return;
    }
    if (_hasNotice) {
      setState(_clearNotices);
    }
    final RoomController controller = widget.controllerFactory();
    _watchOwnedController(controller);
    if (!computerOnly) {
      unawaited(controller.findGame(name: name));
    }
    final QueueOutcome? outcome = await showQueueSheet(
      context,
      controller: controller,
      playerName: name,
      computerOnly: computerOnly,
    );
    if (!mounted) {
      await _retireOwnedController(controller);
      return;
    }
    if (outcome != QueueOutcome.seated || controller.room == null) {
      final String? code = controller.errorCode;
      if (outcome == QueueOutcome.failed) {
        _noteAlreadyIn(controller);
        if (code == 'ALREADY_IN_ROOM') {
          await _retireOwnedController(controller);
          if (mounted) {
            await _followAlreadyIn();
          }
          return;
        }
        setState(() {
          _clearNotices();
          _lineErrorCode = code ?? 'closed';
        });
      }
      await _retireOwnedController(controller);
      return;
    }
    final RoomSnapshot room = controller.room!;
    unawaited(SessionMemory.recordName(name));
    final Object? result = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => RoomRoute(
          controller: controller,
          action: controller.isHost ? LobbyAction.create : LobbyAction.join,
          code: room.code,
          playerName: name,
          newGame: room.state == RoomState.playing,
        ),
      ),
    );
    _showNoticeFor(result);
    await _retireOwnedController(controller, result: result);
    if (!mounted) {
      return;
    }
    if (await _followLobbyResult(result)) {
      return;
    }
    if (result == GameScreenResult.newTable) {
      await _createRoom(open: false);
    }
  }

  /// Section 38: a lobby route that left to start something else. Runs after
  /// the old controller has left its seat. True when [result] was one of these
  /// and the follow-up has run.
  Future<bool> _followLobbyResult(Object? result) async {
    switch (result) {
      case GameScreenResult.lobbyNewRoom:
        await _createRoom(open: false);
      case GameScreenResult.lobbyNewOpenRoom:
        await _createRoom(open: true);
      case GameScreenResult.lobbyJoinAnother:
        await _findGame();
      case GameScreenResult.alreadyInRoom:
        await _followAlreadyIn();
      default:
        return false;
    }
    return true;
  }

  /// C-669 R2: the seat this screen holds for [code], or null. Memory equals
  /// storage once the session-memory load has completed (R1); a tap that lands
  /// before it has no record to read yet and joins as it always did.
  ///
  /// C-669 r2 D2: a record past the trust age is absent here, and dropped.
  SeatRecord? _seatRecordFor(String code) {
    final SeatRecord? record = _trustedSeat();
    return record != null && record.code == code ? record : null;
  }

  /// C-681 R1: the seat this screen holds for the room [linkId] names, or
  /// null. A record with no link id never matches (join by link as before).
  SeatRecord? _seatRecordForLink(String linkId) {
    final SeatRecord? record = _trustedSeat();
    return record != null && record.linkId.isNotEmpty && record.linkId == linkId
        ? record
        : null;
  }

  /// H4: the H3 button's tap. Builds a controller the same way create and
  /// join do, watches it the same way, and pushes the same [RoomRoute],
  /// with [LobbyAction.resume] and [record] standing in for the code and
  /// players a create or join would otherwise carry. H1, on the controller
  /// this watches, is what records the seat again once the resume lands;
  /// nothing here writes [SessionMemory] directly.
  ///
  /// [onRouteReturned] is the join sheet's, for a held seat taken back by its
  /// typed code: it hears, once, that the route has come back. A resume
  /// never leaves a ban for the sheet to show.
  Future<void> _rejoinRoom(
    SeatRecord record, {
    void Function(bool bannedInSheet)? onRouteReturned,
  }) async {
    if (_belowFloor) {
      onRouteReturned?.call(false);
      return;
    }
    if (_hasNotice) {
      setState(_clearNotices);
    }
    // A resume sends no name: the seat already has one. The lobby is handed
    // whatever the field holds, possibly nothing.
    final String name = _typedName;
    final RoomController controller = widget.controllerFactory();
    _watchOwnedController(controller);
    final MaterialPageRoute<Object?> roomRoute = MaterialPageRoute<Object?>(
      builder: (context) => RoomRoute(
        controller: controller,
        action: LobbyAction.resume,
        code: record.code,
        playerName: name,
        resume: record,
      ),
    );
    final Future<Object?> returned = Navigator.of(context)
        .push<Object?>(roomRoute);
    if (onRouteReturned != null) {
      _dropJoinSheetUnder(roomRoute, controller);
    }
    final Object? result = await returned;
    // C-447 D4, C-540 D4: a resume the server refused (room reaped, seat
    // taken back) or a seat removed while the route was up goes home with its
    // own true line, set before the retire like the removed notice in
    // _createRoom, and the Rejoin control for that seat goes with it: the
    // retire can sit for the 10 second request timeout on a dead socket, and
    // a seat that is gone cannot be rejoined. The stored record itself is
    // cleared by the retire, as before.
    if (result == GameScreenResult.gameGone ||
        result == GameScreenResult.removed) {
      _showNoticeFor(result);
      // C-708: a host's kick in play shows its own notice and ban card here
      // as on the join paths; a gone room keeps the notice set above.
      _noteKnockOutcome(controller);
      if (mounted && _seatRecord?.code == record.code) {
        setState(() {
          _setSeat(null, null);
        });
      }
      unawaited(SessionMemory.clearSeatIf(record));
    }
    // C-669 r2 D4: a resume the server refused for a gone room leaves a dead
    // code in the field when the player typed it, as a refused join does.
    _clearDeadJoinCode(controller, record.code);
    onRouteReturned?.call(false);
    // See the matching comment in _createRoom: leave() must be awaited
    // before dispose() so a leave_room request actually reaches the wire,
    // and the up-to-10-second worst case on a dead socket is bounded and
    // deliberate, not a bug.
    await _retireOwnedController(controller, result: result);
    if (!mounted) {
      return;
    }
    if (await _followLobbyResult(result)) {
      return;
    }
    if (result == GameScreenResult.newTable) {
      // A new table for the same friends: friends only, as before C-701.
      await _createRoom(open: false);
    }
  }

  /// The two big play buttons, stacked, equal in width and height: Random
  /// game an [ElevatedButton] on the yellow candy frame, Play with friends an
  /// [OutlinedButton] on the aqua one. [which] names the control for the
  /// refused tap below the update floor.
  Widget _homeButton({
    required Key key,
    required String which,
    required VoidCallback? onPressed,
    required String label,
    required Widget icon,
    required bool primary,
  }) {
    final Widget labelWidget = _wholeLabel(label);
    final ButtonStyle style =
        homeGoldButtonStyle(
          radius: kHomeButtonRadius,
          minimumSize: const Size(48, 56),
        ).copyWith(
          padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
            EdgeInsets.symmetric(horizontal: kSpace4, vertical: kSpace2),
          ),
          textStyle: const WidgetStatePropertyAll<TextStyle>(
            TextStyle(
              fontFamily: kLudoFontFamily,
              fontFamilyFallback: kLudoFontFallbacks,
              fontWeight: FontWeight.w700,
              fontSize: kTypeTitle,
            ),
          ),
        );
    final Widget button = primary
        ? ElevatedButton.icon(
            key: key,
            onPressed: onPressed,
            style: style,
            icon: icon,
            label: labelWidget,
          )
        : OutlinedButton.icon(
            key: key,
            onPressed: onPressed,
            style: style,
            icon: icon,
            label: labelWidget,
          );
    // A control that is off (section 40: below the update floor) is dimmed as
    // a whole, frame included, so it reads as unavailable by more than its
    // colour: the banner above it says why.
    final Widget dimmed = _dimmedWhenOff(
      off: onPressed == null,
      child: HomePressSink(
        enabled: onPressed != null,
        child: HomeGoldFrame(
          radius: kHomeButtonRadius,
          tone: primary ? HomeTone.primary : HomeTone.secondary,
          child: button,
        ),
      ),
    );
    if (onPressed != null) {
      return dimmed;
    }
    return _floorRefusing(
      which: which,
      trigger: primary ? _floorShakeRandom : _floorShakeFriends,
      child: dimmed,
    );
  }

  /// Play the computer: on the main screen with the two human options, but
  /// quieter than them, a glass pill on the sky rather than a candy button,
  /// so it does not crowd them.
  Widget _computerButton(
    AppLocalizations loc, {
    required bool gated,
    required bool off,
  }) {
    final Widget button = HomeGoldFrame(
      radius: kHomeRadiusPill,
      tone: HomeTone.glass,
      child: TextButton.icon(
        key: const Key('home-computer-button'),
        onPressed: off ? null : _onComputerTapped,
        style:
            homeGoldButtonStyle(
              radius: kHomeRadiusPill,
              foreground: HomeColors.onSky,
            ).copyWith(
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.symmetric(horizontal: kSpace4, vertical: kSpace2),
              ),
              textStyle: const WidgetStatePropertyAll<TextStyle>(
                TextStyle(
                  fontFamily: kLudoFontFamily,
                  fontFamilyFallback: kLudoFontFallbacks,
                  fontWeight: FontWeight.w700,
                  fontSize: kTypeLabel,
                ),
              ),
            ),
        icon: const Icon(Icons.smart_toy_rounded, size: 22),
        label: _wholeLabel(loc.homeComputerButton),
      ),
    );
    final Widget dimmed = _dimmedWhenOff(
      off: off,
      child: HomePressSink(enabled: !off, child: button),
    );
    if (!off) {
      return dimmed;
    }
    return _floorRefusing(
      which: 'computer',
      trigger: _floorShakeComputer,
      child: dimmed,
    );
  }

  /// A home button label on one line, scaled down when wider than its button.
  /// It keeps the unscaled line height, so the button does not get shorter.
  Widget _wholeLabel(String label) {
    return Builder(
      builder: (context) {
        final TextPainter line = TextPainter(
          text: TextSpan(
            text: label,
            style: DefaultTextStyle.of(context).style,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: 1,
        )..layout();
        final double height = line.height;
        line.dispose();
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label, maxLines: 1),
            ),
          ),
        );
      },
    );
  }

  Widget _rejoinControl({required bool gated, required Widget child}) {
    final Widget dimmed = _dimmedWhenOff(off: gated, child: child);
    if (!gated) {
      return dimmed;
    }
    return _floorRefusing(
      which: 'rejoin',
      trigger: _floorShakeRejoin,
      child: dimmed,
    );
  }

  Widget _dimmedWhenOff({required bool off, required Widget child}) {
    if (!off) {
      return child;
    }
    return Opacity(opacity: 0.45, child: child);
  }

  void _onAccountChanged() {
    if (mounted) {
      _syncLevel();
      setState(() {});
    }
  }

  /// X308e: keeps [_level] in step with the account. A guest, or a player
  /// signed in with no account key, has no level. A new key drops the old
  /// level and reads the profile; [refresh] reads it again for the same key
  /// (after a game or the profile screen, when the level may have moved),
  /// keeping the level shown until the answer comes.
  void _syncLevel({bool refresh = false}) {
    final String? key = _account.signedIn ? _account.accountKey : null;
    if (key == null) {
      _levelRead += 1;
      _levelKey = null;
      _level = null;
      return;
    }
    if (key == _levelKey && !refresh) {
      return;
    }
    if (key != _levelKey) {
      _level = null;
    }
    _levelKey = key;
    unawaited(_readLevel(key));
  }

  /// Reads the profile for [key] and keeps its level. A failed read leaves
  /// the chip as it was; a 401 forgets the key in the record routes, which
  /// comes back through [_onAccountChanged] as no level.
  Future<void> _readLevel(String key) async {
    final int read = ++_levelRead;
    final RecordResult<AccountProfile> answer = await AccountRecordApi(_account)
        .profile();
    if (!mounted || read != _levelRead || key != _levelKey) {
      return;
    }
    final AccountProfile? profile = answer.value;
    if (profile == null || profile.level == _level) {
      return;
    }
    setState(() => _level = profile.level);
  }

  /// The sign-in control. A backed-out Google screen says nothing; a failure
  /// or a server that does not offer sign-in says so in the home notice.
  Future<void> _onGoogleSignIn() async {
    if (_accountBusy) {
      _refuseGoogle();
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    setState(() {
      _accountBusy = true;
      _accountNotice = null;
    });
    final AccountOutcome outcome = await _account.signIn();
    if (!mounted) {
      return;
    }
    final String name = clipPlayerName(_account.name);
    setState(() {
      _accountBusy = false;
      switch (outcome) {
        case AccountOutcome.ok:
          if (name.isNotEmpty) {
            _nameController.text = name;
          }
        case AccountOutcome.cancelled:
          break;
        case AccountOutcome.failed:
          _accountNotice = _AccountNotice.failed;
        case AccountOutcome.unavailable:
          _accountNotice = _AccountNotice.unavailable;
      }
    });
    if (outcome == AccountOutcome.failed ||
        outcome == AccountOutcome.unavailable) {
      _refuseGoogle();
    }
  }

  /// The sign-in control refused: cue and a shake of the control.
  void _refuseGoogle() {
    FeedbackScope.of(context).play(FeedbackCue.invalidTap);
    _googleShake.fire();
  }

  Future<void> _onAccountChip() async {
    FeedbackScope.of(context).play(FeedbackCue.tap);
    final AccountSheetResult? result = await showAccountSheet(
      context,
      service: _account,
    );
    if (!mounted || result != AccountSheetResult.deleted) {
      return;
    }
    setState(() {
      _clearNotices();
      _accountNotice = _AccountNotice.deleted;
    });
  }

  /// The signed-in mark, a round icon in the top row while signed in. It
  /// opens the account sheet. Its screen reader label says what it is.
  Widget _accountChip(AppLocalizations loc) {
    return Semantics(
      button: true,
      label: loc.accountChipLabel,
      excludeSemantics: true,
      child: HomeGoldFrame(
        radius: kHomeRadiusPill,
        tone: HomeTone.glass,
        child: IconButton(
          key: const Key('home-account-chip'),
          onPressed: _onAccountChip,
          style: homeGoldIconStyle(),
          icon: const Icon(Icons.account_circle_rounded, size: 26),
        ),
      ),
    );
  }

  /// The player's name at the start of the top row: an avatar with the
  /// name's first letter, the name, and a pencil. A tap opens the name
  /// dialog. With no name yet it asks for one. At least 48 dp tall; a long
  /// name ends in an ellipsis rather than pushing the icons off the row.
  ///
  /// X308e: while signed in and once the profile has answered, the avatar
  /// sits in the level frame (level_frame.dart) and the label says the
  /// level. A guest, or a level not read yet, shows the chip as before.
  Widget _nameChip(AppLocalizations loc, TextTheme textTheme) {
    final int? level = _account.signedIn ? _level : null;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _nameController,
      builder: (BuildContext context, TextEditingValue value, _) {
        final String name = value.text.trim();
        final bool empty = name.isEmpty;
        final String label;
        if (level == null) {
          label = empty
              ? loc.homeNameChipEmptyLabel
              : loc.homeNameChipLabel(name);
        } else {
          label = empty
              ? loc.homeNameChipEmptyLevelLabel(level)
              : loc.homeNameChipLevelLabel(name, level);
        }
        return Semantics(
          key: const Key('home-name-chip-semantics'),
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: _onNameChip,
          child: HomeGoldFrame(
            radius: kHomeRadiusPill,
            tone: HomeTone.glass,
            child: TextButton(
              key: const Key('home-name-chip'),
              onPressed: _onNameChip,
              style:
                  homeGoldButtonStyle(
                    radius: kHomeRadiusPill,
                    foreground: HomeColors.onSky,
                  ).copyWith(
                    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                      EdgeInsetsDirectional.only(start: kSpace1, end: kSpace3),
                    ),
                  ),
              // On a narrow phone with every top row icon showing, the
              // pencil goes first so the chip never overflows; the name
              // ellipsises after it.
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints box) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // The photo kept on this phone (section 51), else the
                    // first letter of the name, else a person. With a level
                    // it is drawn a little smaller inside the level frame,
                    // so the chip keeps its height.
                    ListenableBuilder(
                      listenable: devicePhotoStore,
                      builder: (BuildContext context, Widget? _) {
                        final double size = level == null
                            ? _kNameChipAvatar
                            : _kNameChipFramedAvatar;
                        final Widget avatar = _nameChipAvatar(
                          name: name,
                          empty: empty,
                          size: size,
                        );
                        if (level == null) {
                          return avatar;
                        }
                        // The chip's own label already says the level.
                        return LevelAvatarFrame(
                          key: const Key('home-name-chip-level'),
                          level: level,
                          avatarSize: size,
                          excludeSemantics: true,
                          child: avatar,
                        );
                      },
                    ),
                    const SizedBox(width: kSpace2),
                    Flexible(
                      child: Text(
                        empty ? loc.homeNameChipEmpty : name,
                        key: const Key('home-name-chip-text'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleSmall?.copyWith(
                          color: HomeColors.onSky,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (box.maxWidth >= 120) ...<Widget>[
                      const SizedBox(width: kSpace1),
                      const Icon(Icons.edit_outlined, size: 18),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// The name chip's avatar, [size] across: the photo kept on this phone
  /// (section 51), else the first letter of the name, else a person.
  Widget _nameChipAvatar({
    required String name,
    required bool empty,
    required double size,
  }) {
    final Uint8List? photo = devicePhotoStore.bytes;
    if (photo != null) {
      return PhotoAvatar(
        key: const Key('home-name-chip-photo'),
        name: name,
        size: size,
        bytes: photo,
      );
    }
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: HomeColors.violet,
      foregroundColor: LudoColors.actionOn,
      child: empty
          ? const Icon(Icons.person, size: 22, color: LudoColors.actionOn)
          : Text(
              name.characters.first.toUpperCase(),
              style: const TextStyle(
                color: LudoColors.actionOn,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
  }

  /// The round button to the player's record (profile_screen.dart), shown
  /// only while signed in.
  Widget _profileIcon(AppLocalizations loc) {
    return HomeGoldFrame(
      radius: kHomeRadiusPill,
      tone: HomeTone.glass,
      child: IconButton(
        key: const Key('home-profile'),
        onPressed: () {
          FeedbackScope.of(context).play(FeedbackCue.tap);
          unawaited(
            openProfileScreen(context, account: _account).then((_) {
              if (mounted) {
                _syncLevel(refresh: true);
              }
            }),
          );
        },
        style: homeGoldIconStyle(),
        tooltip: loc.profileOpenLabel,
        icon: const Icon(Icons.emoji_events_rounded, size: 24),
      ),
    );
  }

  /// The optional sign-in control, a round icon in the top row beside the
  /// sound toggle: shown only when the server offers sign-in and nobody is
  /// signed in. The Google mark is drawn in code; while a sign-in runs it is
  /// a small spinner and the control is disabled.
  Widget _googleSignInIcon(AppLocalizations loc) {
    return Semantics(
      button: true,
      enabled: !_accountBusy,
      label: loc.accountSignInButton,
      excludeSemantics: true,
      onTap: _accountBusy ? null : _onGoogleSignIn,
      child: RefusedMotion(
        key: const ValueKey<String>('home-google-shake'),
        trigger: _googleShake,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: _accountBusy ? _onGoogleSignIn : null,
          child: HomeGoldFrame(
            radius: kHomeRadiusPill,
            tone: HomeTone.glass,
            child: IconButton(
              key: const Key('home-google-sign-in'),
              onPressed: _accountBusy ? null : _onGoogleSignIn,
              style: homeGoldIconStyle(),
              tooltip: loc.accountSignInButton,
              icon: _accountBusy
                  ? const SizedBox(
                      width: kSpace5,
                      height: kSpace5,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const GoogleMark(size: 22),
            ),
          ),
        ),
      ),
    );
  }

  /// The one home notice card, worded for whichever notice is up.
  Widget _noticeCard(AppLocalizations loc) {
    final Key textKey;
    final String text;
    bool refusal = false;
    final _KnockNotice? knock = _knockNotice;
    final String? lineError = _lineErrorCode;
    final _AccountNotice? account = _accountNotice;
    if (account != null) {
      textKey = const Key('home-account-notice');
      text = switch (account) {
        _AccountNotice.failed => loc.accountFailed,
        _AccountNotice.unavailable => loc.accountUnavailable,
        _AccountNotice.deleted => loc.accountDeletedNotice,
      };
      refusal = account != _AccountNotice.deleted;
    } else if (knock != null) {
      textKey = const Key('home-knock-notice');
      text = switch (knock) {
        _KnockNotice.notJoined => loc.knockOutcomeNotJoined,
        _KnockNotice.full => loc.knockOutcomeFull,
        _KnockNotice.switchedOff => loc.knockOutcomeSwitchedOff,
        _KnockNotice.kicked => loc.knockWasKicked,
      };
      refusal = true;
    } else if (lineError != null) {
      textKey = const Key('home-line-error-notice');
      text = _lineErrorText(loc, lineError);
      // The three switch codes are news, not a refusal of this player.
      refusal = !const <String>{
        'MAINTENANCE',
        'MATCHING_UNAVAILABLE',
        'COMPUTER_UNAVAILABLE',
      }.contains(lineError);
    } else if (_linkInvalidNotice) {
      textKey = const Key('home-link-invalid-notice');
      text = loc.homeRoomCodeInvalid;
      refusal = true;
    } else if (_roomClosedNotice != null) {
      textKey = const Key('home-room-closed-notice');
      text = _roomClosedNotice == GameScreenResult.roomClosedHost
          ? loc.homeRoomClosedHostNotice
          : loc.homeRoomClosedGuestNotice;
    } else if (_gameGoneNotice) {
      textKey = const Key('home-game-gone-notice');
      text = loc.homeGameGoneNotice;
    } else {
      textKey = const Key('home-removed-notice');
      text = loc.homeRemovedNotice;
    }
    return _HomeNotice(
      cardKey: const Key('home-notice'),
      textKey: textKey,
      text: text,
      refusal: refusal,
      dismissLabel: loc.homeNoticeDismiss,
      onDismiss: _dismissNotice,
    );
  }

  /// Whether the announcement card is up. The soft update notice outranks it
  /// (order 783), so the two never stack and push Create and Join down.
  bool get _announcementShown {
    final AppNoticeAnnouncement? announcement =
        currentAppNotice.value.announcement;
    return announcement != null &&
        !(_softUpdateDue && !_maintenanceOn) &&
        _announcementMemoryLoaded &&
        _dismissedAnnouncement != '${announcement.en}\n${announcement.ar}';
  }

  /// Maintenance banner and announcement card together: both tighten so the
  /// pair leaves Create and Join on a short screen.
  bool get _noticePair => _maintenanceOn && _announcementShown;

  /// The slot at the top of the home content. The banner grows into it and
  /// folds away again, so the wordmark below moves rather than jumps.
  Widget _updateBannerSlot(
    AppLocalizations loc,
    bool gated,
    bool maintenance,
    bool compact,
  ) {
    final Widget content = gated
        ? RefusedMotion(
            key: const ValueKey<String>('home-floor-banner-pulse'),
            trigger: _floorBannerPulse,
            pulse: true,
            child: Padding(
              padding: EdgeInsets.only(bottom: compact ? kSpace3 : kSpace4),
              child: _HomeUpdateBanner(
                key: const Key('home-update-banner'),
                title: loc.homeUpdateBannerTitle,
                body: loc.homeUpdateBannerBody,
                buttonLabel: loc.updateRequiredStoreButton,
                onUpdate: _openUpdateStore,
              ),
            ),
          )
        : maintenance
        ? RefusedMotion(
            key: const ValueKey<String>('home-maintenance-banner-pulse'),
            trigger: _floorBannerPulse,
            pulse: true,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: _noticePair ? kSpace2 : (compact ? kSpace3 : kSpace4),
              ),
              child: _HomeMaintenanceBanner(
                key: const Key('home-maintenance-banner'),
                title: loc.noticeMaintenanceTitle,
                body: loc.noticeMaintenanceBody,
                dense: _noticePair,
              ),
            ),
          )
        : _softUpdateDue
        ? Padding(
            padding: EdgeInsets.only(bottom: compact ? kSpace3 : kSpace4),
            child: _HomeUpdateBanner(
              key: const Key('home-soft-update-banner'),
              title: loc.homeSoftUpdateBannerTitle,
              body: loc.homeSoftUpdateBannerBody,
              buttonLabel: loc.homeSoftUpdateBannerButton,
              buttonKey: const Key('home-soft-update-banner-button'),
              onUpdate: _openUpdateStore,
              dismissLabel: loc.homeSoftUpdateBannerDismiss,
              onDismiss: _dismissSoftUpdate,
            ),
          )
        : const SizedBox(width: double.infinity);
    if (MediaQuery.disableAnimationsOf(context)) {
      return content;
    }
    return AnimatedSize(
      duration: kMotionShort,
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: content,
    );
  }

  /// Order 782: the announcement card under the banner slot, in the player's
  /// language. It never blocks anything and goes with one tap. It grows into
  /// its place and folds away, so what is below it moves rather than jumps.
  Widget _announcementSlot(AppLocalizations loc, bool compact) {
    final AppNoticeAnnouncement? announcement =
        currentAppNotice.value.announcement;
    final bool shown = _announcementShown;
    final Widget content = shown && announcement != null
        ? Padding(
            padding: EdgeInsets.only(
              bottom: _noticePair ? kSpace2 : (compact ? kSpace3 : kSpace4),
            ),
            child: _HomeAnnouncement(
              key: const Key('home-announcement'),
              announcement: announcement,
              dense: _noticePair,
              closeLabel: loc.homeAnnouncementClose,
              onClose: () => _dismissAnnouncement(announcement),
            ),
          )
        : const SizedBox(width: double.infinity);
    if (MediaQuery.disableAnimationsOf(context)) {
      return content;
    }
    return AnimatedSize(
      duration: kMotionShort,
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: content,
    );
  }

  /// The tagline inside its gold frame. With a verifiable last game a compact
  /// gold pill sits beside the text (on the end side) and the text may wrap
  /// to two centred lines; without one the text stays on a single line.
  Widget _taglineBody(
    AppLocalizations loc,
    TextTheme textTheme, {
    required bool withVerify,
  }) {
    final TextStyle? style = textTheme.bodyMedium?.copyWith(
      color: HomeColors.onSky,
      height: 1.3,
    );
    if (!withVerify) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(
          start: kSpace3,
          end: kSpace3,
          top: kSpace1,
          bottom: kSpace2,
        ),
        child: Text(
          loc.homeTagline,
          textAlign: TextAlign.center,
          style: style?.copyWith(fontSize: kTypeNote, height: 1.2),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: kSpace3,
        end: kSpace1,
        top: kSpace1,
        bottom: kSpace1,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              loc.homeTagline,
              textAlign: TextAlign.center,
              style: style?.copyWith(fontSize: kTypeLabel, height: 1.25),
            ),
          ),
          const SizedBox(width: kSpace2),
          _verifyRecentPill(loc, textTheme),
        ],
      ),
    );
  }

  /// The last game's verify link as a compact gold pill, at least 48 dp.
  Widget _verifyRecentPill(AppLocalizations loc, TextTheme textTheme) {
    return Semantics(
      button: true,
      label: loc.homeVerifyRecentLabel,
      excludeSemantics: true,
      onTap: _openLastGameVerifyUrl,
      child: Tooltip(
        message: loc.homeVerifyRecentLabel,
        child: HomeGoldFrame(
          radius: kHomeRadiusPill,
          tone: HomeTone.glass,
          child: TextButton(
            key: const Key('home-verify-recent'),
            onPressed: _openLastGameVerifyUrl,
            style:
                homeGoldButtonStyle(
                  radius: kHomeRadiusPill,
                  foreground: HomeColors.onSky,
                ).copyWith(
                  padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                    EdgeInsetsDirectional.symmetric(horizontal: kSpace3),
                  ),
                ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(Icons.verified_rounded, size: 20),
                const SizedBox(width: kSpace1),
                Text(
                  loc.homeVerifyRecentShort,
                  style: textTheme.labelLarge?.copyWith(
                    fontSize: kTypeLabel,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The factor the home composition is scaled by. 1.0 on a phone (shortest
  /// side under 600 dp) and whenever the area is no larger than the design
  /// size; otherwise the largest uniform factor that keeps the design size
  /// inside the area, up to [kHomeMaxScale].
  double _homeScale(MediaQueryData media, BoxConstraints box) {
    if (media.size.shortestSide < kHomeTabletShortSide ||
        !box.hasBoundedWidth ||
        !box.hasBoundedHeight) {
      return 1.0;
    }
    final double raw = math.min(
      box.maxWidth / kHomeDesignWidth,
      box.maxHeight / kHomeDesignHeight,
    );
    return raw.clamp(1.0, kHomeMaxScale).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final SeatRecord? seatRecord = _trustedSeat();
    final bool gated = _belowFloor;
    final bool maintenance = _maintenanceOn;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final MediaQueryData media = MediaQuery.of(context);
    final Animation<double> brandOpacity = CurvedAnimation(
      parent: _enter,
      curve: const Interval(0.0, 0.45, curve: Curves.easeOutCubic),
    );
    final Animation<Offset> brandSlide =
        Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _enter,
            curve: const Interval(0.0, 0.45, curve: Curves.easeOutCubic),
          ),
        );
    final Animation<double> dieScale = Tween<double>(begin: 0.86, end: 1.0)
        .animate(
          CurvedAnimation(
            parent: _enter,
            curve: const Interval(0.15, 0.7, curve: Curves.easeOutBack),
          ),
        );
    final Animation<double> dieOpacity = CurvedAnimation(
      parent: _enter,
      curve: const Interval(0.1, 0.55, curve: Curves.easeOut),
    );
    final Animation<double> formOpacity = CurvedAnimation(
      parent: _enter,
      curve: const Interval(0.4, 1.0, curve: Curves.easeOut),
    );
    final Animation<Offset> formSlide =
        Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _enter,
            curve: const Interval(0.4, 1.0, curve: Curves.easeOutCubic),
          ),
        );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBarsFor(Brightness.dark),
      child: Theme(
        data: homeTheme(Theme.of(context)),
        child: Scaffold(
          backgroundColor: HomeColors.skyMid,
          body: HomeBackdrop(
            // C-276 rule 1: no AppBar; the body's SafeArea keeps top: true
            // (the status bar inset is now the body's), while HomeBackdrop still
            // paints edge to edge.
            child: SafeArea(
              top: true,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints box) {
                  final double scale = _homeScale(media, box);
                  final bool tablet = scale > 1.0;
                  // C-398: compact is the height inside the safe area, not the raw screen
                  // height. The 800x600 widget-test surface stays compact (600 < 640).
                  // A 640-tall phone with a status bar and a nav bar is short once those
                  // insets are subtracted. The threshold stays 640.
                  final double safeHeight =
                      media.size.height -
                      media.padding.top -
                      media.padding.bottom;
                  // Die size flips at 640 (C-398). The stacked hero needs more than that
                  // before the join step still fits at text scale 1.3, so a safe height
                  // under 800 keeps the side-by-side hero and only the die grows.
                  final bool compact = tablet
                      ? box.maxHeight / scale < 640
                      : safeHeight < 640;
                  // On a tablet the design is scaled up, so the die is drawn
                  // larger in design units and the gaps open a little: the
                  // composition reads as one tall front door, not a small card.
                  final double dieSize = tablet
                      ? kHomeTabletDieSize
                      : math.min(
                          dieMarkSize(compact),
                          homeDieMarkSize(compact),
                        );
                  // The fairness line grows with the text size and the form
                  // under it must stay reachable, so the mascot gives way
                  // first: it is drawn only while the safe height, measured
                  // in the player's own text size, leaves room for it.
                  final double textScale =
                      media.textScaler.scale(kTypeLabel) / kTypeLabel;
                  // A standing notice takes the same room, so on a screen
                  // shorter than the design height it sends the mascot away
                  // too, and the buttons under the notice stay in reach.
                  final bool showMascot =
                      tablet ||
                      (safeHeight / textScale >= kHomeMascotMinHeight &&
                          (!_hasNotice || safeHeight >= kHomeDesignHeight));
                  final double afterBrand = compact ? kSpace3 : kSpace6;
                  final double afterDie = compact ? kSpace4 : kSpace7;
                  final double betweenButtons = compact ? kSpace2 : kSpace3;

                  final Widget content = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          top: kSpace2,
                          start: kSpace2,
                          end: kSpace2,
                        ),
                        child: Row(
                          children: [
                            // The player's name, at the start of the row;
                            // the round controls keep the end.
                            Expanded(
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _nameChip(loc, textTheme),
                              ),
                            ),
                            const SizedBox(width: kSpace2),
                            if (_account.available && !_account.signedIn) ...[
                              _googleSignInIcon(loc),
                              const SizedBox(width: kSpace2),
                            ],
                            // Section 44.7: the record, in the same place
                            // the sign-in control holds for a guest, after
                            // the account mark.
                            if (_account.signedIn) ...[
                              _accountChip(loc),
                              const SizedBox(width: kSpace2),
                              _profileIcon(loc),
                              const SizedBox(width: kSpace2),
                            ],
                            if (_adService.privacyChoicesNeeded.value) ...[
                              _privacyChoicesButton(loc),
                              const SizedBox(width: kSpace2),
                            ],
                            // C-523 D7: the one sound switch, in the frame the
                            // settings button had.
                            HomeGoldFrame(
                              radius: kHomeRadiusPill,
                              tone: HomeTone.glass,
                              child: SoundToggleButton(
                                key: const Key('home-sound-toggle'),
                                style: homeGoldIconStyle(),
                              ),
                            ),
                            const SizedBox(width: kSpace2),
                            HomeGoldFrame(
                              radius: kHomeRadiusPill,
                              tone: HomeTone.glass,
                              child: TextButton(
                                key: const Key('locale-toggle-button'),
                                onPressed: widget.onToggleLocale,
                                style: homeGoldIconStyle(),
                                child: Semantics(
                                  label: loc.homeLocaleToggleLabel,
                                  excludeSemantics: true,
                                  child: Tooltip(
                                    message: loc.homeLocaleToggleTooltip,
                                    child: SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            const Icon(
                                              Icons.translate_rounded,
                                              size: 18,
                                            ),
                                            Text(
                                              loc.homeLocaleToggleCode,
                                              style: const TextStyle(
                                                fontSize: kTypeCode,
                                                fontWeight: FontWeight.w700,
                                                height: 1.1,
                                                letterSpacing: 0.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        // Top-aligned, not centred: a notice that appears below the
                        // die must not move the logo and tagline above it.
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: tablet ? kHomeDesignWidth : 400,
                            ),
                            child: SingleChildScrollView(
                              padding: EdgeInsets.fromLTRB(
                                kSpace6,
                                compact ? kSpace1 : kSpace2,
                                kSpace6,
                                compact ? kSpace5 : kSpace7,
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Section 40 rule 5: first in the content, above the
                                  // wordmark, so it is in view without scrolling.
                                  _updateBannerSlot(
                                    loc,
                                    gated,
                                    maintenance,
                                    compact,
                                  ),
                                  _announcementSlot(loc, compact),
                                  FadeTransition(
                                    opacity: brandOpacity,
                                    child: SlideTransition(
                                      position: brandSlide,
                                      child: FadeTransition(
                                        opacity: dieOpacity,
                                        child: ScaleTransition(
                                          scale: dieScale,
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              const HomeLogoPanel(),
                                              const SizedBox(height: kSpace1),
                                              HomeGoldFrame(
                                                key: const Key('home-tagline'),
                                                tone: HomeTone.glass,
                                                child: _taglineBody(
                                                  loc,
                                                  textTheme,
                                                  withVerify:
                                                      googleSignedIn &&
                                                      _showLastGame,
                                                ),
                                              ),
                                              AnimatedSize(
                                                duration: kMotionShort,
                                                curve: Curves.easeOut,
                                                alignment: Alignment.topCenter,
                                                child: showMascot
                                                    ? Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .stretch,
                                                        children: [
                                                          SizedBox(
                                                            height: afterBrand,
                                                          ),
                                                          Center(
                                                            child: HomeMascot(
                                                              size: dieSize,
                                                            ),
                                                          ),
                                                        ],
                                                      )
                                                    : const SizedBox(
                                                        width: double.infinity,
                                                      ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  SizedBox(height: afterDie),
                                  FadeTransition(
                                    opacity: formOpacity,
                                    child: SlideTransition(
                                      position: formSlide,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (_codeBan != null) ...[
                                            CodeBanNotice(
                                              key: const Key('home-code-ban'),
                                              ban: _codeBan!,
                                              dismissLabel:
                                                  loc.homeNoticeDismiss,
                                              onDismiss: _dismissNotice,
                                            ),
                                            SizedBox(
                                              height: compact
                                                  ? kSpace3
                                                  : kSpace4,
                                            ),
                                          ],
                                          if (_hasNotice &&
                                              _hasPlainNotice) ...[
                                            _noticeCard(loc),
                                            SizedBox(
                                              height: compact
                                                  ? kSpace3
                                                  : kSpace4,
                                            ),
                                          ],
                                          if (seatRecord != null) ...[
                                            _rejoinControl(
                                              gated: gated,
                                              child: ElevatedButton.icon(
                                                key: const Key(
                                                  'home-rejoin-button',
                                                ),
                                                onPressed: gated
                                                    ? null
                                                    : () => _rejoinRoom(
                                                        seatRecord,
                                                      ),
                                                icon: const Icon(
                                                  Icons.play_arrow_rounded,
                                                ),
                                                label: Text(
                                                  loc.homeRejoinButton(
                                                    seatRecord.code,
                                                  ),
                                                ),
                                              ),
                                            ),
                                            SizedBox(
                                              height: compact
                                                  ? kSpace3
                                                  : kSpace5,
                                            ),
                                          ],
                                          if (_offeredBySwitch(
                                            _matchingOn,
                                          )) ...[
                                            _homeButton(
                                              key: const Key(
                                                'home-random-button',
                                              ),
                                              which: 'random',
                                              onPressed: gated || maintenance
                                                  ? null
                                                  : _onRandomTapped,
                                              label: loc.homeRandomGameButton,
                                              icon: const Icon(
                                                Icons.casino_rounded,
                                              ),
                                              primary: true,
                                            ),
                                            SizedBox(height: betweenButtons),
                                          ],
                                          _homeButton(
                                            key: const Key(
                                              'home-friends-button',
                                            ),
                                            which: 'friends',
                                            onPressed: gated
                                                ? null
                                                : _onFriendsTapped,
                                            label: loc.homeFriendsButton,
                                            icon: const Icon(
                                              Icons.group_rounded,
                                            ),
                                            primary: false,
                                          ),
                                          if (_offeredBySwitch(
                                            _computerOn,
                                          )) ...[
                                            SizedBox(height: betweenButtons),
                                            _computerButton(
                                              loc,
                                              gated: gated,
                                              off: gated || maintenance,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                  if (!tablet) {
                    return content;
                  }
                  // Tablet: the phone composition is laid out at a design size
                  // and scaled uniformly to fill the area; FittedBox keeps hit
                  // testing and the keyboard-scroll behaviour of the content.
                  return SizedBox(
                    width: box.maxWidth,
                    height: box.maxHeight,
                    child: FittedBox(
                      fit: BoxFit.fill,
                      child: SizedBox(
                        width: box.maxWidth / scale,
                        height: box.maxHeight / scale,
                        child: content,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Corner radius of the two big home buttons.
const double kHomeButtonRadius = 22;

/// Home tablet fill: the shortest side from which the composition scales,
/// the design size it is laid out at, and the largest factor it grows by.
const double kHomeTabletShortSide = 600;
const double kHomeDesignWidth = 460;
const double kHomeDesignHeight = 780;
const double kHomeMaxScale = 2.2;
const double kHomeTabletDieSize = 124;

/// The mascot is drawn while the safe height divided by the text scale is at
/// least this; below it the mascot gives its room to the text and the form.
const double kHomeMascotMinHeight = 400;

/// The longest name the server takes: a trimmed 1 to 24 UTF-16 code units
/// (`_validName` in the server's registry).
const int kNameMaxUnits = 24;

final RegExp _nameControlChars = RegExp(r'[\x00-\x1f\x7f-\x9f]');

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// Keeps the name field to what the server accepts (C-529 D2): the control
/// characters it refuses are dropped as they are typed or pasted, and input
/// past [kNameMaxUnits] is refused. A paste that does not fit is cut where it
/// was inserted and never inside a surrogate pair, so a trailing emoji is
/// kept or dropped whole.
class _NameInputFormatter extends TextInputFormatter {
  const _NameInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    String text = newValue.text;
    int base = newValue.selection.baseOffset;
    int extent = newValue.selection.extentOffset;
    if (text.contains(_nameControlChars)) {
      final String raw = text;
      int mapped(int offset) {
        if (offset <= 0) {
          return offset;
        }
        final int end = offset < raw.length ? offset : raw.length;
        return raw.substring(0, end).replaceAll(_nameControlChars, '').length;
      }

      text = raw.replaceAll(_nameControlChars, '');
      base = mapped(base);
      extent = mapped(extent);
    }
    if (text.length > kNameMaxUnits) {
      final String old = oldValue.text;
      // The edit is the stretch of [text] between the part it shares with
      // the old value at the front and the part it shares at the back.
      int front = 0;
      final int shortest = old.length < text.length ? old.length : text.length;
      while (front < shortest &&
          old.codeUnitAt(front) == text.codeUnitAt(front)) {
        front++;
      }
      if (front > 0 &&
          front < text.length &&
          _isHighSurrogate(text.codeUnitAt(front - 1)) &&
          _isLowSurrogate(text.codeUnitAt(front))) {
        front--;
      }
      int back = 0;
      while (back < shortest - front &&
          old.codeUnitAt(old.length - 1 - back) ==
              text.codeUnitAt(text.length - 1 - back)) {
        back++;
      }
      final int backStart = text.length - back;
      if (back > 0 &&
          backStart > 0 &&
          _isHighSurrogate(text.codeUnitAt(backStart - 1)) &&
          _isLowSurrogate(text.codeUnitAt(backStart))) {
        back--;
      }
      final String inserted = text.substring(front, text.length - back);
      final int room = kNameMaxUnits - (text.length - inserted.length);
      String kept = _cutUnits(inserted, room < 0 ? 0 : room);
      String result =
          text.substring(0, front) + kept + text.substring(text.length - back);
      int caret = front + kept.length;
      if (result.length > kNameMaxUnits) {
        // An old value already past the limit (set in code, not typed).
        result = _cutUnits(result, kNameMaxUnits);
        caret = caret < result.length ? caret : result.length;
      }
      return TextEditingValue(
        text: result,
        selection: TextSelection.collapsed(offset: caret),
      );
    }
    if (text == newValue.text) {
      return newValue;
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: base,
        extentOffset: extent,
        affinity: newValue.selection.affinity,
        isDirectional: newValue.selection.isDirectional,
      ),
    );
  }

  /// The first [units] code units of [value], backed off by one when the cut
  /// would fall between the halves of a surrogate pair.
  static String _cutUnits(String value, int units) {
    if (units >= value.length) {
      return value;
    }
    int end = units < 0 ? 0 : units;
    if (end > 0 &&
        _isHighSurrogate(value.codeUnitAt(end - 1)) &&
        _isLowSurrogate(value.codeUnitAt(end))) {
      end--;
    }
    return value.substring(0, end);
  }
}

/// The name dialog: one field with the name rules the server keeps
/// ([_NameInputFormatter]), Cancel, and Save. Saving with no name refuses:
/// the cue plays, the field shakes once (not under reduced motion) and the
/// red name-required line shows until the next edit. A valid save closes the
/// dialog with the trimmed name; Cancel, back or a tap outside close it with
/// null. [continues] words Save as Save and play, for a dialog a play button
/// opened. The keyboard's done action saves.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.initial,
    required this.continues,
    this.guestPhoto = false,
  });

  final String initial;
  final bool continues;

  /// Shows the guest's photo row (photo_controls.dart) under the field.
  final bool guestPhoto;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog>
    with SingleTickerProviderStateMixin {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  late final AnimationController _shake;
  late String _lastText = widget.initial;
  bool _required = false;

  @override
  void initState() {
    super.initState();
    _shake = AnimationController(vsync: this, duration: kNameShakeDuration);
    _controller.addListener(_onEdited);
  }

  @override
  void dispose() {
    _controller.removeListener(_onEdited);
    _controller.dispose();
    _shake.dispose();
    super.dispose();
  }

  /// The red line clears on an edit of the text, not on a caret move.
  void _onEdited() {
    final String text = _controller.text;
    if (text == _lastText) {
      return;
    }
    _lastText = text;
    if (_required) {
      setState(() {
        _required = false;
      });
    }
  }

  void _save() {
    final String name = _controller.text.trim();
    if (name.isEmpty) {
      FeedbackScope.of(context).play(FeedbackCue.invalidTap);
      setState(() {
        _required = true;
      });
      if (!MediaQuery.disableAnimationsOf(context)) {
        _shake.forward(from: 0);
      }
      return;
    }
    FeedbackScope.of(context).play(FeedbackCue.tap);
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations loc = AppLocalizations.of(context);
    final TextTheme textTheme = Theme.of(context).textTheme;
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: BorderSide(color: color, width: 2),
    );
    final Color edge = _required ? LudoColors.error : HomeColors.violet;
    final Widget field = Semantics(
      label: loc.homeNameFieldLabel,
      child: TextField(
        key: const Key('home-name-field'),
        controller: _controller,
        autofocus: true,
        textAlign: TextAlign.center,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        inputFormatters: const <TextInputFormatter>[_NameInputFormatter()],
        style: textTheme.titleMedium?.copyWith(
          color: HomeColors.night,
          fontWeight: FontWeight.w600,
        ),
        decoration: InputDecoration(
          hintText: loc.homeNameFieldLabel,
          hintStyle: textTheme.titleMedium?.copyWith(
            color: HomeColors.night.withValues(alpha: 0.62),
            fontWeight: FontWeight.w500,
          ),
          filled: true,
          fillColor: HomeColors.sheet,
          border: border(edge.withValues(alpha: _required ? 1 : 0.4)),
          enabledBorder: border(edge.withValues(alpha: _required ? 1 : 0.4)),
          focusedBorder: border(
            _required ? LudoColors.error : HomeColors.violet,
          ),
          prefixIcon: const Icon(Icons.person, color: HomeColors.violet),
        ),
      ),
    );
    return AlertDialog(
      key: const Key('home-name-dialog'),
      backgroundColor: HomeColors.sheet,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kHomeSheetRadius),
      ),
      title: Semantics(
        header: true,
        child: Text(
          loc.homeNameFieldLabel,
          textAlign: TextAlign.center,
          style: textTheme.titleLarge?.copyWith(
            color: HomeColors.night,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AnimatedBuilder(
              animation: _shake,
              builder: (BuildContext context, Widget? child) {
                final double v = _shake.value;
                final double dx = 6 * math.sin(v * math.pi * 4) * (1 - v);
                return Transform.translate(offset: Offset(dx, 0), child: child);
              },
              child: field,
            ),
            if (widget.guestPhoto) ...<Widget>[
              const SizedBox(height: kSpace3),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (
                  BuildContext context,
                  TextEditingValue value,
                  Widget? _,
                ) => DevicePhotoRow(name: value.text),
              ),
            ],
            if (_required)
              Padding(
                padding: const EdgeInsets.only(top: kSpace2),
                child: Row(
                  key: const Key('home-name-required'),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    const RefusalNoticeMark(size: 20),
                    const SizedBox(width: kSpace2),
                    Flexible(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          loc.homeNameRequired,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: LudoColors.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: <Widget>[
        TextButton(
          key: const Key('home-name-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            foregroundColor: HomeColors.night,
            minimumSize: const Size(48, 48),
          ),
          child: Text(loc.homeRenameCancel),
        ),
        HomeGoldFrame(
          radius: kHomeRadiusPill,
          tone: HomeTone.primary,
          child: ElevatedButton(
            key: const Key('home-name-save'),
            onPressed: _save,
            style: homeGoldButtonStyle(radius: kHomeRadiusPill).copyWith(
              padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
                EdgeInsets.fromLTRB(
                  kSpace4,
                  kSpace2,
                  kSpace4,
                  kSpace2 + kHomeButtonLip,
                ),
              ),
            ),
            child: Text(
              widget.continues ? loc.homeRenameSaveAndPlay : loc.homeRenameSave,
            ),
          ),
        ),
      ],
    );
  }
}

/// C-449 D1-D3: the one surface every Home notice renders in. A tinted card
/// with a leading info icon and a trailing close control, ink text at body
/// size. Directional padding and a plain [Row] mean it mirrors in Arabic
/// without any locale branch: the icon sits at the start edge, the close
/// control at the end edge. The text wraps at large text scales.
class _HomeNotice extends StatefulWidget {
  const _HomeNotice({
    required this.cardKey,
    required this.textKey,
    required this.text,
    required this.dismissLabel,
    required this.onDismiss,
    this.refusal = false,
  });

  /// A refusal (not joined, kicked) wears the red mark family of the code-ban
  /// notice; every other notice keeps the neutral mark.
  final bool refusal;
  final Key cardKey;
  final Key textKey;
  final String text;
  final String dismissLabel;
  final VoidCallback onDismiss;

  @override
  State<_HomeNotice> createState() => _HomeNoticeState();
}

class _HomeNoticeState extends State<_HomeNotice> {
  @override
  void initState() {
    super.initState();
    // At a large text scale the title block can fill the screen and push the
    // card below the fold, where the player cannot learn why they are here.
    // C-449 D1b: scroll only when some part of the card is outside the
    // viewport, by the least distance that shows all of it, and never by a
    // jump. A card that is already fully visible leaves the offset alone.
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealIfNeeded());
  }

  void _revealIfNeeded() {
    if (!mounted) {
      return;
    }
    final ScrollableState? scrollable = Scrollable.maybeOf(context);
    final RenderObject? object = context.findRenderObject();
    if (scrollable == null || object == null || !object.attached) {
      return;
    }
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      object,
    );
    if (viewport == null) {
      return;
    }
    final ScrollPosition position = scrollable.position;
    // Offsets at which the card's start edge sits on the viewport's start edge
    // and its end edge sits on the viewport's end edge. The card is fully
    // visible exactly when the current offset lies between the two.
    final double atStart = viewport.getOffsetToReveal(object, 0.0).offset;
    final double atEnd = viewport.getOffsetToReveal(object, 1.0).offset;
    const double slack = 0.5;
    final double pixels = position.pixels;
    final ScrollPositionAlignmentPolicy? policy;
    if (pixels > atStart + slack) {
      policy = ScrollPositionAlignmentPolicy.keepVisibleAtStart;
    } else if (pixels < atEnd - slack) {
      policy = ScrollPositionAlignmentPolicy.keepVisibleAtEnd;
    } else {
      policy = null;
    }
    if (policy == null) {
      return;
    }
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    position.ensureVisible(
      object,
      alignmentPolicy: policy,
      duration: reduce ? Duration.zero : const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Widget card = DecoratedBox(
      key: widget.cardKey,
      decoration: BoxDecoration(
        color: LudoColors.paperWashTop,
        borderRadius: BorderRadius.circular(kRadiusControl),
        border: widget.refusal
            ? Border.all(
                color: kRefusalNoticeFrame,
                width: kRefusalNoticeFrameWidth,
              )
            : Border.all(color: LudoColors.feltLight),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: kSpace3,
          top: kSpace1,
          bottom: kSpace1,
        ),
        child: Row(
          children: [
            if (widget.refusal)
              const RefusalNoticeMark()
            else
              const Icon(
                Icons.info_outline_rounded,
                color: LudoColors.ink,
                size: 24,
              ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: kSpace2),
                // C-449 D2b: announced when Home comes back.
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    widget.text,
                    key: widget.textKey,
                    textAlign: TextAlign.start,
                    style: textTheme.bodyMedium?.copyWith(
                      color: LudoColors.ink,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('home-notice-dismiss'),
              onPressed: widget.onDismiss,
              tooltip: widget.dismissLabel,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              color: LudoColors.ink,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
    if (disableAnimations) {
      return card;
    }
    // The notice fades in; it never pops. Layout is not animated so the
    // controls inside are in their final place on the first frame.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: card,
    );
  }
}

/// The title and the button stop growing at this text scale, as the update
/// card's do (C-339); the body keeps the system scale.
const double _kBannerLabelMaxScale = 1.5;

/// Section 40 rule 5: the card at the top of home while this app is below the
/// server's floor. It wears the game's own gold frame, the family of the home
/// buttons and the tagline, not a grey strip and not the red of a refusal: it
/// invites an update, it does not report a failure. An icon and words carry
/// the meaning, the frame only dresses it. The row is directional, so in
/// Arabic the icon sits at the right and the text reads from it. It plays no
/// cue (it is not a game event); it is a live region and is spoken once when it
/// appears.
class _HomeUpdateBanner extends StatefulWidget {
  const _HomeUpdateBanner({
    super.key,
    required this.title,
    required this.body,
    required this.buttonLabel,
    required this.onUpdate,
    this.buttonKey = const Key('home-update-banner-button'),
    this.dismissLabel,
    this.onDismiss,
  });

  final String title;
  final String body;
  final String buttonLabel;
  final VoidCallback onUpdate;
  final Key buttonKey;

  /// Section 40 rule 9: the soft notice can be closed; the required one
  /// (rule 5) cannot, and passes neither.
  final String? dismissLabel;
  final VoidCallback? onDismiss;

  @override
  State<_HomeUpdateBanner> createState() => _HomeUpdateBannerState();
}

class _HomeUpdateBannerState extends State<_HomeUpdateBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onShown());
  }

  /// Speaks the title once and, when the player had scrolled away before the
  /// banner appeared, brings it back into view without a jump.
  void _onShown() {
    if (!mounted) {
      return;
    }
    SemanticsService.sendAnnouncement(
      View.of(context),
      widget.title,
      Directionality.of(context),
    );
    final ScrollableState? scrollable = Scrollable.maybeOf(context);
    if (scrollable != null && scrollable.position.pixels > 0.5) {
      Scrollable.ensureVisible(
        context,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// The optional notice: a compact row in the same gold frame. Icon, one
  /// short title, one line of body, the Update action under them and the 48 dp
  /// close at the end edge. It is news, so it stays small enough that Create
  /// and Join keep their place on a short screen.
  Widget _compactCard(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    return HomeGoldFrame(
      tone: HomeTone.card,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          kSpace3,
          kSpace1,
          kSpace1,
          kSpace1,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.only(top: kSpace3),
              child: ExcludeSemantics(
                child: Icon(
                  Icons.system_update_rounded,
                  color: LudoColors.ink,
                  size: 24,
                ),
              ),
            ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Semantics(
                liveRegion: true,
                container: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const SizedBox(height: kSpace2),
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: _kBannerLabelMaxScale,
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.start,
                        style: textTheme.titleSmall?.copyWith(
                          color: LudoColors.ink,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      widget.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.start,
                      style: textTheme.bodySmall?.copyWith(
                        color: LudoColors.ink,
                        height: 1.3,
                      ),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: _kBannerLabelMaxScale,
                        child: ElevatedButton(
                          key: widget.buttonKey,
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: kSpace4,
                            ),
                          ),
                          onPressed: widget.onUpdate,
                          child: Text(
                            widget.buttonLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              key: const Key('home-soft-update-banner-close'),
              tooltip: widget.dismissLabel,
              onPressed: widget.onDismiss,
              color: LudoColors.ink,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.close_rounded, size: 22),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Widget card = widget.onDismiss != null
        ? _compactCard(context)
        : _fullCard(textTheme);
    if (MediaQuery.disableAnimationsOf(context)) {
      return card;
    }
    // Fades in; it never pops. The slot above grows to hold it.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: card,
    );
  }

  /// The required notice, the hard floor: full size, no close.
  Widget _fullCard(TextTheme textTheme) {
    return HomeGoldFrame(
      tone: HomeTone.card,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          kSpace4,
          kSpace3,
          kSpace4,
          kSpace3,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.system_update_rounded,
                    color: LudoColors.ink,
                    size: 28,
                  ),
                ),
                const SizedBox(width: kSpace3),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    container: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        MediaQuery.withClampedTextScaling(
                          maxScaleFactor: _kBannerLabelMaxScale,
                          child: Text(
                            widget.title,
                            textAlign: TextAlign.start,
                            style: textTheme.titleMedium?.copyWith(
                              color: LudoColors.ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: kSpace1),
                        Text(
                          widget.body,
                          textAlign: TextAlign.start,
                          style: textTheme.bodyMedium?.copyWith(
                            color: LudoColors.ink,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.onDismiss != null)
                  IconButton(
                    key: const Key('home-soft-update-banner-close'),
                    tooltip: widget.dismissLabel,
                    onPressed: widget.onDismiss,
                    color: LudoColors.ink,
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close_rounded, size: 22),
                  ),
              ],
            ),
            const SizedBox(height: kSpace3),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: _kBannerLabelMaxScale,
              child: ElevatedButton(
                key: widget.buttonKey,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: widget.onUpdate,
                child: Text(widget.buttonLabel, textAlign: TextAlign.center),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Order 782: the card at the top of home while the server is in maintenance.
/// The update card's family (the game's gold frame, an icon and words, never a
/// grey strip or the red of a refusal), without its button: there is nothing
/// to press, new games simply wait. A live region, spoken once when it
/// appears. It plays no cue.
class _HomeMaintenanceBanner extends StatefulWidget {
  const _HomeMaintenanceBanner({
    super.key,
    required this.title,
    required this.body,
    this.dense = false,
  });

  final String title;
  final String body;

  /// Set while the announcement card is also up: tighter padding and a
  /// smaller body, same words.
  final bool dense;

  @override
  State<_HomeMaintenanceBanner> createState() => _HomeMaintenanceBannerState();
}

class _HomeMaintenanceBannerState extends State<_HomeMaintenanceBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _onShown());
  }

  void _onShown() {
    if (!mounted) {
      return;
    }
    SemanticsService.sendAnnouncement(
      View.of(context),
      widget.title,
      Directionality.of(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Widget card = HomeGoldFrame(
      tone: HomeTone.card,
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          kSpace4,
          widget.dense ? kSpace2 : kSpace3,
          kSpace4,
          widget.dense ? kSpace2 : kSpace3,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: ExcludeSemantics(
                child: Icon(
                  Icons.build_circle_rounded,
                  color: LudoColors.ink,
                  size: 28,
                ),
              ),
            ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Semantics(
                liveRegion: true,
                container: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    MediaQuery.withClampedTextScaling(
                      maxScaleFactor: _kBannerLabelMaxScale,
                      child: Text(
                        widget.title,
                        key: const Key('home-maintenance-title'),
                        textAlign: TextAlign.start,
                        style: textTheme.titleMedium?.copyWith(
                          color: LudoColors.ink,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    SizedBox(height: widget.dense ? 0 : kSpace1),
                    Text(
                      widget.body,
                      key: const Key('home-maintenance-body'),
                      textAlign: TextAlign.start,
                      style:
                          (widget.dense
                                  ? textTheme.bodySmall
                                  : textTheme.bodyMedium)
                              ?.copyWith(color: LudoColors.ink, height: 1.3),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      return card;
    }
    // Fades in; it never pops. The slot above grows to hold it.
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: card,
    );
  }
}

/// Order 782: the server's announcement on home. The text is the one for the
/// app's language and reads in that language's direction; the close sits at
/// the end edge and is 48 dp. Not a grey card: the update card's gold frame.
class _HomeAnnouncement extends StatelessWidget {
  const _HomeAnnouncement({
    super.key,
    required this.announcement,
    required this.closeLabel,
    required this.onClose,
    this.dense = false,
  });

  /// Set while the maintenance banner is also up: no vertical padding around
  /// the 48 dp close, so the pair is as short as its targets allow.
  final bool dense;
  final AppNoticeAnnouncement announcement;
  final String closeLabel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final bool arabic = Localizations.localeOf(context).languageCode == 'ar';
    final String text = arabic ? announcement.ar : announcement.en;
    final Widget card = HomeGoldFrame(
      tone: HomeTone.card,
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          kSpace4,
          dense ? 0 : kSpace1,
          kSpace1,
          dense ? 0 : kSpace1,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            const ExcludeSemantics(
              child: Icon(
                Icons.campaign_rounded,
                color: LudoColors.ink,
                size: 28,
              ),
            ),
            const SizedBox(width: kSpace3),
            Expanded(
              child: Directionality(
                textDirection: arabic ? TextDirection.rtl : TextDirection.ltr,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: kSpace2),
                  child: Text(
                    text,
                    key: const Key('home-announcement-text'),
                    textAlign: TextAlign.start,
                    style: textTheme.bodyMedium?.copyWith(
                      color: LudoColors.ink,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('home-announcement-close'),
              onPressed: onClose,
              tooltip: closeLabel,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              color: LudoColors.ink,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      return card;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: card,
    );
  }
}
