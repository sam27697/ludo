// In-room voice consent as the server reports it (docs/PROTOCOL.md section
// 46). No audio lives here: this is the consent map, the open mics and the
// seats whose build cannot do voice, read off one `voice_state` push.

/// One consent pair state, exactly as the wire names it. The server never
/// sends a muted state: a listener's mute reads as [asked] (46.4 rule 3).
enum VoicePairState { none, asked, accepted, declined }

VoicePairState? _pairStateOf(Object? raw) {
  switch (raw) {
    case 'none':
      return VoicePairState.none;
    case 'asked':
      return VoicePairState.asked;
    case 'accepted':
      return VoicePairState.accepted;
    case 'declined':
      return VoicePairState.declined;
  }
  return null;
}

/// What the speaker's rows show for one listener (DESIGN-X250 section 2 rule
/// 4). A mute is never shown as such: it reads as [waiting].
enum VoiceListenerRow { waiting, accepted, declined, unavailable }

/// One `voice_state` push, decoded. Unknown or malformed entries are skipped
/// one by one; a push whose top level is not the right shape is null from
/// [VoiceState.tryParse].
class VoiceState {
  const VoiceState({
    required this.pairs,
    required this.micOn,
    required this.unavailable,
  });

  /// `(from, to)` -> state, `from` the speaker and `to` the listener.
  final Map<(int, int), VoicePairState> pairs;
  final Set<int> micOn;
  final Set<int> unavailable;

  static bool _isSeat(Object? v) => v is int && v >= 0 && v <= 3;

  static Set<int>? _seatSet(Object? raw) {
    if (raw is! List) {
      return null;
    }
    return <int>{
      for (final Object? v in raw)
        if (_isSeat(v)) v! as int,
    };
  }

  /// Reads a `voice_state` frame's `d`. Null when `pairs`, `mic_on` or
  /// `unavailable` is missing or not a list.
  static VoiceState? tryParse(Map<String, Object?> data) {
    final Object? rawPairs = data['pairs'];
    final Set<int>? micOn = _seatSet(data['mic_on']);
    final Set<int>? unavailable = _seatSet(data['unavailable']);
    if (rawPairs is! List || micOn == null || unavailable == null) {
      return null;
    }
    final Map<(int, int), VoicePairState> pairs =
        <(int, int), VoicePairState>{};
    for (final Object? entry in rawPairs) {
      if (entry is! Map) {
        continue;
      }
      final Object? from = entry['from'];
      final Object? to = entry['to'];
      final VoicePairState? state = _pairStateOf(entry['state']);
      if (!_isSeat(from) || !_isSeat(to) || from == to || state == null) {
        continue;
      }
      pairs[(from! as int, to! as int)] = state;
    }
    return VoiceState(pairs: pairs, micOn: micOn, unavailable: unavailable);
  }

  /// The state of the pair [speaker] to [listener], [VoicePairState.none]
  /// when the server listed no such pair.
  VoicePairState pair(int speaker, int listener) =>
      pairs[(speaker, listener)] ?? VoicePairState.none;

  /// The speaker's row for [listener]. A seat the server lists as
  /// unavailable is that; otherwise accepted and declined show as they are,
  /// and everything else (not asked yet, asked, or muted, which the server
  /// reports as asked) is waiting.
  VoiceListenerRow rowFor({required int speaker, required int listener}) {
    if (unavailable.contains(listener)) {
      return VoiceListenerRow.unavailable;
    }
    switch (pair(speaker, listener)) {
      case VoicePairState.accepted:
        return VoiceListenerRow.accepted;
      case VoicePairState.declined:
        return VoiceListenerRow.declined;
      case VoicePairState.none:
      case VoicePairState.asked:
        return VoiceListenerRow.waiting;
    }
  }
}

/// The three `voice_sig` kinds (PROTOCOL.md 46.2).
const Set<String> kVoiceSigKinds = <String>{'offer', 'answer', 'ice'};

/// One relayed `voice_sig` push: [from] sent [kind] with [payload] to [to].
class VoiceSignal {
  const VoiceSignal({
    required this.from,
    required this.to,
    required this.kind,
    required this.payload,
  });

  final int from;
  final int to;
  final String kind;
  final String payload;

  /// Null unless every key is there with the right type and bounds.
  static VoiceSignal? tryParse(Map<String, Object?> data) {
    final Object? from = data['from'];
    final Object? to = data['to'];
    final Object? kind = data['kind'];
    final Object? payload = data['payload'];
    if (!VoiceState._isSeat(from) ||
        !VoiceState._isSeat(to) ||
        from == to ||
        kind is! String ||
        !kVoiceSigKinds.contains(kind) ||
        payload is! String ||
        payload.isEmpty) {
      return null;
    }
    return VoiceSignal(
      from: from! as int,
      to: to! as int,
      kind: kind,
      payload: payload,
    );
  }
}

/// A `voice_ice` answer: TURN REST credentials good for [ttl] seconds.
class VoiceIceGrant {
  const VoiceIceGrant({
    required this.urls,
    required this.username,
    required this.credential,
    required this.ttl,
  });

  final List<String> urls;
  final String username;
  final String credential;
  final int ttl;

  /// Null when `urls` is not a non-empty list of strings, or `username`,
  /// `credential` or a positive `ttl` is missing.
  static VoiceIceGrant? tryParse(Map<String, Object?> data) {
    final Object? urls = data['urls'];
    final Object? username = data['username'];
    final Object? credential = data['credential'];
    final Object? ttl = data['ttl'];
    if (urls is! List ||
        urls.isEmpty ||
        urls.any((Object? u) => u is! String || u.isEmpty) ||
        username is! String ||
        credential is! String ||
        ttl is! int ||
        ttl <= 0) {
      return null;
    }
    return VoiceIceGrant(
      urls: List<String>.unmodifiable(urls.cast<String>()),
      username: username,
      credential: credential,
      ttl: ttl,
    );
  }
}
