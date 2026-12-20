// In-room voice, the media seam (DESIGN-X250 section 4, order 767). The
// session (voice_session.dart) decides who hears whom from the server's
// consent; an engine only opens the microphone and runs one peer connection
// per link. The real engine is voice_engine_webrtc.dart; widget tests use a
// fake, so nothing in a test touches a platform channel.

import 'package:flutter/foundation.dart';

/// What [VoiceEngine.openMic] came back with.
enum VoiceMicResult {
  /// The microphone is open and its track is ready to send.
  opened,

  /// The player said no to the system prompt. Asking again later is
  /// allowed, by a new tap.
  denied,

  /// The system will not ask again: the player has to allow it in the
  /// system settings.
  deniedForever,

  /// Granted, but the microphone did not open (busy, no device).
  failed,
}

/// One direction of audio between this phone and another seat. A pair of
/// phones can hold two: this phone sending to [remote], and this phone
/// hearing [remote].
@immutable
class VoiceLink {
  const VoiceLink({required this.remote, required this.sending});

  /// The other seat.
  final int remote;

  /// True on the speaker's side of the link (send only), false on the
  /// listener's (receive only).
  final bool sending;

  @override
  bool operator ==(Object other) =>
      other is VoiceLink && other.remote == remote && other.sending == sending;

  @override
  int get hashCode => Object.hash(remote, sending);

  @override
  String toString() => 'VoiceLink(${sending ? 'to' : 'from'} $remote)';
}

/// How one link's connection stands, reduced from the peer connection's own
/// state to what the session acts on.
enum VoiceLinkState { connecting, connected, disconnected, failed, closed }

/// TURN and STUN for every new peer connection, as `voice_ice` carries it
/// (PROTOCOL.md 46.2). [VoiceIce.none] is an empty list: host candidates
/// only, never a public STUN server (DESIGN-X250 section 1).
@immutable
class VoiceIce {
  const VoiceIce({
    required this.urls,
    this.username,
    this.credential,
    required this.expiresAt,
  });

  static VoiceIce none(DateTime until) =>
      VoiceIce(urls: const <String>[], expiresAt: until);

  final List<String> urls;
  final String? username;
  final String? credential;

  /// After this, ask the server again before the next new connection.
  final DateTime expiresAt;

  /// `iceServers` for a peer connection's configuration.
  List<Map<String, Object?>> get iceServers => urls.isEmpty
      ? const <Map<String, Object?>>[]
      : <Map<String, Object?>>[
          <String, Object?>{
            'urls': urls,
            'username': ?username,
            'credential': ?credential,
          },
        ];
}

/// Something a link reported on its own.
sealed class VoiceEngineEvent {
  const VoiceEngineEvent(this.link);

  final VoiceLink link;
}

/// A local ICE candidate to send to [link]'s remote seat. [json] is the
/// candidate, its `sdpMid` and its `sdpMLineIndex`, encoded once here.
class VoiceCandidateEvent extends VoiceEngineEvent {
  const VoiceCandidateEvent(super.link, this.candidate, this.mid, this.index);

  final String candidate;
  final String? mid;
  final int? index;
}

/// The link's connection moved.
class VoiceLinkStateEvent extends VoiceEngineEvent {
  const VoiceLinkStateEvent(super.link, this.state);

  final VoiceLinkState state;
}

/// The microphone and the peer connections. Every method is quiet: a
/// failure returns null or false and leaves nothing half open.
abstract class VoiceEngine {
  /// True when the record permission is already granted, so no system
  /// prompt will appear on [openMic].
  Future<bool> micGranted();

  /// `getUserMedia({audio: true, video: false})` with the platform's echo
  /// cancellation and noise suppression on. Asks the system for the
  /// permission when it has not been granted.
  Future<VoiceMicResult> openMic();

  /// Stops the microphone track. Every sending link is closed with it.
  Future<void> closeMic();

  /// Speaker side: a new send-only connection to [listener] (or, with
  /// [restart], an ICE restart on the one that exists). Returns the offer
  /// SDP to send, already cut to Opus, or null when it could not be made.
  Future<String?> offer(int listener, VoiceIce ice, {bool restart = false});

  /// Speaker side: [listener]'s answer to the last offer.
  Future<bool> answered(int listener, String sdp);

  /// Listener side: a receive-only connection from [speaker] answering
  /// [sdp] (a fresh one, or a renegotiation of the one that exists).
  /// Returns the answer SDP, or null.
  Future<String?> answer(int speaker, String sdp, VoiceIce ice);

  /// A remote ICE candidate for [link].
  Future<void> addCandidate(
    VoiceLink link,
    String candidate,
    String? mid,
    int? index,
  );

  /// Closes [link] if it is open.
  Future<void> close(VoiceLink link);

  /// Closes every link. The microphone stays as it is.
  Future<void> closeAll();

  /// The links open now.
  Set<VoiceLink> get links;

  /// Candidates and state changes, as they happen.
  Stream<VoiceEngineEvent> get events;

  /// Fires once when another app takes the open microphone (a WhatsApp
  /// or phone call, a recorder). The session closes the mic on it: two apps
  /// never hold the microphone at once.
  Stream<void> get micTaken;

  /// The microphone's input level, 0 to 1, while it is open; 0 otherwise.
  ValueListenable<double> get level;

  /// Closes everything for good.
  Future<void> dispose();
}
