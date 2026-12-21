// In-room voice, who hears whom (DESIGN-X250 sections 2 and 4, order 767).
// The server's `voice_state` is the only source of consent: this class reads
// it on every change of the room controller and opens or closes peer
// connections through a [VoiceEngine] to match. It never opens the
// microphone on its own: only [VoiceSession.toggleMic], from the player's
// tap, does.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import 'diag_log.dart';

import 'feedback.dart' show FeedbackCue;
import 'net/room_controller.dart';
import 'net/snapshot.dart';
import 'net/voice_state.dart';
import 'voice_engine.dart';

/// The one short line beside the microphone button.
enum VoiceMicLine {
  /// Off: "You are muted, nobody can hear you". Permanent while off.
  muted,

  /// Shown just before the system permission prompt, no extra tap.
  beforePrompt,

  /// The player said no to the prompt.
  denied,

  /// The system will not ask again: allow it in the system settings.
  deniedForever,

  /// Granted, but the microphone did not open.
  failed,

  /// The network changed and the one ICE restart did not bring it back.
  lost,

  /// Another app took the microphone (a call, a recorder), so it went off
  /// here. A tap turns it on again once that app is done.
  taken,

  /// On, but nobody has accepted yet, so nobody hears it.
  nobodyYet,
}

/// How long a sending link may sit disconnected before its ICE restart.
const Duration kVoiceRestartAfter = Duration(seconds: 3);

/// How long a "no relay" answer to `voice_ice` is trusted before asking
/// again.
const Duration kVoiceNoIceRetry = Duration(minutes: 1);

/// At most this many remote candidates wait for a link that is still being
/// made; any more are dropped.
const int _kEarlyCandidates = 32;

class VoiceSession extends ChangeNotifier {
  VoiceSession({
    required this.controller,
    required this.engine,
    required this.isMuted,
    required this.onCue,
    DateTime Function()? now,
  }) : _now = now ?? clock.now {
    controller.addListener(_reconcile);
    _signalSub = controller.voiceSignals.listen(_onSignal);
    _engineSub = engine.events.listen(_onEngineEvent);
    _takenSub = engine.micTaken.listen((_) => _onMicTaken());
    _reconcile();
  }

  final RoomController controller;
  final VoiceEngine engine;

  /// True when this phone has muted [seat] (the per-player mute of order
  /// 766). A muted speaker is never heard here, whatever the server says.
  final bool Function(int seat) isMuted;

  /// Plays `voice_on` and `voice_off`.
  final void Function(FeedbackCue cue) onCue;

  final DateTime Function() _now;

  StreamSubscription<VoiceSignal>? _signalSub;
  StreamSubscription<VoiceEngineEvent>? _engineSub;
  StreamSubscription<void>? _takenSub;

  bool _micOn = false;
  bool _micConfirmed = false;
  bool _busy = false;
  bool _paused = false;
  bool _disposed = false;
  VoiceMicLine? _notice;
  int _refusals = 0;
  String? _talkRoom;

  final Set<int> _offering = <int>{};
  final Set<int> _restarted = <int>{};
  final Set<int> _gaveUp = <int>{};
  final Map<int, Timer> _restartTimers = <int, Timer>{};
  final Map<VoiceLink, List<_Candidate>> _early =
      <VoiceLink, List<_Candidate>>{};

  VoiceIce? _ice;
  Future<VoiceIce>? _iceLoading;

  /// True while this phone's microphone is open.
  bool get micOn => _micOn;

  /// True while a tap is being worked through (permission, opening).
  bool get busy => _busy;

  /// Counts refused taps (denied, blocked, failed): the button shakes once
  /// each time it moves.
  int get refusals => _refusals;

  /// The microphone's level, 0 to 1.
  ValueListenable<double> get level => engine.level;

  /// The line to show beside the button, or null when the mic is on and at
  /// least one listener accepted.
  VoiceMicLine? get line {
    if (!_micOn) {
      return _notice ?? VoiceMicLine.muted;
    }
    final VoiceState? state = controller.voiceState;
    final int? me = controller.seat;
    if (state == null || me == null) {
      return VoiceMicLine.nobodyYet;
    }
    for (final int listener in _humanOthers()) {
      if (state.pair(me, listener) == VoicePairState.accepted) {
        return null;
      }
    }
    return VoiceMicLine.nobodyYet;
  }

  void _changed() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // == The player's tap ===================================================

  /// Opens the microphone (first tap in a room also sends `voice_talk`) or
  /// closes it. A second tap while the first is still at the system prompt
  /// does nothing: there is never a second prompt from one tap, and never a
  /// retry loop.
  Future<void> toggleMic() async {
    if (_busy || _disposed) {
      return;
    }
    _busy = true;
    try {
      if (_micOn) {
        await _micOff(sendWire: true, cue: true);
        return;
      }
      if (!_live) {
        return;
      }
      final String? code = controller.room?.code;
      if (!controller.voiceTalkSent && code != null && _talkRoom != code) {
        // The ask to every other human. Not awaited: the answer is the next
        // voice_state, and the microphone does not wait on it.
        _talkRoom = code;
        unawaited(controller.sendVoiceTalk());
      }
      if (!await engine.micGranted()) {
        _notice = VoiceMicLine.beforePrompt;
        _changed();
      }
      final VoiceMicResult result = await engine.openMic();
      diagD('voice', 'mic_open', <String, Object?>{'result': result.name});
      if (_disposed) {
        return;
      }
      switch (result) {
        case VoiceMicResult.opened:
          if (!_live || _paused) {
            // The room went away or the app went to the background while
            // the prompt was up: nothing stays open.
            await engine.closeMic();
            _notice = null;
            _changed();
            return;
          }
          _micOn = true;
          _micConfirmed = false;
          _notice = null;
          _restarted.clear();
          _gaveUp.clear();
          onCue(FeedbackCue.voiceOn);
          unawaited(controller.sendVoiceMic(on: true));
          _reconcile();
        case VoiceMicResult.denied:
          _refuse(VoiceMicLine.denied);
        case VoiceMicResult.deniedForever:
          _refuse(VoiceMicLine.deniedForever);
        case VoiceMicResult.failed:
          _refuse(VoiceMicLine.failed);
      }
      _changed();
    } finally {
      _busy = false;
    }
  }

  void _refuse(VoiceMicLine line) {
    _notice = line;
    _refusals++;
  }

  Future<void> _micOff({
    required bool sendWire,
    required bool cue,
    VoiceMicLine? notice,
  }) async {
    if (!_micOn) {
      return;
    }
    _micOn = false;
    _micConfirmed = false;
    _notice = notice;
    diagD('voice', 'mic_off', <String, Object?>{
      'why': notice?.name ?? (cue ? 'tap' : 'quiet'),
    });
    _offering.clear();
    _cancelRestartTimers();
    // Closing the microphone closes every sending link with it.
    await engine.closeMic();
    if (sendWire) {
      unawaited(controller.sendVoiceMic(on: false));
    }
    if (cue) {
      onCue(FeedbackCue.voiceOff);
    }
    _changed();
  }

  /// Another app took the microphone: it goes off here at once, the server
  /// hears `voice_mic` off, and the line says why. Never reopened on its
  /// own; the player's next tap does that.
  void _onMicTaken() {
    diagD('mic', 'taken', <String, Object?>{'mic_on': _micOn});
    if (_disposed || !_micOn) {
      return;
    }
    unawaited(_micOff(sendWire: true, cue: true, notice: VoiceMicLine.taken));
  }

  /// The app went to the background: no microphone and no link stays open
  /// (no foreground service, DESIGN-X250 section 1).
  Future<void> pause() async {
    if (_disposed) {
      return;
    }
    _paused = true;
    diagD('voice', 'pause');
    _early.clear();
    await engine.closeAll();
    await _micOff(sendWire: true, cue: false);
    _changed();
  }

  /// Back in the foreground. The microphone stays off until the next tap;
  /// a speaker's next offer rebuilds what this phone hears.
  void resume() {
    if (_paused) {
      _paused = false;
      diagD('voice', 'resume');
      _reconcile();
    }
  }

  /// This phone muted [seat]: what it was hearing from them stops now,
  /// before the server's voice_state comes back (PROTOCOL.md 46.4 rule 3).
  void closeFrom(int seat) {
    final VoiceLink link = VoiceLink(remote: seat, sending: false);
    _early.remove(link);
    unawaited(engine.close(link));
  }

  // == Matching the server's consent =====================================

  bool get _live {
    final RoomSnapshot? room = controller.room;
    return controller.phase == RoomPhase.connected &&
        room != null &&
        room.state != RoomState.finished &&
        controller.voiceState != null &&
        controller.seat != null;
  }

  List<int> _humanOthers() {
    final RoomSnapshot? room = controller.room;
    final int? me = controller.seat;
    if (room == null) {
      return const <int>[];
    }
    return <int>[
      for (final SeatState s in room.seats)
        if (s.seat != me && s.bot == null) s.seat,
    ];
  }

  /// Whether [seat]'s phone is in the room now. A seat the server reports
  /// gone (`presence` with `connected: false`) has no phone to hear on: its
  /// link goes, and the seat starts fresh when it comes back.
  bool _present(int seat) {
    final RoomSnapshot? room = controller.room;
    if (room == null) {
      return false;
    }
    for (final SeatState s in room.seats) {
      if (s.seat == seat) {
        return s.connected;
      }
    }
    return false;
  }

  void _reconcile() {
    if (_disposed) {
      return;
    }
    if (!_live || _paused) {
      // A dropped socket, a room that ended or went away, or the app in the
      // background: every connection closes. The microphone too; a
      // reconnect always comes back with it off (46.4 rule 4).
      _early.clear();
      _offering.clear();
      _cancelRestartTimers();
      if (engine.links.isNotEmpty) {
        unawaited(engine.closeAll());
      }
      if (_micOn) {
        final bool wire =
            controller.phase == RoomPhase.connected &&
            controller.voiceState != null;
        unawaited(_micOff(sendWire: wire, cue: false));
      }
      return;
    }
    final VoiceState state = controller.voiceState!;
    final int me = controller.seat!;

    if (_micOn) {
      if (state.micOn.contains(me)) {
        _micConfirmed = true;
      } else if (_micConfirmed) {
        // The server closed my microphone (two reports, 46.4 rule 8).
        unawaited(_micOff(sendWire: false, cue: true));
        return;
      }
    }

    for (final VoiceLink link in engine.links.toList()) {
      final bool keep = link.sending
          ? _micOn &&
                state.pair(me, link.remote) == VoicePairState.accepted &&
                _present(link.remote)
          : state.pair(link.remote, me) == VoicePairState.accepted &&
                state.micOn.contains(link.remote) &&
                !isMuted(link.remote);
      if (!keep) {
        _dropLink(link);
      }
    }

    if (!_micOn) {
      return;
    }
    final Set<VoiceLink> open = engine.links;
    for (final int listener in _humanOthers()) {
      if (state.pair(me, listener) != VoicePairState.accepted ||
          !_present(listener)) {
        // A listener who is no longer accepted may be asked again later and
        // accept, and one whose phone dropped may come back: either way
        // they start fresh, never left behind by an earlier give-up.
        _gaveUp.remove(listener);
        _restarted.remove(listener);
        continue;
      }
      if (open.contains(VoiceLink(remote: listener, sending: true)) ||
          _offering.contains(listener) ||
          _gaveUp.contains(listener)) {
        continue;
      }
      unawaited(_offer(listener));
    }
  }

  void _dropLink(VoiceLink link) {
    _early.remove(link);
    if (link.sending) {
      _restartTimers.remove(link.remote)?.cancel();
    }
    unawaited(engine.close(link));
  }

  void _cancelRestartTimers() {
    for (final Timer t in _restartTimers.values) {
      t.cancel();
    }
    _restartTimers.clear();
  }

  bool _stillSendingTo(int listener) {
    final VoiceState? state = controller.voiceState;
    final int? me = controller.seat;
    return _micOn &&
        _live &&
        !_paused &&
        state != null &&
        me != null &&
        state.pair(me, listener) == VoicePairState.accepted &&
        _present(listener);
  }

  Future<void> _offer(int listener, {bool restart = false}) async {
    _offering.add(listener);
    final VoiceLink link = VoiceLink(remote: listener, sending: true);
    try {
      final VoiceIce ice = await _iceServers();
      if (!_stillSendingTo(listener)) {
        return;
      }
      final String? sdp = await engine.offer(listener, ice, restart: restart);
      if (sdp == null) {
        diagD('voice', 'offer_failed', <String, Object?>{'to': listener});
        return;
      }
      if (_disposed || !_stillSendingTo(listener)) {
        await engine.close(link);
        return;
      }
      if (!controller.sendVoiceSig(listener, 'offer', sdp)) {
        await engine.close(link);
        return;
      }
      diagD('voice', 'offer', <String, Object?>{
        'to': listener,
        'restart': restart,
      });
      await _flushEarly(link);
    } finally {
      _offering.remove(listener);
    }
  }

  /// TURN credentials, asked for only when a connection is about to be
  /// made, and kept until they expire. A server without a relay answers
  /// VOICE_UNAVAILABLE: then host candidates only, asked again in a minute.
  Future<VoiceIce> _iceServers() {
    final VoiceIce? held = _ice;
    if (held != null && held.expiresAt.isAfter(_now())) {
      return Future<VoiceIce>.value(held);
    }
    return _iceLoading ??= () async {
      try {
        final VoiceIceGrant? grant = await controller.requestVoiceIce();
        final DateTime at = _now();
        final VoiceIce got;
        if (grant == null) {
          got = VoiceIce.none(at.add(kVoiceNoIceRetry));
        } else {
          // Renew a little before the server's own expiry.
          final int keep = grant.ttl > 60 ? grant.ttl - 30 : grant.ttl ~/ 2;
          got = VoiceIce(
            urls: grant.urls,
            username: grant.username,
            credential: grant.credential,
            expiresAt: at.add(Duration(seconds: keep)),
          );
        }
        _ice = got;
        return got;
      } finally {
        _iceLoading = null;
      }
    }();
  }

  // == Signalling ========================================================

  Future<void> _onSignal(VoiceSignal signal) async {
    if (_disposed || _paused || !_live) {
      return;
    }
    final int me = controller.seat!;
    switch (signal.kind) {
      case 'offer':
        diagD('voice', 'offer_in', <String, Object?>{'from': signal.from});
        await _onOffer(signal.from, me, signal.payload);
      case 'answer':
        final bool took = await engine.answered(signal.from, signal.payload);
        diagD('voice', 'answer_in', <String, Object?>{
          'from': signal.from,
          'ok': took,
        });
      case 'ice':
        await _onRemoteCandidate(signal.from, signal.payload);
    }
  }

  bool _mayHear(int speaker, int me) {
    final VoiceState? state = controller.voiceState;
    return state != null &&
        state.pair(speaker, me) == VoicePairState.accepted &&
        !isMuted(speaker);
  }

  Future<void> _onOffer(int speaker, int me, String sdp) async {
    // A listener can never be made to receive (46.4 rule 2): the server
    // already checks; this phone checks again, its own mute included.
    if (!_mayHear(speaker, me)) {
      return;
    }
    final VoiceLink link = VoiceLink(remote: speaker, sending: false);
    final VoiceIce ice = await _iceServers();
    if (_disposed || _paused || !_live || !_mayHear(speaker, me)) {
      return;
    }
    final String? answer = await engine.answer(speaker, sdp, ice);
    if (answer == null) {
      diagD('voice', 'answer_failed', <String, Object?>{'to': speaker});
      _early.remove(link);
      return;
    }
    if (_disposed || !_live || !_mayHear(speaker, me)) {
      _dropLink(link);
      return;
    }
    if (!controller.sendVoiceSig(speaker, 'answer', answer)) {
      _dropLink(link);
      return;
    }
    diagD('voice', 'answer', <String, Object?>{'to': speaker});
    await _flushEarly(link);
  }

  Future<void> _onRemoteCandidate(int from, String payload) async {
    final _Candidate? c = _Candidate.decode(payload);
    if (c == null) {
      return;
    }
    // The sender says which side of the link it is on: a candidate from the
    // speaker belongs to the link this phone hears on, and the other way.
    final VoiceLink link = VoiceLink(remote: from, sending: !c.fromSpeaker);
    if (!engine.links.contains(link)) {
      final List<_Candidate> held = _early.putIfAbsent(
        link,
        () => <_Candidate>[],
      );
      if (held.length < _kEarlyCandidates) {
        held.add(c);
      }
      return;
    }
    await engine.addCandidate(link, c.candidate, c.mid, c.index);
  }

  Future<void> _flushEarly(VoiceLink link) async {
    final List<_Candidate>? held = _early.remove(link);
    if (held == null) {
      return;
    }
    for (final _Candidate c in held) {
      await engine.addCandidate(link, c.candidate, c.mid, c.index);
    }
  }

  void _onEngineEvent(VoiceEngineEvent event) {
    if (_disposed) {
      return;
    }
    switch (event) {
      case VoiceCandidateEvent():
        final String payload = _Candidate(
          fromSpeaker: event.link.sending,
          candidate: event.candidate,
          mid: event.mid,
          index: event.index,
        ).encode();
        controller.sendVoiceSig(event.link.remote, 'ice', payload);
      case VoiceLinkStateEvent():
        _onLinkState(event.link, event.state);
    }
  }

  void _onLinkState(VoiceLink link, VoiceLinkState state) {
    diagD('voice', 'link', <String, Object?>{
      'seat': link.remote,
      'dir': link.sending ? 'send' : 'recv',
      'state': state.name,
    });
    if (!link.sending) {
      // The speaker restarts or rebuilds; a dead receiving link only goes.
      if (state == VoiceLinkState.failed) {
        _dropLink(link);
      }
      return;
    }
    final int listener = link.remote;
    switch (state) {
      case VoiceLinkState.connected:
        _restartTimers.remove(listener)?.cancel();
        // Back up: the next network change gets its own restart. Without
        // this, a second wifi/mobile handover in the same game found the
        // one restart spent and closed the link for good.
        _restarted.remove(listener);
      case VoiceLinkState.disconnected:
        if (!_restarted.contains(listener) &&
            !_restartTimers.containsKey(listener)) {
          _restartTimers[listener] = Timer(kVoiceRestartAfter, () {
            _restartTimers.remove(listener);
            _restartOrGiveUp(listener);
          });
        }
      case VoiceLinkState.failed:
        _restartTimers.remove(listener)?.cancel();
        _restartOrGiveUp(listener);
      case VoiceLinkState.connecting:
      case VoiceLinkState.closed:
        break;
    }
  }

  /// The network moved under a sending link: one ICE restart for each drop
  /// (a link that came back may restart again later), then the link goes
  /// quietly. When every accepted listener's link has gone that way,
  /// the microphone goes back to off and the line says why (never a silent
  /// half-open state, doctrine P3).
  void _restartOrGiveUp(int listener) {
    if (_disposed || !_stillSendingTo(listener)) {
      return;
    }
    if (_offering.contains(listener)) {
      // An offer for this link is already on its way; it reports again.
      return;
    }
    if (!_restarted.contains(listener)) {
      _restarted.add(listener);
      diagD('voice', 'ice_restart', <String, Object?>{'to': listener});
      unawaited(_offer(listener, restart: true));
      return;
    }
    _gaveUp.add(listener);
    diagD('voice', 'give_up', <String, Object?>{'to': listener});
    _dropLink(VoiceLink(remote: listener, sending: true));
    final VoiceState? state = controller.voiceState;
    final int? me = controller.seat;
    if (state == null || me == null) {
      return;
    }
    final bool anyLeft = _humanOthers().any(
      (int l) =>
          state.pair(me, l) == VoicePairState.accepted &&
          _present(l) &&
          !_gaveUp.contains(l),
    );
    if (!anyLeft) {
      unawaited(_micOff(sendWire: true, cue: true, notice: VoiceMicLine.lost));
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    controller.removeListener(_reconcile);
    unawaited(_signalSub?.cancel());
    unawaited(_engineSub?.cancel());
    unawaited(_takenSub?.cancel());
    _cancelRestartTimers();
    _early.clear();
    if (_micOn &&
        controller.phase == RoomPhase.connected &&
        controller.voiceState != null) {
      unawaited(controller.sendVoiceMic(on: false));
    }
    _micOn = false;
    _disposed = true;
    unawaited(engine.dispose());
    super.dispose();
  }
}

/// One ICE candidate as a `voice_sig` payload: `s` is true when the sender
/// is the speaker on that link, so the other phone can tell its two links
/// with the same seat apart.
class _Candidate {
  const _Candidate({
    required this.fromSpeaker,
    required this.candidate,
    this.mid,
    this.index,
  });

  final bool fromSpeaker;
  final String candidate;
  final String? mid;
  final int? index;

  String encode() => jsonEncode(<String, Object?>{
    's': fromSpeaker,
    'c': candidate,
    'm': ?mid,
    'i': ?index,
  });

  static _Candidate? decode(String payload) {
    final Object? raw;
    try {
      raw = jsonDecode(payload);
    } on FormatException {
      return null;
    }
    if (raw is! Map) {
      return null;
    }
    final Object? s = raw['s'];
    final Object? c = raw['c'];
    final Object? m = raw['m'];
    final Object? i = raw['i'];
    if (s is! bool ||
        c is! String ||
        c.isEmpty ||
        (m != null && m is! String) ||
        (i != null && i is! int)) {
      return null;
    }
    return _Candidate(
      fromSpeaker: s,
      candidate: c,
      mid: m as String?,
      index: i as int?,
    );
  }
}
