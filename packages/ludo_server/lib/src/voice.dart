// docs/PROTOCOL.md section 46: in-room voice consent, mute, mic ownership,
// per-seat signalling rate limits, per-game reports and the VOICE_ENABLED flag.
//
// All voice state lives inside one Room and is dropped when that room is
// reaped. Nothing here touches disk, sockets or a wall clock, and nothing here
// ever stores or logs SDP or ICE payloads.

import 'client_build.dart' show kVoiceMinBuild;
import 'room.dart';
import 'voice_ice.dart' show voiceIceWindow, voiceIceWindowLimit;

/// Section 46.4 rule 4: how long a seat's socket may stay disconnected before
/// the one-second sweep clears its `mic_on` flag.
const Duration voiceMicGrace = Duration(milliseconds: 10000);

/// Section 46.4 rule 5: maximum UTF-8 byte length of one `voice_sig` payload.
const int voiceSigMaxPayloadBytes = 4096;

/// Section 46.4 rule 5: sliding window length for `voice_sig` per seat token.
const Duration voiceSigWindow = Duration(milliseconds: 10000);

/// Section 46.4 rule 5: maximum admitted `voice_sig` messages per seat token
/// inside [voiceSigWindow].
const int voiceSigWindowLimit = 60;

/// Section 46.2: the allowed `kind` strings on `voice_sig`, case-sensitive.
const Set<String> voiceSigKinds = <String>{'offer', 'answer', 'ice'};

/// Section 46.1 item 1: parses the `VOICE_ENABLED` environment variable.
/// Absent, empty, `0` or `false` (case-insensitive after trimming) returns
/// false. `1` or `true` returns true. Any other non-empty value throws a
/// [FormatException] naming `VOICE_ENABLED` so `bin/server.dart` refuses to
/// start before opening the port.
bool parseVoiceEnabled(String? raw) {
  if (raw == null) {
    return false;
  }
  final String trimmed = raw.trim().toLowerCase();
  if (trimmed.isEmpty || trimmed == '0' || trimmed == 'false') {
    return false;
  }
  if (trimmed == '1' || trimmed == 'true') {
    return true;
  }
  throw FormatException(
    'VOICE_ENABLED must be 0, 1, true or false, got "$raw"',
  );
}

/// Section 46.4: consent state for one ordered `(speaker, listener)` pair.
enum VoiceConsentState { none, asked, accepted, declined }

/// Wire string for a [VoiceConsentState] in `voice_state.pairs`.
String wireVoiceConsentState(VoiceConsentState state) {
  switch (state) {
    case VoiceConsentState.none:
      return 'none';
    case VoiceConsentState.asked:
      return 'asked';
    case VoiceConsentState.accepted:
      return 'accepted';
    case VoiceConsentState.declined:
      return 'declined';
  }
}

/// Per-room voice consent machine, held on [Room] for its lifetime and dropped
/// when the room is reaped. Every key is a seat token so consent and mutes
/// survive `game_over`, rematch lobbies, reseats and reconnects for the same
/// seat, while a new joiner taking a freed seat starts clean at `none`.
class VoiceRoomState {
  final Map<(String, String), VoiceConsentState> _pairs =
      <(String, String), VoiceConsentState>{};
  final Set<String> _micOn = <String>{};
  final Map<String, Set<String>> _mutedBy = <String, Set<String>>{};
  final Set<String> _talked = <String>{};
  final Map<String, List<DateTime>> _sigAdmits = <String, List<DateTime>>{};
  final Map<String, Set<String>> _reports = <String, Set<String>>{};
  final Map<String, int> _clientBuilds = <String, int>{};
  final Map<String, List<DateTime>> _iceAdmits = <String, List<DateTime>>{};
  final Map<String, String> _iceIds = <String, String>{};

  bool _pendingStatePush = false;

  /// Records the `Ludo-Client-Build` header value of the socket attached to
  /// [seatToken]. Updated whenever a socket takes or resumes the seat.
  void setClientBuild(String seatToken, int build) {
    _clientBuilds[seatToken] = build;
  }

  /// The last recorded client build for [seatToken], or 0 when unknown.
  int clientBuildOf(String seatToken) => _clientBuilds[seatToken] ?? 0;

  /// True when the socket for [seatToken] meets [kVoiceMinBuild].
  bool isVoiceCapable(String seatToken) =>
      clientBuildOf(seatToken) >= kVoiceMinBuild;

  /// Whether [seatToken] currently has `mic_on` set to true.
  bool isMicOn(String seatToken) => _micOn.contains(seatToken);

  /// Sets [seatToken]'s own `mic_on` flag. Returns true if the flag changed.
  bool setMicOn(String seatToken, bool on) {
    if (on) {
      return _micOn.add(seatToken);
    }
    return _micOn.remove(seatToken);
  }

  /// Clears [seatToken]'s `mic_on` flag and marks a `voice_state` push pending
  /// if it was true. Used by lifecycle transitions (rejoin, leave, retire).
  bool clearMic(String seatToken) {
    if (_micOn.remove(seatToken)) {
      _pendingStatePush = true;
      return true;
    }
    return false;
  }

  /// Clears every seat's `mic_on` flag (rule 4 on `game_over`) and marks a
  /// `voice_state` push pending if any seat had its mic on.
  bool clearAllMics() {
    if (_micOn.isEmpty) {
      return false;
    }
    _micOn.clear();
    _pendingStatePush = true;
    return true;
  }

  /// Returns whether a lifecycle transition cleared a live mic and needs a
  /// `voice_state` push, resetting the flag.
  bool consumePendingStatePush() {
    final bool pending = _pendingStatePush;
    _pendingStatePush = false;
    return pending;
  }

  /// True when [listenerToken] has muted [speakerToken].
  bool isMuted({
    required String listenerToken,
    required String speakerToken,
  }) =>
      _mutedBy[listenerToken]?.contains(speakerToken) ?? false;

  /// Sets whether [listenerToken] has muted [speakerToken]. Does not alter the
  /// underlying consent pair so unmuting restores the prior state (rule 3).
  void setMuted({
    required String listenerToken,
    required String speakerToken,
    required bool muted,
  }) {
    if (muted) {
      _mutedBy.putIfAbsent(listenerToken, () => <String>{}).add(speakerToken);
    } else {
      final Set<String>? set = _mutedBy[listenerToken];
      if (set != null) {
        set.remove(speakerToken);
        if (set.isEmpty) {
          _mutedBy.remove(listenerToken);
        }
      }
    }
  }

  /// Underlying consent state for `(speakerToken, listenerToken)`.
  VoiceConsentState pairState(String speakerToken, String listenerToken) =>
      _pairs[(speakerToken, listenerToken)] ?? VoiceConsentState.none;

  /// Wire state reported in `voice_state.pairs` for
  /// `(speakerToken, listenerToken)`. Rule 3: an underlying `accepted` pair
  /// reads as `asked` while the listener has muted the speaker, so mute is
  /// never exposed on the wire.
  VoiceConsentState wirePairState(String speakerToken, String listenerToken) {
    final VoiceConsentState underlying = pairState(speakerToken, listenerToken);
    if (underlying == VoiceConsentState.accepted &&
        isMuted(listenerToken: listenerToken, speakerToken: speakerToken)) {
      return VoiceConsentState.asked;
    }
    return underlying;
  }

  /// True when [speakerToken] has already had a `voice_talk` accepted in this
  /// room (rule 5: at most once per room per seat token).
  bool hasTalked(String speakerToken) => _talked.contains(speakerToken);

  /// Applies an accepted `voice_talk` from [speakerToken] across
  /// [otherHumanTokens]. Moves each voice-capable listener pair from `none` to
  /// `asked`, and returns the listener seat tokens that should receive a
  /// `voice_ask` push (voice-capable and not currently muting the speaker,
  /// rules 2 and 7).
  List<String> applyTalk(
    String speakerToken,
    Iterable<String> otherHumanTokens,
  ) {
    _talked.add(speakerToken);
    final List<String> askTargets = <String>[];
    for (final String listenerToken in otherHumanTokens) {
      if (listenerToken == speakerToken || !isVoiceCapable(listenerToken)) {
        continue;
      }
      if (pairState(speakerToken, listenerToken) == VoiceConsentState.none) {
        _pairs[(speakerToken, listenerToken)] = VoiceConsentState.asked;
        if (!isMuted(
          listenerToken: listenerToken,
          speakerToken: speakerToken,
        )) {
          askTargets.add(listenerToken);
        }
      }
    }
    return askTargets;
  }

  /// Applies an accepted `voice_answer` from [listenerToken] regarding
  /// [speakerToken] (rule 3).
  void applyAnswer({
    required String speakerToken,
    required String listenerToken,
    required bool accept,
  }) {
    _pairs[(speakerToken, listenerToken)] =
        accept ? VoiceConsentState.accepted : VoiceConsentState.declined;
  }

  /// Rule 5: prunes stale hits outside [voiceSigWindow] and returns true when
  /// [senderToken] has already reached [voiceSigWindowLimit] admitted signals.
  bool isSigRateLimited(String senderToken, DateTime now) {
    final List<DateTime>? hits = _sigAdmits[senderToken];
    if (hits == null) {
      return false;
    }
    hits.removeWhere((DateTime t) => now.difference(t) >= voiceSigWindow);
    if (hits.isEmpty) {
      _sigAdmits.remove(senderToken);
      return false;
    }
    return hits.length >= voiceSigWindowLimit;
  }

  /// Records one admitted `voice_sig` at [now] for [senderToken].
  void recordSigAdmit(String senderToken, DateTime now) {
    final List<DateTime> hits =
        _sigAdmits.putIfAbsent(senderToken, () => <DateTime>[]);
    hits.removeWhere((DateTime t) => now.difference(t) >= voiceSigWindow);
    hits.add(now);
  }

  /// Section 46.6 item 5: true when [seatToken] already has
  /// [voiceIceWindowLimit] admitted `voice_ice` requests inside the
  /// [voiceIceWindow] ending at [now]. A refused request is not counted.
  bool isIceRateLimited(String seatToken, DateTime now) {
    final List<DateTime>? hits = _iceAdmits[seatToken];
    if (hits == null) {
      return false;
    }
    hits.removeWhere((DateTime t) => now.difference(t) >= voiceIceWindow);
    if (hits.isEmpty) {
      _iceAdmits.remove(seatToken);
      return false;
    }
    return hits.length >= voiceIceWindowLimit;
  }

  /// Records one admitted `voice_ice` at [now] for [seatToken].
  void recordIceAdmit(String seatToken, DateTime now) {
    final List<DateTime> hits =
        _iceAdmits.putIfAbsent(seatToken, () => <DateTime>[]);
    hits.removeWhere((DateTime t) => now.difference(t) >= voiceIceWindow);
    hits.add(now);
  }

  /// Section 46.6 item 2: the opaque relay id of [seatToken] in this room,
  /// made by [fresh] the first time and kept until the room is reaped. A new
  /// seat token gets a new id.
  String iceIdFor(String seatToken, String Function() fresh) =>
      _iceIds.putIfAbsent(seatToken, fresh);

  /// True when `(speakerToken, listenerToken)` is accepted, unmuted, and both
  /// seats are voice-capable.
  bool isPairConsented({
    required String speakerToken,
    required String listenerToken,
  }) {
    if (!isVoiceCapable(speakerToken) || !isVoiceCapable(listenerToken)) {
      return false;
    }
    if (pairState(speakerToken, listenerToken) != VoiceConsentState.accepted) {
      return false;
    }
    return !isMuted(listenerToken: listenerToken, speakerToken: speakerToken);
  }

  /// Rule 1 and rule 2: checks whether a `voice_sig` of [kind] from
  /// [fromToken] to [toToken] is consented in the required media direction.
  bool canRelaySig({
    required String fromToken,
    required String toToken,
    required String kind,
  }) {
    switch (kind) {
      case 'offer':
        return isPairConsented(speakerToken: fromToken, listenerToken: toToken);
      case 'answer':
        return isPairConsented(speakerToken: toToken, listenerToken: fromToken);
      case 'ice':
        return isPairConsented(
              speakerToken: fromToken,
              listenerToken: toToken,
            ) ||
            isPairConsented(speakerToken: toToken, listenerToken: fromToken);
      default:
        return false;
    }
  }

  /// Rule 8: records a report from [reporterToken] against [speakerToken].
  /// When two distinct listeners have reported [speakerToken] in the current
  /// game, every pair `(speakerToken, L)` in the room is set to `declined`,
  /// [speakerToken]'s `mic_on` is cleared to false, and this returns true.
  /// One report (or repeated reports from the same listener) changes nothing
  /// and returns false.
  bool recordReport({
    required String speakerToken,
    required String reporterToken,
    required Iterable<String> humanTokens,
  }) {
    final Set<String> reporters =
        _reports.putIfAbsent(speakerToken, () => <String>{});
    reporters.add(reporterToken);
    if (reporters.length < 2) {
      return false;
    }
    for (final String listenerToken in humanTokens) {
      if (listenerToken != speakerToken) {
        _pairs[(speakerToken, listenerToken)] = VoiceConsentState.declined;
      }
    }
    for (final (String, String) key in List<(String, String)>.of(_pairs.keys)) {
      if (key.$1 == speakerToken) {
        _pairs[key] = VoiceConsentState.declined;
      }
    }
    _micOn.remove(speakerToken);
    return true;
  }

  /// Rule 8: resets the per-game report counts at `game_started` of a new game.
  void resetGameReports() {
    _reports.clear();
  }

  /// Drops all voice entries belonging to [seatToken] when that seat permanently
  /// leaves or is removed from the room. Marks a push pending if the removed
  /// seat had `mic_on` true.
  bool removeSeat(String seatToken) {
    final bool hadMic = _micOn.remove(seatToken);
    if (hadMic) {
      _pendingStatePush = true;
    }
    _talked.remove(seatToken);
    _sigAdmits.remove(seatToken);
    _clientBuilds.remove(seatToken);
    _mutedBy.remove(seatToken);
    for (final Set<String> muted in _mutedBy.values) {
      muted.remove(seatToken);
    }
    _mutedBy.removeWhere((String _, Set<String> set) => set.isEmpty);
    _reports.remove(seatToken);
    for (final Set<String> reporters in _reports.values) {
      reporters.remove(seatToken);
    }
    _reports.removeWhere((String _, Set<String> set) => set.isEmpty);
    _pairs.removeWhere(
      ((String, String) key, VoiceConsentState _) =>
          key.$1 == seatToken || key.$2 == seatToken,
    );
    return hadMic;
  }
}

/// Section 46.2: builds the `d` payload of a `voice_state` push for [room].
/// Computer seats and seats with a dead token never appear in `pairs`,
/// `mic_on` or `unavailable`.
Map<String, Object?> buildVoiceState(Room room) {
  final List<Seat> humans = <Seat>[
    for (final Seat seat in room.seats)
      if (seat.bot == null && !seat.tokenDead) seat,
  ]..sort((Seat a, Seat b) => a.seat.compareTo(b.seat));

  final List<Seat> capable = <Seat>[];
  final List<int> unavailable = <int>[];
  for (final Seat seat in humans) {
    if (room.voice.isVoiceCapable(seat.seatToken)) {
      capable.add(seat);
    } else {
      unavailable.add(seat.seat);
    }
  }

  final List<Map<String, Object?>> pairs = <Map<String, Object?>>[];
  for (final Seat from in capable) {
    for (final Seat to in capable) {
      if (from.seat == to.seat) {
        continue;
      }
      pairs.add(<String, Object?>{
        'from': from.seat,
        'to': to.seat,
        'state': wireVoiceConsentState(
          room.voice.wirePairState(from.seatToken, to.seatToken),
        ),
      });
    }
  }

  final List<int> micOn = <int>[
    for (final Seat seat in capable)
      if (room.voice.isMicOn(seat.seatToken)) seat.seat,
  ];

  return <String, Object?>{
    'pairs': pairs,
    'mic_on': micOn,
    'unavailable': unavailable,
  };
}
