// In-room voice over flutter_webrtc (order 767): the one file that talks to
// the plugin. Audio only, mesh: a send-only peer connection per listener
// this phone speaks to, a receive-only one per speaker it hears. Remote audio
// plays on its own through the plugin's audio device; the system picks the
// route (wired headset, else the speaker).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'app_build.dart' show appBuildChannel;
import 'diag_log.dart';
import 'voice_engine.dart';
import 'voice_sdp.dart';

/// The platform's mic guard (MicGuard.kt): `watch` and `unwatch` from here,
/// `taken` back when another app takes the microphone.
const MethodChannel micGuardChannel = MethodChannel('app.fayad.ludo/mic');

/// How often the level ring reads the microphone level.
const Duration _kLevelEvery = Duration(milliseconds: 120);

class WebRtcVoiceEngine implements VoiceEngine {
  WebRtcVoiceEngine() {
    micGuardChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'taken' && _mic != null && !_disposed) {
        _taken.add(null);
      }
    });
  }

  final Map<VoiceLink, RTCPeerConnection> _pcs =
      <VoiceLink, RTCPeerConnection>{};
  final StreamController<VoiceEngineEvent> _events =
      StreamController<VoiceEngineEvent>.broadcast();
  final ValueNotifier<double> _level = ValueNotifier<double>(0);
  final StreamController<void> _taken = StreamController<void>.broadcast();
  MediaStream? _mic;
  Timer? _levelTimer;
  bool _initialized = false;
  bool _disposed = false;

  Future<void> _init() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    // The platform's own echo cancellation and noise suppression, which
    // is also the plugin's default; said here so it cannot drift.
    await WebRTC.initialize(
      options: <String, Object?>{'androidUseHardwareAudioProcessing': true},
    );
  }

  @override
  Future<bool> micGranted() async {
    try {
      return await appBuildChannel.invokeMethod<bool>('micGranted') ?? false;
    } on Object {
      return false;
    }
  }

  @override
  Future<VoiceMicResult> openMic() async {
    if (_disposed) {
      return VoiceMicResult.failed;
    }
    if (_mic != null) {
      return VoiceMicResult.opened;
    }
    try {
      await _init();
      _mic = await navigator.mediaDevices.getUserMedia(<String, Object?>{
        'audio': <String, Object?>{
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
    } on Object catch (error) {
      diagD('voice', 'get_user_media_failed', diagError(error));
      if (!await micGranted()) {
        return await _rationale()
            ? VoiceMicResult.denied
            : VoiceMicResult.deniedForever;
      }
      return VoiceMicResult.failed;
    }
    _levelTimer?.cancel();
    _levelTimer = Timer.periodic(_kLevelEvery, (_) => _readLevel());
    await _guard('watch');
    return VoiceMicResult.opened;
  }

  /// Starts or stops the platform's watch for another app taking the
  /// microphone. Quiet: a platform without the guard simply never fires.
  Future<void> _guard(String method) async {
    try {
      await micGuardChannel.invokeMethod<void>(method);
    } on Object {
      // No guard on this platform.
    }
  }

  /// Android shows the rationale only between a first refusal and a
  /// permanent one. Right after a refusal, false means "do not ask again".
  Future<bool> _rationale() async {
    try {
      return await appBuildChannel.invokeMethod<bool>('micRationale') ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  Future<void> _readLevel() async {
    double best = 0;
    for (final MapEntry<VoiceLink, RTCPeerConnection> e in _pcs.entries) {
      if (!e.key.sending) {
        continue;
      }
      try {
        for (final StatsReport r in await e.value.getStats()) {
          if (r.type != 'media-source') {
            continue;
          }
          final Object? v = r.values['audioLevel'];
          if (v is num && v > best) {
            best = v.toDouble();
          }
        }
      } on Object {
        // A closing connection: no level this round.
      }
    }
    if (!_disposed) {
      _level.value = best.clamp(0, 1);
    }
  }

  @override
  Stream<void> get micTaken => _taken.stream;

  @override
  Future<void> closeMic() async {
    await _guard('unwatch');
    _levelTimer?.cancel();
    _levelTimer = null;
    for (final VoiceLink link in _pcs.keys.toList()) {
      if (link.sending) {
        await close(link);
      }
    }
    final MediaStream? mic = _mic;
    _mic = null;
    if (mic != null) {
      for (final MediaStreamTrack t in mic.getTracks()) {
        try {
          await t.stop();
        } on Object {
          // Already stopped.
        }
      }
      try {
        await mic.dispose();
      } on Object {
        // Already gone.
      }
    }
    if (!_disposed) {
      _level.value = 0;
    }
  }

  static Map<String, Object?> _config(VoiceIce ice) => <String, Object?>{
    'iceServers': ice.iceServers,
    'sdpSemantics': 'unified-plan',
    'bundlePolicy': 'max-bundle',
    'rtcpMuxPolicy': 'require',
  };

  Future<RTCPeerConnection> _newPc(VoiceLink link, VoiceIce ice) async {
    await _init();
    final RTCPeerConnection pc = await createPeerConnection(_config(ice));
    pc.onIceCandidate = (RTCIceCandidate c) {
      final String? cand = c.candidate;
      if (cand == null || cand.isEmpty || _disposed) {
        return;
      }
      _events.add(VoiceCandidateEvent(link, cand, c.sdpMid, c.sdpMLineIndex));
    };
    pc.onConnectionState = (RTCPeerConnectionState s) {
      if (_disposed || !identical(_pcs[link], pc)) {
        return;
      }
      final VoiceLinkState? mapped = switch (s) {
        RTCPeerConnectionState.RTCPeerConnectionStateConnecting =>
          VoiceLinkState.connecting,
        RTCPeerConnectionState.RTCPeerConnectionStateConnected =>
          VoiceLinkState.connected,
        RTCPeerConnectionState.RTCPeerConnectionStateDisconnected =>
          VoiceLinkState.disconnected,
        RTCPeerConnectionState.RTCPeerConnectionStateFailed =>
          VoiceLinkState.failed,
        RTCPeerConnectionState.RTCPeerConnectionStateClosed =>
          VoiceLinkState.closed,
        RTCPeerConnectionState.RTCPeerConnectionStateNew => null,
      };
      if (mapped != null) {
        _events.add(VoiceLinkStateEvent(link, mapped));
      }
    };
    return pc;
  }

  @override
  Future<String?> offer(
    int listener,
    VoiceIce ice, {
    bool restart = false,
  }) async {
    final MediaStream? mic = _mic;
    if (_disposed || mic == null) {
      return null;
    }
    final VoiceLink link = VoiceLink(remote: listener, sending: true);
    try {
      RTCPeerConnection? pc = restart ? _pcs[link] : null;
      if (pc != null) {
        // An ICE restart gathers a new relay. The TURN username carries its
        // own expiry, so the credentials the link was made with may have
        // run out by now (ttl 600 s): the relay would then refuse the new
        // allocation and the restart could only find direct paths.
        await pc.setConfiguration(_config(ice));
      }
      if (pc == null) {
        await close(link);
        pc = await _newPc(link, ice);
        _pcs[link] = pc;
        final List<MediaStreamTrack> tracks = mic.getAudioTracks();
        if (tracks.isEmpty) {
          await close(link);
          return null;
        }
        await pc.addTransceiver(
          track: tracks.first,
          kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
          init: RTCRtpTransceiverInit(
            direction: TransceiverDirection.SendOnly,
            streams: <MediaStream>[mic],
            sendEncodings: <RTCRtpEncoding>[
              RTCRtpEncoding(maxBitrate: kVoiceMaxBitrate),
            ],
          ),
        );
      }
      final RTCSessionDescription made = await pc.createOffer(<String, Object?>{
        'offerToReceiveAudio': false,
        'offerToReceiveVideo': false,
        if (restart) 'iceRestart': true,
      });
      final String sdp = mungeOpusSdp(made.sdp ?? '');
      await pc.setLocalDescription(RTCSessionDescription(sdp, 'offer'));
      return sdp;
    } on Object catch (error) {
      diagD('voice', 'offer_error', <String, Object?>{
        'to': listener,
        ...diagError(error),
      });
      await close(link);
      return null;
    }
  }

  @override
  Future<bool> answered(int listener, String sdp) async {
    final RTCPeerConnection? pc =
        _pcs[VoiceLink(remote: listener, sending: true)];
    if (pc == null) {
      return false;
    }
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      return true;
    } on Object catch (error) {
      diagD('voice', 'answered_error', <String, Object?>{
        'from': listener,
        ...diagError(error),
      });
      await close(VoiceLink(remote: listener, sending: true));
      return false;
    }
  }

  @override
  Future<String?> answer(int speaker, String sdp, VoiceIce ice) async {
    if (_disposed) {
      return null;
    }
    final VoiceLink link = VoiceLink(remote: speaker, sending: false);
    try {
      RTCPeerConnection? pc = _pcs[link];
      if (pc == null) {
        pc = await _newPc(link, ice);
        _pcs[link] = pc;
      } else {
        // A new offer on a link that exists is the speaker's ICE restart:
        // gather it with credentials that have not expired.
        await pc.setConfiguration(_config(ice));
      }
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      for (final RTCRtpTransceiver t in await pc.getTransceivers()) {
        await t.setDirection(TransceiverDirection.RecvOnly);
      }
      final RTCSessionDescription made = await pc.createAnswer(
        <String, Object?>{},
      );
      final String out = mungeOpusSdp(made.sdp ?? '');
      await pc.setLocalDescription(RTCSessionDescription(out, 'answer'));
      return out;
    } on Object catch (error) {
      diagD('voice', 'answer_error', <String, Object?>{
        'to': speaker,
        ...diagError(error),
      });
      await close(link);
      return null;
    }
  }

  @override
  Future<void> addCandidate(
    VoiceLink link,
    String candidate,
    String? mid,
    int? index,
  ) async {
    final RTCPeerConnection? pc = _pcs[link];
    if (pc == null) {
      return;
    }
    try {
      await pc.addCandidate(RTCIceCandidate(candidate, mid, index));
    } on Object catch (error) {
      diagD('voice', 'candidate_error', <String, Object?>{
        'seat': link.remote,
        'err': error.runtimeType.toString(),
      });
      // A candidate for a description that moved on: dropped.
    }
  }

  @override
  Future<void> close(VoiceLink link) async {
    final RTCPeerConnection? pc = _pcs.remove(link);
    if (pc == null) {
      return;
    }
    pc
      ..onIceCandidate = null
      ..onConnectionState = null;
    try {
      await pc.close();
      await pc.dispose();
    } on Object {
      // Already closed.
    }
  }

  @override
  Future<void> closeAll() async {
    for (final VoiceLink link in _pcs.keys.toList()) {
      await close(link);
    }
  }

  @override
  Set<VoiceLink> get links => Set<VoiceLink>.unmodifiable(_pcs.keys);

  @override
  Stream<VoiceEngineEvent> get events => _events.stream;

  @override
  ValueListenable<double> get level => _level;

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    await closeAll();
    await closeMic();
    _disposed = true;
    await _events.close();
    await _taken.close();
    _level.dispose();
  }
}
