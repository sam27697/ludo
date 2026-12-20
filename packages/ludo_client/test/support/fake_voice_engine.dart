// A VoiceEngine with no platform underneath (order 767). Every call is
// recorded; the mic answer and the link states are set by the test.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ludo_client/src/voice_engine.dart';

class FakeVoiceEngine implements VoiceEngine {
  /// What the next [openMic] answers.
  VoiceMicResult micAnswer = VoiceMicResult.opened;

  /// Whether the permission is already granted (no system prompt).
  bool granted = false;

  /// When set, [openMic] waits on it, as the system prompt would.
  Completer<void>? promptOpen;

  bool micIsOpen = false;
  int openMicCalls = 0;
  int closeAllCalls = 0;
  final List<String> calls = <String>[];
  final List<VoiceIce> iceSeen = <VoiceIce>[];
  final Set<VoiceLink> _links = <VoiceLink>{};
  final StreamController<VoiceEngineEvent> _events =
      StreamController<VoiceEngineEvent>.broadcast();
  final ValueNotifier<double> _level = ValueNotifier<double>(0);
  final StreamController<void> _taken = StreamController<void>.broadcast();
  bool disposed = false;

  static String offerSdp(int listener, {bool restart = false}) =>
      'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
      'a=offer-to:$listener${restart ? ';restart' : ''}\r\n';

  static String answerSdp(int speaker) =>
      'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=answer-to:$speaker\r\n';

  void emitCandidate(VoiceLink link, String candidate) =>
      _events.add(VoiceCandidateEvent(link, candidate, '0', 0));

  void emitState(VoiceLink link, VoiceLinkState state) =>
      _events.add(VoiceLinkStateEvent(link, state));

  void setLevel(double v) => _level.value = v;

  /// Another app takes the microphone, as MicGuard.kt reports it.
  void emitTaken() => _taken.add(null);

  @override
  Future<bool> micGranted() async => granted;

  @override
  Future<VoiceMicResult> openMic() async {
    openMicCalls++;
    calls.add('openMic');
    final Completer<void>? prompt = promptOpen;
    if (prompt != null) {
      await prompt.future;
    }
    if (micAnswer == VoiceMicResult.opened) {
      micIsOpen = true;
    }
    return micAnswer;
  }

  @override
  Future<void> closeMic() async {
    calls.add('closeMic');
    micIsOpen = false;
    _links.removeWhere((VoiceLink l) => l.sending);
  }

  @override
  Future<String?> offer(
    int listener,
    VoiceIce ice, {
    bool restart = false,
  }) async {
    calls.add(restart ? 'restart:$listener' : 'offer:$listener');
    iceSeen.add(ice);
    if (!micIsOpen) {
      return null;
    }
    _links.add(VoiceLink(remote: listener, sending: true));
    return offerSdp(listener, restart: restart);
  }

  @override
  Future<bool> answered(int listener, String sdp) async {
    calls.add('answered:$listener');
    return _links.contains(VoiceLink(remote: listener, sending: true));
  }

  @override
  Future<String?> answer(int speaker, String sdp, VoiceIce ice) async {
    calls.add('answer:$speaker');
    iceSeen.add(ice);
    _links.add(VoiceLink(remote: speaker, sending: false));
    return answerSdp(speaker);
  }

  @override
  Future<void> addCandidate(
    VoiceLink link,
    String candidate,
    String? mid,
    int? index,
  ) async {
    calls.add('candidate:$link:$candidate');
  }

  @override
  Future<void> close(VoiceLink link) async {
    if (_links.remove(link)) {
      calls.add('close:$link');
    }
  }

  @override
  Future<void> closeAll() async {
    closeAllCalls++;
    for (final VoiceLink l in _links.toList()) {
      await close(l);
    }
  }

  @override
  Set<VoiceLink> get links => Set<VoiceLink>.unmodifiable(_links);

  @override
  Stream<VoiceEngineEvent> get events => _events.stream;

  @override
  Stream<void> get micTaken => _taken.stream;

  @override
  ValueListenable<double> get level => _level;

  @override
  Future<void> dispose() async {
    disposed = true;
    _links.clear();
    micIsOpen = false;
  }
}
