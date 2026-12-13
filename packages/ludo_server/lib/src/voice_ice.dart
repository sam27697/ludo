// docs/PROTOCOL.md section 46.6: short-lived TURN relay credentials for
// in-room voice, minted per request under the TURN REST scheme that coturn's
// `use-auth-secret` checks.
//
// The shared secret comes from `VOICE_TURN_SECRET` once at start and is held
// only inside [VoiceIceMinter]. It never reaches a frame, a log line or an
// error message; neither does a minted credential.

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show Hmac, sha1;

/// Section 46.6 item 1: the shortest `VOICE_TURN_SECRET` the server accepts.
const int minVoiceTurnSecretLength = 32;

/// Section 46.6 item 1: the relay host used when `VOICE_TURN_HOST` is absent
/// or empty.
const String defaultVoiceTurnHost = 'turn.ludo.provefair.app';

/// Section 46.6 item 3: the one port coturn listens on for STUN and TURN.
const int voiceTurnPort = 3478;

/// Section 46.6 item 3: how long one set of credentials stays valid.
const Duration voiceIceTtl = Duration(seconds: 600);

/// Section 46.6 item 5: sliding window for `voice_ice` per seat token.
const Duration voiceIceWindow = Duration(seconds: 60);

/// Section 46.6 item 5: admitted `voice_ice` requests per seat token inside
/// [voiceIceWindow].
const int voiceIceWindowLimit = 6;

final RegExp _hostPattern = RegExp(
  r'^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  r'(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$',
);

final RegExp _whitespace = RegExp(r'\s');

/// Mints TURN REST credentials: `username` is `<expiry unix seconds>:<opaque
/// seat id>`, `credential` is base64 of HMAC-SHA1 over the username keyed by
/// the shared secret. Holds the secret; exposes neither it nor anything
/// derived from it except through [mint].
class VoiceIceMinter {
  VoiceIceMinter._(String secret, this.host, Random random)
      : _hmac = Hmac(sha1, utf8.encode(secret)),
        _random = random;

  final Hmac _hmac;
  final Random _random;

  /// The relay host name every minted URL points at.
  final String host;

  /// The `urls` list of every `voice_ice` reply: TURN over UDP, TURN over TCP
  /// and plain STUN, all on [voiceTurnPort] of [host].
  List<String> get urls => <String>[
        'turn:$host:$voiceTurnPort?transport=udp',
        'turn:$host:$voiceTurnPort?transport=tcp',
        'stun:$host:$voiceTurnPort',
      ];

  /// A fresh opaque seat id: 16 random bytes as unpadded base64url. Drawn
  /// from this minter's own random source, never from the dice CSPRNG, and
  /// unrelated to the seat token and the install.
  String newOpaqueId() {
    final List<int> bytes =
        List<int>.generate(16, (_) => _random.nextInt(256), growable: false);
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// The `d` of one `voice_ice` reply for [opaqueId] at [now]. The expiry is
  /// [now] plus [voiceIceTtl], in whole Unix seconds.
  Map<String, Object?> mint({required String opaqueId, required DateTime now}) {
    final int expiry =
        now.millisecondsSinceEpoch ~/ 1000 + voiceIceTtl.inSeconds;
    final String username = '$expiry:$opaqueId';
    final String credential =
        base64.encode(_hmac.convert(utf8.encode(username)).bytes);
    return <String, Object?>{
      'urls': urls,
      'username': username,
      'credential': credential,
      'ttl': voiceIceTtl.inSeconds,
    };
  }
}

/// Section 46.6 item 1: reads `VOICE_TURN_SECRET` and `VOICE_TURN_HOST`.
///
/// With voice off, returns no minter and no problem whatever the variables
/// hold. With voice on, a secret that is absent, shorter than
/// [minVoiceTurnSecretLength] or holds whitespace, or a host that is not a
/// plain DNS name, returns no minter and one problem line naming the variable,
/// never its value. The server still starts; `voice_ice` then answers
/// `VOICE_UNAVAILABLE`.
({VoiceIceMinter? minter, String? problem}) configureVoiceIce({
  required bool voiceEnabled,
  String? secret,
  String? host,
  Random? random,
}) {
  if (!voiceEnabled) {
    return (minter: null, problem: null);
  }
  final String rawSecret = secret ?? '';
  if (rawSecret.isEmpty) {
    return (
      minter: null,
      problem: 'VOICE_TURN_SECRET is not set: voice is on but voice_ice '
          'answers VOICE_UNAVAILABLE until it holds at least '
          '$minVoiceTurnSecretLength characters',
    );
  }
  if (rawSecret.length < minVoiceTurnSecretLength ||
      _whitespace.hasMatch(rawSecret)) {
    return (
      minter: null,
      problem: 'VOICE_TURN_SECRET is too short or holds whitespace: voice_ice '
          'answers VOICE_UNAVAILABLE until it holds at least '
          '$minVoiceTurnSecretLength characters and no whitespace',
    );
  }
  final String rawHost = (host ?? '').trim();
  final String turnHost = rawHost.isEmpty ? defaultVoiceTurnHost : rawHost;
  if (!_hostPattern.hasMatch(turnHost)) {
    return (
      minter: null,
      problem: 'VOICE_TURN_HOST is not a plain host name: voice_ice answers '
          'VOICE_UNAVAILABLE until it is',
    );
  }
  return (
    minter: VoiceIceMinter._(rawSecret, turnHost, random ?? Random.secure()),
    problem: null,
  );
}
