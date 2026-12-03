// docs/PROTOCOL.md section 6 (the room snapshot), section 5 (the fields it
// shares with the rest of server-to-client), and section 14 (the two
// rulings on `turn` that section 6 alone did not say enough to decode
// against). Pure JSON-to-Dart mapping; nothing here opens a socket or
// touches a widget.
//
// packages/ludo_server/lib/src/snapshot.dart is the reference producer for
// every shape decoded below.

/// Thrown by every `fromJson` in this file and by nothing else in it.
class SnapshotFormatException implements Exception {
  const SnapshotFormatException(this.reason);
  final String reason;
  @override
  String toString() => 'SnapshotFormatException: $reason';
}

enum RoomState { lobby, playing, finished }

/// Three values, not two. docs/PROTOCOL.md section 14.1.
enum TurnPhase { awaitRoll, awaitMove, finished }

enum SeedOrigin { player, server }

/// docs/PROTOCOL.md section 31 item 1: how a seat came to be taken. `unknown`
/// is a missing key (an older server) or a value this build does not know.
/// Section 33 item 5 adds `public` (a seat given from the waiting line) and
/// `bot` (a computer seat, section 34).
enum SeatVia { host, link, code, approved, public, bot, unknown }

/// docs/PROTOCOL.md section 31 item 3: one open knock, as the host's
/// snapshot lists it. [expiresMs] is the time remaining when the snapshot
/// was made.
class Knock {
  const Knock({
    required this.id,
    required this.name,
    required this.expiresMs,
    this.country,
  });

  final String id;
  final String name;
  final int expiresMs;

  /// docs/PROTOCOL.md section 39 item 4: the knocker's country, two upper
  /// case letters, or null.
  final String? country;

  factory Knock.fromJson(Map<String, Object?> json) {
    return Knock(
      id: _reqString(json, 'knock_id'),
      name: _reqString(json, 'name'),
      expiresMs: _reqInt(json, 'expires_ms'),
      country: countryCodeOf(json['country']),
    );
  }
}

/// docs/PROTOCOL.md section 39 item 1, read leniently: a value that is not a
/// string of exactly two ASCII letters is null, never an error, because the
/// key is decoration and must not break a snapshot.
String? countryCodeOf(Object? value) {
  if (value is! String || value.length != 2) {
    return null;
  }
  final String upper = value.toUpperCase();
  for (final int unit in upper.codeUnits) {
    if (unit < 0x41 || unit > 0x5A) {
      return null;
    }
  }
  return upper;
}

class RulesConfig {
  const RulesConfig({
    this.blocks = true,
    this.captureBonus = true,
    this.turnSeconds = 45,
    this.ruleset,
  });

  final bool blocks;
  final bool captureBonus;
  final int turnSeconds;

  /// docs/PROTOCOL.md section 28 rule 1: the ruleset the room was created
  /// under, `"2026-11"` today. Null when the key is absent, which is every
  /// `2026-10` room. Never sent by the client: [toJson] leaves it out.
  final String? ruleset;

  /// Defaults each key individually when it is absent from [json], matching
  /// docs/PROTOCOL.md section 13.4. An absent `rules` object entirely is the
  /// caller's problem, not this constructor's: `RoomSnapshot.fromJson` is the
  /// one that requires the `rules` key to exist at all.
  factory RulesConfig.fromJson(Map<String, Object?> json) {
    bool blocks = true;
    if (json.containsKey('blocks')) {
      final Object? value = json['blocks'];
      if (value is! bool) {
        throw const SnapshotFormatException('blocks');
      }
      blocks = value;
    }

    bool captureBonus = true;
    if (json.containsKey('capture_bonus')) {
      final Object? value = json['capture_bonus'];
      if (value is! bool) {
        throw const SnapshotFormatException('capture_bonus');
      }
      captureBonus = value;
    }

    int turnSeconds = 45;
    if (json.containsKey('turn_seconds')) {
      final Object? value = json['turn_seconds'];
      if (value is! int) {
        throw const SnapshotFormatException('turn_seconds');
      }
      turnSeconds = value;
    }
    if (turnSeconds < 15 || turnSeconds > 120) {
      throw const SnapshotFormatException('turn_seconds');
    }

    final String? ruleset = _optString(json, 'ruleset');

    return RulesConfig(
      blocks: blocks,
      captureBonus: captureBonus,
      turnSeconds: turnSeconds,
      ruleset: ruleset,
    );
  }

  /// Emits exactly the three keys of docs/PROTOCOL.md section 4, always all
  /// three, in the order `blocks`, `capture_bonus`, `turn_seconds`.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'blocks': blocks,
      'capture_bonus': captureBonus,
      'turn_seconds': turnSeconds,
    };
  }
}

class SeatState {
  const SeatState({
    required this.seat,
    required this.name,
    required this.connected,
    required this.tokens,
    required this.clientSeed,
    required this.seedOrigin,
    this.timerSteps,
    this.drought,
    this.banked = 0,
    this.via = SeatVia.unknown,
    this.bot,
    this.country,
  });

  final int seat;
  final String name;
  final bool connected;

  /// Exactly four `progress` integers, docs/RULES.md section 1.2.
  final List<int> tokens;

  final String? clientSeed;
  final SeedOrigin? seedOrigin;

  /// docs/PROTOCOL.md section 23: how many turn steps the timer has taken
  /// for this seat since the current game started or the seat's own last
  /// accepted `roll` or `move`. Null when the server sent no such key (an
  /// older server), which is not the same as 0.
  final int? timerSteps;

  /// docs/PROTOCOL.md section 28 rule 2: the rolls in a row without a 6
  /// while every token of this seat is in the yard (0..9), under `2026-11`
  /// only. Null when the key is absent.
  final int? drought;

  /// docs/PROTOCOL.md section 30 rule 5, under `2026-12` only: the sixes
  /// granted to this seat and not yet queued (0..3). 0 when the key is
  /// absent. The queue of a seat whose turn has begun holds them
  /// instead.
  final int banked;

  /// docs/PROTOCOL.md section 31 item 1.
  final SeatVia via;

  /// docs/PROTOCOL.md section 34 item 1: which of the six computer characters
  /// plays this seat (1..6). Null for a human seat, which carries no key.
  final int? bot;

  /// docs/PROTOCOL.md section 39 item 4: the seat's country, two upper case
  /// letters, or null (unknown, a computer seat, an older server).
  final String? country;

  factory SeatState.fromJson(Map<String, Object?> json) {
    final int seat = _reqInt(json, 'seat');
    if (seat < 0 || seat > 3) {
      throw const SnapshotFormatException('seat');
    }
    final String name = _reqString(json, 'name');
    final bool connected = _reqBool(json, 'connected');
    final List<int> tokens = _reqIntList(json, 'tokens', exactLength: 4);
    final String? clientSeed = _optString(json, 'client_seed');
    final SeedOrigin? seedOrigin = _optSeedOrigin(json, 'seed_origin');
    final int? timerSteps = _optInt(json, 'timer_steps');
    if (timerSteps != null && timerSteps < 0) {
      throw const SnapshotFormatException('timer_steps');
    }
    final int? drought = _optInt(json, 'drought');
    final int banked = _optInt(json, 'banked') ?? 0;
    final SeatVia via = _seatViaOf(json['via']);
    final int? bot = _optInt(json, 'bot');
    if (bot != null && (bot < 1 || bot > 6)) {
      throw const SnapshotFormatException('bot');
    }

    return SeatState(
      seat: seat,
      name: name,
      connected: connected,
      tokens: tokens,
      clientSeed: clientSeed,
      seedOrigin: seedOrigin,
      timerSteps: timerSteps,
      drought: drought,
      banked: banked,
      via: via,
      bot: bot,
      country: countryCodeOf(json['country']),
    );
  }

  /// A copy with the given fields replaced. Every omitted parameter keeps
  /// this instance's value; there is no way to null out [clientSeed] or
  /// [seedOrigin] through this method, because nothing that constructs a
  /// [SeatState] copy today needs to.
  SeatState copyWith({
    int? seat,
    String? name,
    bool? connected,
    List<int>? tokens,
    String? clientSeed,
    SeedOrigin? seedOrigin,
    int? timerSteps,
    int? drought,
    int? banked,
    SeatVia? via,
    int? bot,
    String? country,
  }) {
    return SeatState(
      seat: seat ?? this.seat,
      name: name ?? this.name,
      connected: connected ?? this.connected,
      tokens: tokens ?? this.tokens,
      clientSeed: clientSeed ?? this.clientSeed,
      seedOrigin: seedOrigin ?? this.seedOrigin,
      timerSteps: timerSteps ?? this.timerSteps,
      drought: drought ?? this.drought,
      banked: banked ?? this.banked,
      via: via ?? this.via,
      bot: bot ?? this.bot,
      country: country ?? this.country,
    );
  }
}

/// docs/PROTOCOL.md section 21.1, `legal_by_face`: a queued face with at
/// least one legal token, and the tokens it is legal for. Order is the
/// wire's order (first-queued).
class FaceLegal {
  const FaceLegal({required this.face, required this.tokens});

  final int face;
  final List<int> tokens;
}

/// docs/PROTOCOL.md section 35 item 1: the `rolled` the server would publish
/// if the seat on turn rolled now, sent only to that seat's own socket in
/// `await_roll`, on the `turn` frame and in the snapshot's `turn`. It is the
/// server's face, computed from the same chain link the roll uses; the
/// client shows it when its own die lands and invents nothing.
///
/// Decoded leniently by [tryParse]: a missing or malformed `pre` reads as
/// none, and the die then waits for `rolled` as it always has (item 5).
class PreRoll {
  const PreRoll._(
    this._wire, {
    required this.seat,
    required this.value,
    required this.legal,
    required this.k,
    required this.queue,
    required this.legalByFace,
    required this.release,
    required this.offer,
  });

  /// The seat the roll belongs to.
  final int seat;

  /// The face, 1..6.
  final int value;

  /// The tokens that may move with [value]; empty when none may.
  final List<int> legal;

  /// The roll number the `rolled` that follows carries.
  final int k;

  /// The unspent faces after this roll; `[]` when the wire sends none.
  final List<int> queue;

  /// Section 21.1's `legal_by_face`, null when the wire sends none.
  final List<FaceLegal>? legalByFace;

  /// Section 28 rule 2: the roll grants or lapses a yard release.
  final bool release;

  /// Section 30 rule 2, read as `rolled` is read: true only on a release
  /// that is owed (a non-empty [legal]) and offered.
  final bool offer;

  final Map<String, Object?> _wire;

  /// The data of the `rolled` frame this roll stands for, as the server
  /// would send it, with [deadlineMs] in place of the one the server has not
  /// sent yet and no `seq`, `reveal` or `by`.
  Map<String, Object?> rolledData({required int deadlineMs}) {
    return <String, Object?>{..._wire, 'seat': seat, 'deadline_ms': deadlineMs};
  }

  /// True when [data], the `d` of a `rolled` frame, carries the same roll:
  /// the same seat, face, `k`, legal list, queue, per-face legal lists and
  /// release flags. Section 35 item 2 says it always does; a difference is
  /// the server's truth and the caller resyncs (item 5, ruling 7 (e)).
  bool sameRollAs(Map<String, Object?> data) {
    final PreRoll? other = tryParse(data);
    if (other == null) {
      return false;
    }
    return other.seat == seat &&
        other.value == value &&
        other.k == k &&
        other.release == release &&
        other.offer == offer &&
        _sameInts(other.legal, legal) &&
        _sameInts(other.queue, queue) &&
        (data['queue'] != null) == (_wire['queue'] != null) &&
        _sameFaceLegal(other.legalByFace, legalByFace);
  }

  /// [value] read as a `pre` object; null when it is absent or any field it
  /// needs is missing or of the wrong shape.
  static PreRoll? tryParse(Object? value) {
    if (value is! Map<String, Object?>) {
      return null;
    }
    final Object? seat = value['seat'];
    final Object? face = value['value'];
    final Object? k = value['k'];
    final List<int>? legal = _lenientInts(value['legal']);
    if (seat is! int ||
        seat < 0 ||
        seat > 3 ||
        face is! int ||
        face < 1 ||
        face > 6 ||
        k is! int ||
        legal == null) {
      return null;
    }
    final Object? queueRaw = value['queue'];
    final List<int>? queue = queueRaw == null
        ? const <int>[]
        : _lenientInts(queueRaw);
    if (queue == null) {
      return null;
    }
    final Object? byFaceRaw = value['legal_by_face'];
    List<FaceLegal>? legalByFace;
    if (byFaceRaw != null) {
      if (byFaceRaw is! List) {
        return null;
      }
      legalByFace = <FaceLegal>[];
      for (final Object? entry in byFaceRaw) {
        if (entry is! Map<String, Object?>) {
          return null;
        }
        final Object? entryFace = entry['face'];
        final List<int>? tokens = _lenientInts(entry['tokens']);
        if (entryFace is! int || tokens == null) {
          return null;
        }
        legalByFace.add(FaceLegal(face: entryFace, tokens: tokens));
      }
    }
    final bool release = value['release'] == true;
    return PreRoll._(
      Map<String, Object?>.unmodifiable(value),
      seat: seat,
      value: face,
      legal: List<int>.unmodifiable(legal),
      k: k,
      queue: List<int>.unmodifiable(queue),
      legalByFace: legalByFace,
      release: release,
      offer: release && legal.isNotEmpty && value['offer'] == true,
    );
  }
}

List<int>? _lenientInts(Object? value) {
  if (value is! List) {
    return null;
  }
  final List<int> result = <int>[];
  for (final Object? element in value) {
    if (element is! int) {
      return null;
    }
    result.add(element);
  }
  return result;
}

bool _sameInts(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _sameFaceLegal(List<FaceLegal>? a, List<FaceLegal>? b) {
  if (a == null || b == null) {
    return a == null && b == null;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i].face != b[i].face || !_sameInts(a[i].tokens, b[i].tokens)) {
      return false;
    }
  }
  return true;
}

class TurnState {
  const TurnState({
    required this.seat,
    required this.phase,
    required this.deadlineMs,
    required this.k,
    this.value,
    this.legal,
    this.sixes,
    this.queue = const <int>[],
    this.legalByFace,
    this.segmentMs,
    this.settling = false,
    this.release = false,
    this.offer = false,
    this.banked,
    this.graceMs,
    this.pre,
  });

  final int seat;
  final TurnPhase phase;
  final int deadlineMs;
  final int k;
  final int? value;
  final List<int>? legal;
  final int? sixes;

  /// docs/PROTOCOL.md section 21.1: the unspent faces in roll order. `[]`
  /// when the wire sends none, which is every server built before the roll
  /// queue and a finished game under one that has it.
  final List<int> queue;

  /// docs/PROTOCOL.md section 21.1: present only in `await_move` under the
  /// roll queue. Null when the wire sends none.
  final List<FaceLegal>? legalByFace;

  /// docs/PROTOCOL.md section 26 rule 4: the budget of the segment
  /// [deadlineMs] counts down, 10 000 for an away seat and the full
  /// `rules.turn_seconds * 1000` otherwise. Null when the wire sends none
  /// (a server built before section 26), and the caller then falls back to
  /// `rules.turn_seconds`.
  final int? segmentMs;

  /// C-579 D4: true only on the placeholder the controller builds for a
  /// `moved` or a `turn_passed`, which lives until the `turn` frame the
  /// server sends right behind it. Says "not known yet". Never on the wire.
  final bool settling;

  /// docs/PROTOCOL.md section 28 rule 2: true while a yard release is owed
  /// (phase `await_move`, `legal` the releasable tokens, no `value`), or on
  /// the turn a lapsed release leaves until the `turn_passed` behind it.
  /// False when the wire sends none.
  final bool release;

  /// docs/PROTOCOL.md section 30 rule 2: true only while the shared release
  /// is offered and the seat's take-or-decline answer is pending. False when
  /// the wire sends none and on a lapse.
  final bool offer;

  /// docs/PROTOCOL.md section 30 rule 5: on a `turn` frame, the sixes the
  /// seat was granted that now sit in [queue]. Null when the wire sends none.
  final int? banked;

  /// docs/PROTOCOL.md section 29 rule 3: the milliseconds the next seat's
  /// clock still waits before it starts counting [deadlineMs]. Null when the
  /// wire sends none (no grace, or a `2026-10` room).
  final int? graceMs;

  /// docs/PROTOCOL.md section 35 item 1: the roll in hand for the seat on
  /// turn, in `await_roll`, on that seat's own socket only. Null everywhere
  /// else, and on a server that sends none.
  final PreRoll? pre;

  factory TurnState.fromJson(Map<String, Object?> json) {
    final int seat = _reqInt(json, 'seat');
    if (seat < 0 || seat > 3) {
      throw const SnapshotFormatException('seat');
    }
    final TurnPhase phase = _reqTurnPhase(json, 'phase');
    final int deadlineMs = _reqInt(json, 'deadline_ms');
    final int k = _reqInt(json, 'k');
    final int? value = _optInt(json, 'value');
    final List<int>? legal = _optIntList(json, 'legal');
    final int? sixes = _optInt(json, 'sixes');
    final List<int> queue = _optIntList(json, 'queue') ?? const <int>[];
    final List<FaceLegal>? legalByFace = _optFaceLegalList(
      json,
      'legal_by_face',
    );
    final int? segmentMs = _optInt(json, 'segment_ms');
    final bool release = _optBool(json, 'release') ?? false;
    final bool offer = _optBool(json, 'offer') ?? false;
    final int? banked = _optInt(json, 'banked');
    final int? graceMs = _optInt(json, 'grace_ms');
    final PreRoll? pre = phase == TurnPhase.awaitRoll
        ? PreRoll.tryParse(json['pre'])
        : null;

    return TurnState(
      seat: seat,
      phase: phase,
      deadlineMs: deadlineMs,
      k: k,
      value: value,
      legal: legal,
      sixes: sixes,
      queue: queue,
      legalByFace: legalByFace,
      segmentMs: segmentMs,
      release: release,
      offer: offer,
      banked: banked,
      graceMs: graceMs,
      pre: pre,
    );
  }
}

/// docs/PROTOCOL.md section 16.6: null outside a rematch LOBBY, otherwise
/// the requester (`by`) and the seats that have accepted so far (`ready`,
/// ascending seat order, always containing `by` unless `by` has since
/// left).
class RematchState {
  const RematchState({required this.by, required this.ready});

  final int by;
  final List<int> ready;

  factory RematchState.fromJson(Map<String, Object?> json) {
    final int by = _reqInt(json, 'by');
    if (by < 0 || by > 3) {
      throw const SnapshotFormatException('by');
    }
    final List<int> ready = _reqIntList(json, 'ready');
    for (final int seat in ready) {
      if (seat < 0 || seat > 3) {
        throw const SnapshotFormatException('ready');
      }
    }
    return RematchState(by: by, ready: ready);
  }
}

class RoomSnapshot {
  const RoomSnapshot({
    required this.code,
    required this.state,
    required this.hostSeat,
    required this.players,
    required this.rules,
    required this.chainCommit,
    required this.chainIndex,
    required this.gameId,
    required this.clientSeeds,
    required this.seats,
    required this.turn,
    required this.winner,
    this.verifyUrl,
    this.recentRolls = const <(int k, int face)>[],
    this.recentRollSeats = const <int>[],
    this.rematch,
    this.lastSpentFace,
    this.placings = const <int>[],
    this.retired = const <int>[],
    this.linkId = '',
    this.guestApproval = false,
    this.knocks = const <Knock>[],
    this.open = false,
    this.fillMs,
    required this.seq,
  });

  final String code;
  final RoomState state;
  final int hostSeat;
  final int players;
  final RulesConfig rules;
  final String chainCommit;
  final int chainIndex;
  final String? gameId;
  final String? clientSeeds;
  final List<SeatState> seats;

  /// Null in LOBBY only. Non-null in PLAYING and in FINISHED.
  /// docs/PROTOCOL.md section 14.2.
  final TurnState? turn;

  final int? winner;

  /// Client-only. The `verify_url` from a well-formed `game_over` (and
  /// from a snapshot that happens to carry the same key). Not required on
  /// the wire snapshot; [fromJson] records it when present.
  final String? verifyUrl;

  /// Client-only ring of the last three `(k, face)` pairs from `rolled`.
  /// Not a snapshot wire field; [fromJson] always starts this empty.
  final List<(int k, int face)> recentRolls;

  /// Client-only, C-601. The seat that rolled each entry of [recentRolls]:
  /// entry i is the `rolled` frame's `seat` for `recentRolls[i]`, same
  /// length and order. Not a snapshot wire field; [fromJson] always starts
  /// this empty, and every place that resets [recentRolls] resets this too.
  final List<int> recentRollSeats;

  /// docs/PROTOCOL.md section 16.6. Present on the wire in every state, but
  /// decoded here the way every other optional field is: a missing key and
  /// an explicit `null` both read as null, and only a key present with the
  /// wrong shape throws. Non-null only in a rematch LOBBY.
  final RematchState? rematch;

  /// Client-only. docs/PROTOCOL.md section 21.1, A4: the face spent by the
  /// most recent `moved` that carried one. Null until that first arrives,
  /// and reset to null by the next `rolled` -- set by
  /// `RoomController._reduceMoved` and `RoomController._reduceRolled`, never
  /// by this decoder. Not a snapshot wire field; [fromJson] always starts
  /// this null, the same rule [recentRolls] follows.
  final int? lastSpentFace;

  /// docs/PROTOCOL.md section 28 rule 3: the seats that have finished, in
  /// place order (and, in a finished game, the last seat standing too). Empty
  /// when the wire sends none, which is every `2026-10` room.
  final List<int> placings;

  /// docs/PROTOCOL.md section 28 rule 4: the seats retired from the game, in
  /// retirement order. Empty when the wire sends none.
  final List<int> retired;

  /// docs/PROTOCOL.md section 31 item 1. Empty string from an old server.
  final String linkId;

  /// docs/PROTOCOL.md section 31 item 5. False when the key is absent.
  final bool guestApproval;

  /// docs/PROTOCOL.md section 31 item 3: the open knocks, host's snapshot
  /// only. Empty when none or when the key is absent.
  final List<Knock> knocks;

  /// docs/PROTOCOL.md section 33 item 1: an open room, one the server may
  /// seat strangers in from the waiting line. False when the key is absent.
  final bool open;

  /// docs/PROTOCOL.md section 34 item 3: in the host's snapshot of an open
  /// LOBBY with a free seat, the milliseconds left until `fill_computer` is
  /// allowed (0 once it is). Null when the key is absent.
  final int? fillMs;

  final int seq;

  /// No cross-field consistency is checked here. docs/PROTOCOL.md section 10
  /// makes the server authoritative and the client a renderer: this decoder
  /// does not require `turn` to be null in LOBBY, does not require `winner`
  /// to be set in FINISHED, and does not require `value`, `legal` and
  /// `sixes` to be absent under `await_roll`. If those fields arrive, they
  /// are recorded as they arrived. Type safety is this function's job;
  /// game-state coherence is the server's.
  factory RoomSnapshot.fromJson(Map<String, Object?> json) {
    final String code = _reqString(json, 'code');
    final RoomState state = _reqRoomState(json, 'state');

    // -1 is a room with nobody left to host it (section 28 rule 4).
    final int hostSeat = _reqInt(json, 'host_seat');
    if (hostSeat < -1 || hostSeat > 3) {
      throw const SnapshotFormatException('host_seat');
    }

    final int players = _reqInt(json, 'players');
    if (players < 2 || players > 4) {
      throw const SnapshotFormatException('players');
    }

    final Map<String, Object?> rulesJson = _reqObject(json, 'rules');
    final RulesConfig rules = RulesConfig.fromJson(rulesJson);

    final String chainCommit = _reqString(json, 'chain_commit');
    final int chainIndex = _reqInt(json, 'chain_index');
    final String? gameId = _optString(json, 'game_id');
    final String? clientSeeds = _optString(json, 'client_seeds');

    final Object? seatsValue = json['seats'];
    if (seatsValue is! List) {
      throw const SnapshotFormatException('seats');
    }
    final List<SeatState> seats = <SeatState>[];
    for (final Object? seatJson in seatsValue) {
      if (seatJson is! Map<String, Object?>) {
        throw const SnapshotFormatException('seats');
      }
      seats.add(SeatState.fromJson(seatJson));
    }

    TurnState? turn;
    final Object? turnValue = json['turn'];
    if (turnValue != null) {
      if (turnValue is! Map<String, Object?>) {
        throw const SnapshotFormatException('turn');
      }
      turn = TurnState.fromJson(turnValue);
    }

    final int? winner = _optInt(json, 'winner');
    if (winner != null && (winner < 0 || winner > 3)) {
      throw const SnapshotFormatException('winner');
    }

    final String? verifyUrl = _optString(json, 'verify_url');

    RematchState? rematch;
    final Object? rematchValue = json['rematch'];
    if (rematchValue != null) {
      if (rematchValue is! Map<String, Object?>) {
        throw const SnapshotFormatException('rematch');
      }
      rematch = RematchState.fromJson(rematchValue);
    }

    final List<int> placings = _optSeatList(json, 'placings');
    final List<int> retired = _optSeatList(json, 'retired');

    final String linkId = _optString(json, 'link_id') ?? '';
    final bool guestApproval = _optBool(json, 'guest_approval') ?? false;
    final List<Knock> knocks = <Knock>[];
    final Object? knocksValue = json['knocks'];
    if (knocksValue != null) {
      if (knocksValue is! List) {
        throw const SnapshotFormatException('knocks');
      }
      for (final Object? knockJson in knocksValue) {
        if (knockJson is! Map<String, Object?>) {
          throw const SnapshotFormatException('knocks');
        }
        knocks.add(Knock.fromJson(knockJson));
      }
    }

    final bool open = _optBool(json, 'open') ?? false;
    final int? fillMs = _optInt(json, 'fill_ms');
    if (fillMs != null && fillMs < 0) {
      throw const SnapshotFormatException('fill_ms');
    }

    final int seq = _reqInt(json, 'seq');

    return RoomSnapshot(
      code: code,
      state: state,
      hostSeat: hostSeat,
      players: players,
      rules: rules,
      chainCommit: chainCommit,
      chainIndex: chainIndex,
      gameId: gameId,
      clientSeeds: clientSeeds,
      seats: seats,
      turn: turn,
      winner: winner,
      verifyUrl: verifyUrl,
      rematch: rematch,
      placings: placings,
      retired: retired,
      linkId: linkId,
      guestApproval: guestApproval,
      knocks: knocks,
      open: open,
      fillMs: fillMs,
      seq: seq,
    );
  }

  /// A copy with the given fields replaced. Every omitted parameter keeps
  /// this instance's value; there is no way to null out [gameId],
  /// [clientSeeds], [turn], [winner] or [verifyUrl] through this method,
  /// because nothing that constructs a [RoomSnapshot] copy today needs to.
  ///
  /// [lastSpentFace] and [rematch] are the exceptions: omitting them and
  /// passing them as `null` are different calls. Passing nothing at all keeps
  /// the current value; passing `null` explicitly sets it to null.
  /// `_reduceRolled` (A3) puts [lastSpentFace] back to null on every roll, and
  /// `_reduceGameStarted` clears [rematch] because docs/PROTOCOL.md sections
  /// 16.4 and 16.6 make it non-null only in a rematch LOBBY. A `room` frame
  /// that carries a different [rematch] still replaces the whole snapshot
  /// with a fresh [RoomSnapshot.fromJson].
  RoomSnapshot copyWith({
    String? code,
    RoomState? state,
    int? hostSeat,
    int? players,
    RulesConfig? rules,
    String? chainCommit,
    int? chainIndex,
    String? gameId,
    String? clientSeeds,
    List<SeatState>? seats,
    TurnState? turn,
    int? winner,
    String? verifyUrl,
    List<(int k, int face)>? recentRolls,
    List<int>? recentRollSeats,
    Object? rematch = _unset,
    Object? lastSpentFace = _unset,
    List<int>? placings,
    List<int>? retired,
    String? linkId,
    bool? guestApproval,
    List<Knock>? knocks,
    bool? open,
    int? fillMs,
    int? seq,
  }) {
    return RoomSnapshot(
      code: code ?? this.code,
      state: state ?? this.state,
      hostSeat: hostSeat ?? this.hostSeat,
      players: players ?? this.players,
      rules: rules ?? this.rules,
      chainCommit: chainCommit ?? this.chainCommit,
      chainIndex: chainIndex ?? this.chainIndex,
      gameId: gameId ?? this.gameId,
      clientSeeds: clientSeeds ?? this.clientSeeds,
      seats: seats ?? this.seats,
      turn: turn ?? this.turn,
      winner: winner ?? this.winner,
      verifyUrl: verifyUrl ?? this.verifyUrl,
      recentRolls: recentRolls ?? this.recentRolls,
      recentRollSeats: recentRollSeats ?? this.recentRollSeats,
      rematch: identical(rematch, _unset)
          ? this.rematch
          : rematch as RematchState?,
      lastSpentFace: identical(lastSpentFace, _unset)
          ? this.lastSpentFace
          : lastSpentFace as int?,
      placings: placings ?? this.placings,
      retired: retired ?? this.retired,
      linkId: linkId ?? this.linkId,
      guestApproval: guestApproval ?? this.guestApproval,
      knocks: knocks ?? this.knocks,
      open: open ?? this.open,
      fillMs: fillMs ?? this.fillMs,
      seq: seq ?? this.seq,
    );
  }
}

/// Sentinel distinguishing "omitted" from "explicitly null" for
/// [RoomSnapshot.copyWith]'s [RoomSnapshot.lastSpentFace] and
/// [RoomSnapshot.rematch] parameters.
const Object _unset = Object();

// --- decoding helpers -------------------------------------------------
//
// Every one of these throws SnapshotFormatException naming the offending
// key and never lets a cast failure or a TypeError escape. `_req*` is for a
// field whose Dart type is non-nullable: missing, explicit null, or the
// wrong runtime type all throw. `_opt*` is for a field whose Dart type is
// nullable: missing or explicit null both decode to null, and only the
// wrong runtime type throws. Unknown keys elsewhere in the map are never
// inspected, so they are implicitly ignored.
//
// JSON integers arriving as a double with a zero fraction (`1.0` rather
// than `1`) are rejected by the plain `is! int` check below rather than
// coerced: the server always sends `int`, and accepting `1.0` would hide a
// producer that has drifted.

SeatVia _seatViaOf(Object? value) {
  switch (value) {
    case 'host':
      return SeatVia.host;
    case 'link':
      return SeatVia.link;
    case 'code':
      return SeatVia.code;
    case 'approved':
      return SeatVia.approved;
    case 'public':
      return SeatVia.public;
    case 'bot':
      return SeatVia.bot;
    default:
      return SeatVia.unknown;
  }
}

int _reqInt(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! int) {
    throw SnapshotFormatException(key);
  }
  return value;
}

int? _optInt(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! int) {
    throw SnapshotFormatException(key);
  }
  return value;
}

bool? _optBool(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! bool) {
    throw SnapshotFormatException(key);
  }
  return value;
}

String _reqString(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! String) {
    throw SnapshotFormatException(key);
  }
  return value;
}

String? _optString(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw SnapshotFormatException(key);
  }
  return value;
}

bool _reqBool(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! bool) {
    throw SnapshotFormatException(key);
  }
  return value;
}

Map<String, Object?> _reqObject(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! Map<String, Object?>) {
    throw SnapshotFormatException(key);
  }
  return value;
}

List<int> _reqIntList(
  Map<String, Object?> json,
  String key, {
  int? exactLength,
}) {
  final Object? value = json[key];
  if (value is! List) {
    throw SnapshotFormatException(key);
  }
  if (exactLength != null && value.length != exactLength) {
    throw SnapshotFormatException(key);
  }
  final List<int> result = <int>[];
  for (final Object? element in value) {
    if (element is! int) {
      throw SnapshotFormatException(key);
    }
    result.add(element);
  }
  return result;
}

List<int>? _optIntList(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  return _reqIntList(json, key);
}

/// A list of seats, each 0..3. Missing or explicit null decodes to `[]`;
/// the wrong shape or a seat out of range throws.
List<int> _optSeatList(Map<String, Object?> json, String key) {
  final List<int>? seats = _optIntList(json, key);
  if (seats == null) {
    return const <int>[];
  }
  for (final int seat in seats) {
    if (seat < 0 || seat > 3) {
      throw SnapshotFormatException(key);
    }
  }
  return seats;
}

/// docs/PROTOCOL.md section 21.1, `legal_by_face`: `[{"face": int, "tokens":
/// [int]}]`. Missing or explicit null decodes to null; present with the
/// wrong shape throws, same as every other `_opt*` helper here.
List<FaceLegal>? _optFaceLegalList(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! List) {
    throw SnapshotFormatException(key);
  }
  final List<FaceLegal> result = <FaceLegal>[];
  for (final Object? element in value) {
    if (element is! Map<String, Object?>) {
      throw SnapshotFormatException(key);
    }
    final int face = _reqInt(element, 'face');
    final List<int> tokens = _reqIntList(element, 'tokens');
    result.add(FaceLegal(face: face, tokens: tokens));
  }
  return result;
}

RoomState _reqRoomState(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! String) {
    throw SnapshotFormatException(key);
  }
  switch (value) {
    case 'LOBBY':
      return RoomState.lobby;
    case 'PLAYING':
      return RoomState.playing;
    case 'FINISHED':
      return RoomState.finished;
    default:
      throw SnapshotFormatException(key);
  }
}

TurnPhase _reqTurnPhase(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value is! String) {
    throw SnapshotFormatException(key);
  }
  switch (value) {
    case 'await_roll':
      return TurnPhase.awaitRoll;
    case 'await_move':
      return TurnPhase.awaitMove;
    case 'finished':
      return TurnPhase.finished;
    default:
      throw SnapshotFormatException(key);
  }
}

SeedOrigin? _optSeedOrigin(Map<String, Object?> json, String key) {
  final Object? value = json[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw SnapshotFormatException(key);
  }
  switch (value) {
    case 'player':
      return SeedOrigin.player;
    case 'server':
      return SeedOrigin.server;
    default:
      throw SnapshotFormatException(key);
  }
}
