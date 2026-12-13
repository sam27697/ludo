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
