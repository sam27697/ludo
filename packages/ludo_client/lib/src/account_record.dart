// The player's game record and friends (docs/PROTOCOL.md section 44.4), read
// and changed over the account key of section 44.1. Everything here is for a
// signed-in player only: a guest never reaches it, and a player with no key
// gets [RecordProblem.signInAgain] without a request being sent.
//
// The server owns every number. This file only reads them; the one piece of
// arithmetic it does, the progress to the next level, uses the level start of
// section 44.5 (`50 * (level - 1)^2`) and the server's own
// `next_level_points`.

import 'dart:async';
import 'dart:convert';

import 'account.dart';
import 'room_code.dart';

/// Why a record call did not give its answer.
enum RecordProblem {
  /// No key, or the server answered 401 `NO_ACCOUNT`: sign in again.
  signInAgain,

  /// 503 `SIGN_IN_OFF`: the server has accounts switched off.
  signInOff,

  /// 429 `RATE_LIMITED`.
  rateLimited,

  /// The call threw or timed out: no connection.
  offline,

  /// 404 `NO_SUCH_FRIEND`: no account has that code, or the ref is spent,
  /// expired or gone with a server restart.
  noSuchFriend,

  /// 400 `BAD_FRIEND`: the player's own code, or a code of the wrong shape.
  badFriend,

  /// 409 `FRIENDS_FULL`.
  friendsFull,

  /// Anything else: a 500, an answer that cannot be read.
  failed,
}

/// A value, or the reason there is none.
class RecordResult<T> {
  const RecordResult.ok(T this.value) : problem = null;

  const RecordResult.problem(RecordProblem this.problem) : value = null;

  final T? value;
  final RecordProblem? problem;

  bool get ok => problem == null;
}

/// One other seat of a recorded game.
class RecordOpponent {
  const RecordOpponent({required this.name, required this.friend});

  final String name;
  final bool friend;
}

/// One history entry (section 44.2).
class GameRecordEntry {
  const GameRecordEntry({
    required this.atMs,
    required this.seats,
    required this.won,
    required this.placePoints,
    required this.verifyUrl,
    required this.opponents,
  });

  final int atMs;
  final int seats;
  final bool won;
  final int placePoints;

  /// '' when the game's record was not stored.
  final String verifyUrl;
  final List<RecordOpponent> opponents;
}

/// The answer of `GET /account/profile`.
class AccountProfile {
  const AccountProfile({
    required this.name,
    required this.friendCode,
    required this.level,
    required this.points,
    required this.nextLevelPoints,
    required this.wins,
    required this.losses,
    required this.games,
    required this.history,
  });

  final String name;
  final String friendCode;
  final int level;
  final int points;
  final int nextLevelPoints;
  final int wins;
  final int losses;
  final int games;

  /// Newest first.
  final List<GameRecordEntry> history;

  /// The total at which [level] began: `50 * (level - 1)^2` (section 44.5).
  int get levelStartPoints => 50 * (level - 1) * (level - 1);

  /// Points still to earn for the next level, never below zero.
  int get pointsToNextLevel => (nextLevelPoints - points).clamp(0, 1 << 30);

  /// How far through [level] the player is, 0 to 1.
  double get levelProgress {
    final int span = nextLevelPoints - levelStartPoints;
    if (span <= 0) {
      return 0;
    }
    return ((points - levelStartPoints) / span).clamp(0.0, 1.0);
  }
}

/// One friend (section 44.4).
class FriendEntry {
  const FriendEntry({
    required this.id,
    required this.name,
    required this.level,
  });

  final String id;
  final String name;
  final int level;
}

/// The length of a friend code (section 44.3 item 1).
const int kFriendCodeLength = 8;

/// A typed friend code made ready to send: upper case, no spaces or dashes,
/// look-alike letters folded the way room codes are. Null when it is not 8
/// symbols of the room-code alphabet, so a typo is caught before a request.
String? normalizeFriendCode(String raw) {
  final String code = normalizeRoomCode(raw);
  if (code.length != kFriendCodeLength) {
    return null;
  }
  for (final String char in code.split('')) {
    if (!roomCodeAlphabet.contains(char)) {
      return null;
    }
  }
  return code;
}

/// The record routes over [account]'s key, origin and transport.
class AccountRecordApi {
  AccountRecordApi(this.account);

  final AccountService account;

  Future<RecordResult<AccountProfile>> profile() async {
    final RecordResult<Map<String, Object?>> answer = await _call(
      'GET',
      '/account/profile',
    );
    final Map<String, Object?>? json = answer.value;
    if (json == null) {
      return RecordResult<AccountProfile>.problem(answer.problem!);
    }
    final AccountProfile? profile = _readProfile(json);
    return profile == null
        ? const RecordResult<AccountProfile>.problem(RecordProblem.failed)
        : RecordResult<AccountProfile>.ok(profile);
  }

  Future<RecordResult<List<FriendEntry>>> friends() async {
    final RecordResult<Map<String, Object?>> answer = await _call(
      'GET',
      '/account/friends',
    );
    final Map<String, Object?>? json = answer.value;
    if (json == null) {
      return RecordResult<List<FriendEntry>>.problem(answer.problem!);
    }
    final Object? list = json['friends'];
    if (list is! List<Object?>) {
      return const RecordResult<List<FriendEntry>>.problem(
        RecordProblem.failed,
      );
    }
    final List<FriendEntry> out = <FriendEntry>[];
    for (final Object? item in list) {
      final FriendEntry? friend = _readFriend(item);
      if (friend == null) {
        return const RecordResult<List<FriendEntry>>.problem(
          RecordProblem.failed,
        );
      }
      out.add(friend);
    }
    return RecordResult<List<FriendEntry>>.ok(out);
  }

  /// Adds by a typed code. A code of the wrong shape is refused here as
  /// [RecordProblem.badFriend], with no request.
  Future<RecordResult<FriendEntry>> addByCode(String raw) async {
    final String? code = normalizeFriendCode(raw);
    if (code == null) {
      return const RecordResult<FriendEntry>.problem(RecordProblem.badFriend);
    }
    return _add(<String, String>{'code': code});
  }

  /// Adds by a `friend_refs` ref from a finished game (section 44.6 item 5).
  Future<RecordResult<FriendEntry>> addByRef(String ref) =>
      _add(<String, String>{'ref': ref});

  Future<RecordResult<bool>> remove(String id) async {
    final RecordResult<Map<String, Object?>> answer = await _call(
      'POST',
      '/account/friends/remove',
      body: <String, String>{'id': id},
    );
    final Map<String, Object?>? json = answer.value;
    if (json == null) {
      return RecordResult<bool>.problem(answer.problem!);
    }
    final Object? removed = json['removed'];
    return removed is bool
        ? RecordResult<bool>.ok(removed)
        : const RecordResult<bool>.problem(RecordProblem.failed);
  }

  Future<RecordResult<FriendEntry>> _add(Map<String, String> body) async {
    final RecordResult<Map<String, Object?>> answer = await _call(
      'POST',
      '/account/friends/add',
      body: body,
    );
    final Map<String, Object?>? json = answer.value;
    if (json == null) {
      return RecordResult<FriendEntry>.problem(answer.problem!);
    }
    final FriendEntry? friend = _readFriend(json['friend']);
    return friend == null
        ? const RecordResult<FriendEntry>.problem(RecordProblem.failed)
        : RecordResult<FriendEntry>.ok(friend);
  }

  /// One call with the key as bearer. A 401 forgets the key on the device.
  Future<RecordResult<Map<String, Object?>>> _call(
    String method,
    String path, {
    Map<String, String>? body,
  }) async {
    final String? key = account.accountKey;
    if (key == null) {
      return const RecordResult<Map<String, Object?>>.problem(
        RecordProblem.signInAgain,
      );
    }
    final ({int status, String body}) answer;
    try {
      answer = await account
          .http(
            method,
            account.origin.resolve(path),
            jsonBody: body == null ? null : jsonEncode(body),
            bearer: key,
          )
          .timeout(kAccountTimeout);
    } on Object {
      return const RecordResult<Map<String, Object?>>.problem(
        RecordProblem.offline,
      );
    }
    Map<String, Object?>? json;
    try {
      final Object? decoded = jsonDecode(answer.body);
      json = decoded is Map<String, Object?> ? decoded : null;
    } on FormatException {
      json = null;
    }
    if (answer.status == 200) {
      return json == null
          ? const RecordResult<Map<String, Object?>>.problem(
              RecordProblem.failed,
            )
          : RecordResult<Map<String, Object?>>.ok(json);
    }
    final Object? code = json?['code'];
    final RecordProblem problem = switch ((answer.status, code)) {
      (401, _) => RecordProblem.signInAgain,
      (503, 'SIGN_IN_OFF') => RecordProblem.signInOff,
      (429, _) => RecordProblem.rateLimited,
      (404, 'NO_SUCH_FRIEND') => RecordProblem.noSuchFriend,
      (400, 'BAD_FRIEND') => RecordProblem.badFriend,
      (409, _) => RecordProblem.friendsFull,
      _ => RecordProblem.failed,
    };
    if (problem == RecordProblem.signInAgain) {
      await account.forgetAccountKey();
    }
    return RecordResult<Map<String, Object?>>.problem(problem);
  }
}

int? _int(Map<String, Object?> json, String key) {
  final Object? v = json[key];
  return v is int ? v : null;
}

String? _string(Map<String, Object?> json, String key) {
  final Object? v = json[key];
  return v is String ? v : null;
}

FriendEntry? _readFriend(Object? item) {
  if (item is! Map<String, Object?>) {
    return null;
  }
  final String? id = _string(item, 'id');
  final String? name = _string(item, 'name');
  final int? level = _int(item, 'level');
  if (id == null || name == null || level == null) {
    return null;
  }
  return FriendEntry(id: id, name: name, level: level);
}

AccountProfile? _readProfile(Map<String, Object?> json) {
  final String? name = _string(json, 'name');
  final String? code = _string(json, 'friend_code');
  final int? level = _int(json, 'level');
  final int? points = _int(json, 'points');
  final int? next = _int(json, 'next_level_points');
  final int? wins = _int(json, 'wins');
  final int? losses = _int(json, 'losses');
  final int? games = _int(json, 'games');
  final Object? history = json['history'];
  if (name == null ||
      code == null ||
      level == null ||
      points == null ||
      next == null ||
      wins == null ||
      losses == null ||
      games == null ||
      history is! List<Object?>) {
    return null;
  }
  final List<GameRecordEntry> entries = <GameRecordEntry>[];
  for (final Object? item in history) {
    if (item is! Map<String, Object?>) {
      return null;
    }
    final int? at = _int(item, 'at_ms');
    final int? seats = _int(item, 'seats');
    final Object? won = item['won'];
    final int? placePoints = _int(item, 'place_points');
    final String? verify = _string(item, 'verify_url');
    final Object? opponents = item['opponents'];
    if (at == null ||
        seats == null ||
        won is! bool ||
        placePoints == null ||
        verify == null ||
        opponents is! List<Object?>) {
      return null;
    }
    final List<RecordOpponent> others = <RecordOpponent>[];
    for (final Object? o in opponents) {
      if (o is! Map<String, Object?>) {
        return null;
      }
      final String? oName = _string(o, 'name');
      final Object? friend = o['friend'];
      if (oName == null || friend is! bool) {
        return null;
      }
      others.add(RecordOpponent(name: oName, friend: friend));
    }
    entries.add(
      GameRecordEntry(
        atMs: at,
        seats: seats,
        won: won,
        placePoints: placePoints,
        verifyUrl: verify,
        opponents: others,
      ),
    );
  }
  return AccountProfile(
    name: name,
    friendCode: code,
    level: level,
    points: points,
    nextLevelPoints: next,
    wins: wins,
    losses: losses,
    games: games,
    history: entries,
  );
}
