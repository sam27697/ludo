// The feedback service: one place that turns a game event into a felt cue
// on three channels (doctrine P2, work/ludo/orders/C-225-feedback.md).
//
// [cuesForFrame] is the pure derivation from the wire (docs/PROTOCOL.md
// section 5) to the fixed vocabulary of [FeedbackCue]. It never imports
// anything from Flutter beyond `foundation` and never touches a platform
// channel, a clock or a file, so it is provable with plain frames in and a
// list of cues out. [FeedbackService] is the seam a screen calls `play` on;
// [PlatformFeedbackService] is the only implementation that actually
// vibrates or makes a sound, through the `app.fayad.ludo/feedback` method
// channel MainActivity.kt answers. [NoopFeedbackService] is what
// [FeedbackScope.of] hands back to a widget tree that never wired one in,
// so existing screen tests that build a bare `GameScreen` keep working.
//
// Wiring this service into the screens (order 236) and the sound menu
// (C-523, X301, lib/src/sound_toggle.dart) both build on the instrument this
// file provides. X301 adds the background music switch and the `music` call
// on the same channel.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag_log.dart';
import 'net/frame.dart';
import 'phrase_sounds.dart';

/// The fixed vocabulary of felt game events, doctrine section 3 and
/// C-225. Stable names; [FeedbackCueId.id] gives the wire id tests and the
/// platform channel key on.
enum FeedbackCue {
  yourTurn,
  canMove,
  noMove,
  step,
  capturedOther,
  capturedMe,
  home,
  win,
  gameOver,
  invalidTap,
  tap,

  /// Another seat's die landing, or my own roll that owes another throw
  /// and has nothing to move yet. Sound only. C-468 D4, D6.
  dieLand,

  /// The captured seat hears this after the gloat appears. Sound only.
  /// C-468 D5, D6.
  gloat,

  /// A capture between two other seats, heard softly by everyone else at
  /// the table, a spectator included. Sound only. C-588 D1, D2.
  captureSeen,

  /// A friend sitting down in the lobby I am waiting in. Haptic and sound,
  /// each behind its own switch. C-599 D1.
  friendJoined,

  /// X250: another player asks me to hear their voice, played when the ask
  /// sheet appears. Two soft low knocks and three even short taps. Haptic and
  /// sound.
  voiceAsk,

  /// X250: a listener accepted my voice. Two round rising tones and a short
  /// tap then a longer firm tap. Haptic and sound.
  voiceAccepted,

  /// X250: a listener declined my voice. One short buzz, haptic only, so a
  /// decline is never loud at the table (DESIGN-X250 section 8).
  voiceDeclined,

  /// X250: my microphone opened. A quick rising blip and one medium tick.
  voiceOn,

  /// X250: my microphone closed. A quick falling blip and two very short
  /// taps.
  voiceOff,

  /// A token of mine leaves its yard onto square 0. Haptic and sound, each
  /// behind its own switch. X-A11Y-1.
  enter,

  /// My die landed on a six (live roll, not a dead roll). Haptic and sound,
  /// each behind its own switch. X-A11Y-1.
  six,

  /// My turn timer is running low. Haptic and sound, each behind its own
  /// switch. X-A11Y-1.
  timerLow,

  /// A guest is waiting at the door of my room (host only). Three knuckle
  /// raps and two firm taps. Haptic and sound, each behind its own switch.
  /// X-A11Y-1.
  knock,

  /// A guest asks the host to start the game. A light rising three-note
  /// chime and a short run of taps. Haptic and sound, each behind its own
  /// switch. X-A11Y-1.
  startAsked,

  /// My typed chat line was blocked, or I am muted. A muted falling pair and
  /// two even taps. Haptic and sound, each behind its own switch. X-A11Y-1.
  chatRefused,
}

/// C-225's wire ids, one per [FeedbackCue], exactly as the Kotlin side and
/// the sound file names key on. A lookup table rather than a switch: these
/// are protocol identifiers, the same class of string as a `Frame.type`,
/// never player-visible text.
const Map<FeedbackCue, String> _cueIds = <FeedbackCue, String>{
  FeedbackCue.yourTurn: 'your_turn',
  FeedbackCue.canMove: 'can_move',
  FeedbackCue.noMove: 'no_move',
  FeedbackCue.step: 'step',
  FeedbackCue.capturedOther: 'captured_other',
  FeedbackCue.capturedMe: 'captured_me',
  FeedbackCue.home: 'home',
  FeedbackCue.win: 'win',
  FeedbackCue.gameOver: 'game_over',
  FeedbackCue.invalidTap: 'invalid_tap',
  FeedbackCue.tap: 'tap',
  FeedbackCue.dieLand: 'die_land',
  FeedbackCue.gloat: 'gloat',
  FeedbackCue.captureSeen: 'capture_seen',
  FeedbackCue.friendJoined: 'friend_joined',
  FeedbackCue.voiceAsk: 'voice_ask',
  FeedbackCue.voiceAccepted: 'voice_accepted',
  FeedbackCue.voiceDeclined: 'voice_declined',
  FeedbackCue.voiceOn: 'voice_on',
  FeedbackCue.voiceOff: 'voice_off',
  FeedbackCue.enter: 'enter',
  FeedbackCue.six: 'six',
  FeedbackCue.timerLow: 'timer_low',
  FeedbackCue.knock: 'knock',
  FeedbackCue.startAsked: 'start_asked',
  FeedbackCue.chatRefused: 'chat_refused',
};

extension FeedbackCueId on FeedbackCue {
  String get id => _cueIds[this]!;
}

/// `data[key]` from a frame's `d`, when present and an `int`; null on a
/// missing field, a null field or a field of any other type. A frame this
/// permissive about never throws is a frame [cuesForFrame] can read without
/// a `try`.
int? _intAt(Map<String, Object?> data, String key) {
  final Object? value = data[key];
  return value is int ? value : null;
}

/// `data[key]` as a `List`, when present and a `List` of any element type;
/// null otherwise. JSON decoding hands back `List<dynamic>`, so the check
/// is on `List`, not `List<Object?>`.
List<Object?>? _listAt(Map<String, Object?> data, String key) {
  final Object? value = data[key];
  return value is List ? value.cast<Object?>() : null;
}

/// True when some entry of [captured] (`moved`'s `{"seat":int,"token":int}`
/// list) names [seat]. An entry that is not a map, or whose `seat` is
/// missing, is simply not a match; it does not invalidate the rest of the
/// list. A `seat` present but not an `int` is caught earlier, by
/// [_capturedHasMistypedSeat], and never reaches this function.
bool _capturedIncludesSeat(List<Object?> captured, int seat) {
  for (final Object? entry in captured) {
    if (entry is Map) {
      final Object? entrySeat = entry['seat'];
      if (entrySeat is int && entrySeat == seat) {
        return true;
      }
    }
  }
  return false;
}

/// True when [captured] holds an entry whose `seat` field is present but
/// not an `int`. PROTOCOL 12.2's captured entries are always
/// `{"seat":int,"token":int}`; a `seat` of the wrong type makes the whole
/// entry, and so the whole frame, untrustworthy (C-225's catch-all row: "a
/// field missing or of the wrong type -> []"), rather than something
/// [_capturedIncludesSeat] should silently skip past.
bool _capturedHasMistypedSeat(List<Object?> captured) {
  for (final Object? entry in captured) {
    if (entry is Map && entry.containsKey('seat') && entry['seat'] is! int) {
      return true;
    }
  }
  return false;
}

/// C-225's `moved` row, amended by C-259 rule 1: the frame itself plays no
/// step any more -- the board plays one `FeedbackCue.step` per square as
/// the drawn token actually arrives there (`game_screen.dart`'s
/// `onTokenStep`), not in one burst the instant this frame lands. Isolated
/// from [cuesForFrame] because it is the one frame type with two
/// independent branches (my move, someone else's) and an ordered list of
/// cues rather than at most one.
List<FeedbackCue> _cuesForMoved(Map<String, Object?> data, int? mySeat) {
  final int? seat = _intAt(data, 'seat');
  if (seat == null) {
    return const <FeedbackCue>[];
  }
  // PROTOCOL 12.2: `captured` is always sent, empty when there is none.
  // Absent entirely, or present but not a list, is the wrong shape and
  // means the whole frame, not just the capture cue, is untrustworthy.
  final List<Object?>? captured = _listAt(data, 'captured');
  if (captured == null) {
    return const <FeedbackCue>[];
  }
  if (seat == mySeat) {
    final int? from = _intAt(data, 'from');
    final int? to = _intAt(data, 'to');
    if (from == null || to == null) {
      return const <FeedbackCue>[];
    }
    final List<FeedbackCue> cues = <FeedbackCue>[];
    if (captured.isNotEmpty) {
      cues.add(FeedbackCue.capturedOther);
    }
    if (to == 57) {
      cues.add(FeedbackCue.home);
    }
    return cues;
  }
  if (_capturedHasMistypedSeat(captured)) {
    return const <FeedbackCue>[];
  }
  // C-588 D2: a capture between two other seats is heard by everyone else,
  // a spectator (null seat) included. No haptic travels with it.
  if (mySeat != null && _capturedIncludesSeat(captured, mySeat)) {
    return const <FeedbackCue>[FeedbackCue.capturedMe];
  }
  return captured.isEmpty
      ? const <FeedbackCue>[]
      : const <FeedbackCue>[FeedbackCue.captureSeen];
}

/// C-225: the wire, one [Frame] at a time, to the cues it means for the
/// seat sitting at [mySeat]. Pure, total and silent on anything it does not
/// recognise: an unknown `type`, a missing or mistyped field, `turn_passed`
/// (its `noMove` already travelled with the `rolled` that caused it), a
/// null [mySeat] (except a capture, below), and another seat's routine move
/// (doctrine section 3's last line, "never fire haptics for other players'
/// routine moves") all answer `[]`, never an exception. A capture between
/// two other seats answers [FeedbackCue.captureSeen], also for a null
/// [mySeat] (C-588 D2).
List<FeedbackCue> cuesForFrame(Frame frame, {required int? mySeat}) {
  final Map<String, Object?> data = frame.data;
  if (mySeat == null) {
    return frame.type == 'moved'
        ? _cuesForMoved(data, null)
        : const <FeedbackCue>[];
  }
  switch (frame.type) {
    case 'turn':
      return _intAt(data, 'seat') == mySeat
          ? const <FeedbackCue>[FeedbackCue.yourTurn]
          : const <FeedbackCue>[];
    case 'rolled':
      if (_intAt(data, 'seat') != mySeat) {
        return const <FeedbackCue>[];
      }
      final List<Object?>? legal = _listAt(data, 'legal');
      if (legal == null) {
        return const <FeedbackCue>[];
      }
      return legal.isEmpty
          ? const <FeedbackCue>[FeedbackCue.noMove]
          : const <FeedbackCue>[FeedbackCue.canMove];
    case 'moved':
      return _cuesForMoved(data, mySeat);
    case 'player_joined':
      // C-599 D3: another seat sitting down. Its own seat, a missing or
      // mistyped seat answer nothing.
      final int? joined = _intAt(data, 'seat');
      return joined != null && joined != mySeat
          ? const <FeedbackCue>[FeedbackCue.friendJoined]
          : const <FeedbackCue>[];
    case 'game_over':
      final int? winner = _intAt(data, 'winner');
      if (winner == null) {
        return const <FeedbackCue>[];
      }
      return winner == mySeat
          ? const <FeedbackCue>[FeedbackCue.win]
          : const <FeedbackCue>[FeedbackCue.gameOver];
    default:
      return const <FeedbackCue>[];
  }
}

/// The seam a screen plays a cue on. [play] never throws and never awaits
/// the platform: a screen calls it from an animation callback, not from an
/// `async` chain it has to keep alive.
abstract class FeedbackService {
  void play(FeedbackCue cue);
}

/// The service a widget tree gets when no [FeedbackScope] is above it, so
/// screen tests that build a bare `GameScreen` keep working (C-225).
class NoopFeedbackService implements FeedbackService {
  const NoopFeedbackService();

  @override
  void play(FeedbackCue cue) {}
}

/// X301: the compile-time kill switch for background music. A build made
/// with `--dart-define=LUDO_MUSIC=false` never asks the platform to play
/// music and hides the Music row of the sound menu; every other build has
/// music available. A compile-time constant rather than a server flag: it
/// needs no network, cannot flip mid-game, and a store build that must ship
/// silent is one build argument away.
const bool kMusicAvailable = bool.fromEnvironment(
  'LUDO_MUSIC',
  defaultValue: true,
);

/// The in-app switches, one per channel (doctrine P9: "haptics and sound
/// each have an in-app toggle and follow the system settings"), plus X301's
/// background music. The system settings themselves are honoured on the
/// Android side, in `haptic`, `sound` and `music`; this class only carries
/// the player's own switches. The sound menu (lib/src/sound_toggle.dart)
/// flips each one alone or all of them together through [muted].
///
/// [load] reads the persisted value and future writes through the setters
/// persist back; [forTest] never touches a platform channel, so a widget
/// test can build one synchronously.
class FeedbackSettings extends ChangeNotifier {
  FeedbackSettings._(
    this._haptics,
    this._sound,
    this._music,
    this._persist, {
    required this.musicAvailable,
  });

  /// A settings object that never reads or writes SharedPreferences, for
  /// widget and unit tests. Music starts off here, so the placeholder the
  /// app shows before [load] returns never starts the track, and a test that
  /// never names music keeps the two-channel meaning of [muted].
  factory FeedbackSettings.forTest({
    bool haptics = true,
    bool sound = true,
    bool music = false,
    bool musicAvailable = true,
  }) {
    return FeedbackSettings._(
      haptics,
      sound,
      music,
      false,
      musicAvailable: musicAvailable,
    );
  }

  static const String _hapticsKey = 'feedback.haptics';
  static const String _soundKey = 'feedback.sound';
  static const String _musicKey = 'feedback.music';

  /// X301: written with every change made on a loaded instance. Its presence
  /// tells [load] that each key was set on purpose by the sound menu, so a
  /// half-on store is read as it stands instead of through the C-523 D8
  /// migration meant for stores the old settings sheet left behind.
  static const String _splitKey = 'feedback.split';

  /// X317: the channels that were on when Mute all was pressed, by name.
  /// Absent when there is nothing to give back.
  static const String _beforeMuteKey = 'feedback.beforeMute';
  static const String _hapticsName = 'haptics';
  static const String _soundName = 'sound';
  static const String _musicName = 'music';

  bool _haptics;
  bool _sound;
  bool _music;
  final bool _persist;
  Set<String> _beforeMute = <String>{};

  /// False in a build made with the music kill switch ([kMusicAvailable]):
  /// [musicPlays] is then always false and the sound menu has no Music row.
  final bool musicAvailable;

  bool get haptics => _haptics;

  set haptics(bool value) {
    _haptics = value;
    _beforeMute.clear();
    notifyListeners();
    _persistAll();
  }

  bool get sound => _sound;

  set sound(bool value) {
    _sound = value;
    _beforeMute.clear();
    notifyListeners();
    _persistAll();
  }

  /// The player's Music switch, as stored. [musicPlays] is what the platform
  /// is asked for.
  bool get music => _music;

  set music(bool value) {
    _music = value;
    _beforeMute.clear();
    notifyListeners();
    _persistAll();
  }

  /// True when the player wants music and this build allows it.
  bool get musicPlays => musicAvailable && _music;

  /// True when every channel the player can hear or feel is off, the one
  /// state the speaker button shows crossed out (C-523 D8, X301).
  bool get muted => !_haptics && !_sound && !musicPlays;

  /// Every channel together, one notification, every key written. Muting
  /// remembers which channels were on and unmuting turns exactly those back
  /// on, or all of them when that would leave the player still muted.
  set muted(bool value) {
    if (value) {
      // A second mute must not replace the mix with silence.
      if (!muted) {
        _beforeMute = <String>{
          if (_haptics) _hapticsName,
          if (_sound) _soundName,
          if (_music) _musicName,
        };
      }
      _haptics = false;
      _sound = false;
      _music = false;
    } else {
      _haptics = _beforeMute.contains(_hapticsName);
      _sound = _beforeMute.contains(_soundName);
      _music = _beforeMute.contains(_musicName);
      if (muted) {
        _haptics = true;
        _sound = true;
        _music = true;
      }
      _beforeMute.clear();
    }
    notifyListeners();
    _persistAll();
  }

  void _persistAll() {
    if (!_persist) {
      return;
    }
    unawaited(
      _writeAll(<String, bool>{
        _hapticsKey: _haptics,
        _soundKey: _sound,
        _musicKey: _music,
        _splitKey: true,
      }, _beforeMute.toList()),
    );
  }

  static Future<void> _writeAll(
    Map<String, bool> values,
    List<String> beforeMute,
  ) async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    for (final MapEntry<String, bool> entry in values.entries) {
      await prefs.setBool(entry.key, entry.value);
    }
    if (beforeMute.isEmpty) {
      await prefs.remove(_beforeMuteKey);
    } else {
      await prefs.setStringList(_beforeMuteKey, beforeMute);
    }
  }

  /// Reads `feedback.haptics`, `feedback.sound` and `feedback.music`; an
  /// absent key reads as on, matching the "on by default" the doctrine's
  /// toggles start from. Nothing is written back here.
  ///
  /// A store the sound menu wrote (`feedback.split` set) is read key by key.
  /// An older store keeps the C-523 D8 migration: both stored false starts
  /// muted, music included; one stored false and the other not starts with
  /// every channel on.
  static Future<FeedbackSettings> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_splitKey) ?? false) {
      return FeedbackSettings._(
        prefs.getBool(_hapticsKey) ?? true,
        prefs.getBool(_soundKey) ?? true,
        prefs.getBool(_musicKey) ?? true,
        true,
        musicAvailable: kMusicAvailable,
      ).._beforeMute = <String>{...?prefs.getStringList(_beforeMuteKey)};
    }
    final bool muted =
        prefs.getBool(_hapticsKey) == false &&
        prefs.getBool(_soundKey) == false;
    return FeedbackSettings._(
      !muted,
      !muted,
      !muted,
      true,
      musicAvailable: kMusicAvailable,
    );
  }
}

/// C-225's platform-backed [FeedbackService]: a `play` turns into up to two
/// invocations (`haptic`, `sound`) of the `app.fayad.ludo/feedback` method
/// channel that MainActivity.kt answers, each gated on the matching
/// in-app switch in [settings]. `invalidTap` and `tap` have no sound
/// (doctrine section 3's table: none, and C-422 D1). `dieLand`, `gloat` and
/// `captureSeen` have no haptic (C-468 D6, C-588 D1); both still call `sound`, gated on the sound
/// switch, and neither is throttled. `step` is throttled independently
/// per channel to at most one call per [_stepThrottle]; a `step` inside
/// the window is dropped, not queued, so a fast run of squares does not
/// pile up buzzes behind the animation.
///
/// A `PlatformException` or `MissingPluginException` out of either
/// invocation (a device with no vibrator, a stub engine under test, a
/// channel with nothing listening) is caught here and never reaches the
/// player: every occurrence counts in [failedCalls], and the first one
/// per instance is named once as a W line of the diagnostic log
/// (lib/src/diag_log.dart) so a developer sees it without a logcat flooded by every later cue on the same unsupported
/// device.
class PlatformFeedbackService implements FeedbackService, PhraseSoundPlayer {
  PlatformFeedbackService(this.settings, [MethodChannel? channel])
    : _channel = channel ?? const MethodChannel('app.fayad.ludo/feedback') {
    // Picks up where the previous owner left the platform, so a newer
    // service that wants music off still stops a track the older one began.
    _musicSent = _musicOwner?._musicSent;
    _musicOwner = this;
    settings.addListener(_syncMusic);
    _syncMusic();
  }

  /// X301: the one service allowed to tell the platform about music. The app
  /// builds a placeholder service, then a second one once the stored
  /// settings load, and disposes the first after the second exists; only
  /// the newest may start or stop the track, so the old one's dispose never
  /// silences the new one's music.
  static PlatformFeedbackService? _musicOwner;

  /// What this service last asked the platform for; null before the first
  /// ask. The platform starts with music off, so nothing is sent until the
  /// settings want it on.
  bool? _musicSent;

  static const Duration _stepThrottle = Duration(milliseconds: 60);

  final FeedbackSettings settings;
  final MethodChannel _channel;

  /// Every failed platform call, haptic or sound, counted so a test can
  /// assert a device without a vibrator still finished the game.
  int failedCalls = 0;

  bool _reportedFailure = false;

  // A step that plays closes its channel's gate and starts a [_stepThrottle]
  // timer that reopens it; a step arriving while the gate is closed is
  // dropped, not queued. A `Timer`, not `DateTime.now()`, so the gate obeys
  // whatever clock the caller runs on (including `fake_async` in tests).
  bool _stepHapticGateOpen = true;
  bool _stepSoundGateOpen = true;
  Timer? _stepHapticTimer;
  Timer? _stepSoundTimer;

  @override
  void play(FeedbackCue cue) {
    // C-468 D6: sound only, the same shape as the sound exclusion for
    // invalidTap and tap below.
    if (settings.haptics &&
        cue != FeedbackCue.dieLand &&
        cue != FeedbackCue.gloat &&
        cue != FeedbackCue.captureSeen &&
        _admitStep(cue, isHaptic: true)) {
      unawaited(_invoke('haptic', cue));
    }
    if (settings.sound &&
        cue != FeedbackCue.invalidTap &&
        cue != FeedbackCue.tap &&
        cue != FeedbackCue.voiceDeclined &&
        _admitStep(cue, isHaptic: false)) {
      unawaited(_invoke('sound', cue));
    }
  }

  /// X251: one quick-chat bite, on the sound channel only and only while the
  /// sound switch is on.
  @override
  void playPhrase(String soundId) {
    if (!settings.sound) {
      return;
    }
    unawaited(_invokeSound(soundId));
  }

  Future<void> _invokeSound(String id) async {
    try {
      await _channel.invokeMethod<void>('sound', <String, Object?>{'id': id});
    } on PlatformException catch (error) {
      _recordFailure('sound', error);
    } on MissingPluginException catch (error) {
      _recordFailure('sound', error);
    }
  }

  /// True when [cue] may play on this channel now. Only `step` is ever
  /// throttled; every other cue always passes.
  bool _admitStep(FeedbackCue cue, {required bool isHaptic}) {
    if (cue != FeedbackCue.step) {
      return true;
    }
    if (isHaptic) {
      if (!_stepHapticGateOpen) {
        return false;
      }
      _stepHapticGateOpen = false;
      _stepHapticTimer = Timer(_stepThrottle, () {
        _stepHapticGateOpen = true;
      });
    } else {
      if (!_stepSoundGateOpen) {
        return false;
      }
      _stepSoundGateOpen = false;
      _stepSoundTimer = Timer(_stepThrottle, () {
        _stepSoundGateOpen = true;
      });
    }
    return true;
  }

  /// Cancels the pending step-throttle timers. Call when this service is no
  /// longer wired to a widget tree, so a dangling `Timer` never fires after
  /// the screen it fed is gone.
  void dispose() {
    _stepHapticTimer?.cancel();
    _stepSoundTimer?.cancel();
    settings.removeListener(_syncMusic);
    if (identical(_musicOwner, this)) {
      _musicOwner = null;
      if (_musicSent ?? false) {
        _musicSent = false;
        unawaited(_invokeMusic(false));
      }
    }
  }

  /// X301: asks the platform to play or stop the ambient track whenever
  /// [FeedbackSettings.musicPlays] changes. The platform side adds what Dart
  /// cannot see: the app in the background, the ringer on silent or
  /// vibrate, another app already playing music, and this app's microphone
  /// open (MainActivity.kt, AmbientMusic.kt).
  void _syncMusic() {
    if (!identical(_musicOwner, this)) {
      return;
    }
    final bool wanted = settings.musicPlays;
    if (_musicSent == null && !wanted) {
      return;
    }
    if (_musicSent == wanted) {
      return;
    }
    _musicSent = wanted;
    diagD('music', 'wanted', <String, Object?>{'on': wanted});
    unawaited(_invokeMusic(wanted));
  }

  Future<void> _invokeMusic(bool on) async {
    try {
      await _channel.invokeMethod<void>('music', <String, Object?>{'on': on});
    } on PlatformException catch (error) {
      _recordFailure('music', error);
    } on MissingPluginException catch (error) {
      _recordFailure('music', error);
    }
  }

  Future<void> _invoke(String method, FeedbackCue cue) async {
    try {
      await _channel.invokeMethod<void>(method, <String, Object?>{
        'id': cue.id,
      });
    } on PlatformException catch (error) {
      _recordFailure(method, error);
    } on MissingPluginException catch (error) {
      _recordFailure(method, error);
    }
  }

  void _recordFailure(String method, Object error) {
    failedCalls++;
    if (!_reportedFailure) {
      _reportedFailure = true;
      diagW('feedback', 'call_failed_once', <String, Object?>{
        'method': method,
        ...diagError(error),
      });
    }
  }
}

/// Carries a [FeedbackSettings] and the [FeedbackService] built from it
/// down a widget tree. [of] is the read side: a screen below a
/// [FeedbackScope] gets the real service, a screen built without one (a
/// bare widget test) gets a [NoopFeedbackService], never a null check the
/// caller has to write.
class FeedbackScope extends InheritedNotifier<FeedbackSettings> {
  const FeedbackScope({
    super.key,
    required FeedbackSettings settings,
    required this.service,
    required super.child,
  }) : super(notifier: settings);

  final FeedbackService service;

  static FeedbackService of(BuildContext context) {
    final FeedbackScope? scope = context
        .dependOnInheritedWidgetOfExactType<FeedbackScope>();
    return scope?.service ?? const NoopFeedbackService();
  }

  /// The read side for a settings screen: the scope's own
  /// [FeedbackSettings], so a switch built below a [FeedbackScope] can show
  /// and flip it. A widget tree with no scope above it (a bare widget test)
  /// gets [FeedbackSettings.forTest], the same fallback idea as [of].
  static FeedbackSettings settingsOf(BuildContext context) {
    final FeedbackScope? scope = context
        .dependOnInheritedWidgetOfExactType<FeedbackScope>();
    return scope?.notifier ?? FeedbackSettings.forTest();
  }
}

/// The game-effect haptics that have no [FeedbackCue] of their own: the six
/// flare behind my own die and the last three seconds of my own turn timer.
/// They live here so this file stays the only one that touches
/// [HapticFeedback] (C-422 D2).
enum EffectHaptic {
  /// A light tap as my own die lands on a live six.
  sixFlare,

  /// A selection click on each of the last three seconds of my own turn.
  timerTick,
}

/// Plays [kind] when a [FeedbackScope] sits above [context] and its haptics
/// switch is on. A tree with no scope (a bare widget test) stays silent, the
/// same as [NoopFeedbackService]. Reads the scope without registering a
/// dependency, so it is safe from update hooks and callbacks. Flutter's
/// haptics honour the system haptic setting on Android.
void playEffectHaptic(BuildContext context, EffectHaptic kind) {
  final FeedbackScope? scope = context
      .getInheritedWidgetOfExactType<FeedbackScope>();
  if (scope == null || !(scope.notifier?.haptics ?? false)) {
    return;
  }
  final Future<void> Function() haptic = switch (kind) {
    EffectHaptic.sixFlare => HapticFeedback.lightImpact,
    EffectHaptic.timerTick => HapticFeedback.selectionClick,
  };
  unawaited(_playEffectHaptic(haptic));
}

Future<void> _playEffectHaptic(Future<void> Function() haptic) async {
  try {
    await haptic();
  } on PlatformException catch (_) {
    // A device or engine with no haptics stays quiet.
  } on MissingPluginException catch (_) {
    // A device or engine with no haptics stays quiet.
  }
}
