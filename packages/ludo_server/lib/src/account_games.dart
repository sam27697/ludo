// docs/PROTOCOL.md section 44.6: the game socket's side of the player game
// record. A seat carries the account hash its socket presented with
// `account_key`; when the game ends, every signed-in seat still playing gets
// one history entry (44.2), its counters and its points (44.5), and a friend
// ref (44.3.4) for each other recorded seat. Log lines name an outcome and
// a count, never a key, a hash, a code or a name.

import 'dart:io' show FileSystemException, ProcessException;

import 'account_store.dart';
import 'clock.dart';
import 'friend_refs.dart';
import 'room.dart';

class AccountGames {
  AccountGames({
    required AccountStore store,
    required FriendRefs refs,
    required Clock clock,
  })  : _store = store,
        _refs = refs,
        _clock = clock;

  final AccountStore _store;
  final FriendRefs _refs;
  final Clock _clock;

  /// The account hash [rawKey] belongs to, or null for anything that is not
  /// a known key (section 44.6: an unknown key is ignored, never an error).
  /// A store failure reads as no account.
  String? accountForKey(Object? rawKey) {
    if (rawKey is! String || rawKey.isEmpty || rawKey.length > 128) {
      return null;
    }
    try {
      return _store.accountForKey(rawKey);
    } on FileSystemException {
      return null;
    } on ProcessException {
      return null;
    }
  }

  /// Gives [seat] of [room] the account [rawKey] names. Section 44.5: one
  /// account, one seat, so an account another seat of the room already holds
  /// leaves this seat a guest. [rawKey] null makes the seat a guest.
  void attach(Room room, Seat seat, Object? rawKey) {
    String? hash = accountForKey(rawKey);
    if (hash != null &&
        room.seats.any(
          (Seat other) => !identical(other, seat) && other.accountHash == hash,
        )) {
      hash = null;
    }
    seat.accountHash = hash;
  }

  /// Records the game [room] just finished, won by [winnerSeat]. Returns the
  /// friend refs for `game_over`, keyed by the receiving seat's token. A
  /// store failure for one account is logged and skips only that account.
  Map<String, List<Map<String, Object?>>> recordGame(
    Room room, {
    required int winnerSeat,
    required String verifyUrl,
  }) {
    final Set<int> retired = <int>{...?room.game?.retired};
    final List<Seat> seats = List<Seat>.of(room.seats)
      ..sort((Seat a, Seat b) => a.seat.compareTo(b.seat));
    final List<Seat> recorded = <Seat>[
      for (final Seat s in seats)
        if (s.accountHash != null && s.bot == null && !retired.contains(s.seat))
          s,
    ];
    if (recorded.isEmpty) {
      return const <String, List<Map<String, Object?>>>{};
    }
    final int atMs = _clock.now.millisecondsSinceEpoch;
    int ok = 0;
    int failed = 0;
    for (final Seat me in recorded) {
      final String hash = me.accountHash!;
      try {
        final Map<String, Object?>? doc = _store.read(hash);
        if (doc == null) {
          failed++;
          continue;
        }
        final Set<String> friends = <String>{
          for (final Object? f in doc['friends']! as List<Object?>)
            if (f is String) f,
        };
        final List<Seat> others = <Seat>[
          for (final Seat s in seats)
            if (!identical(s, me)) s,
        ];
        _store.recordGame(
          hash,
          atMs: atMs,
          seats: seats.length,
          won: me.seat == winnerSeat,
          rolled: room.rollCount > 0,
          humanOpponents: others.where((Seat s) => s.bot == null).length,
          verifyUrl: verifyUrl,
          opponents: <({String name, bool friend})>[
            for (final Seat s in others)
              (
                name: s.name,
                friend:
                    s.accountHash != null && friends.contains(s.accountHash),
              ),
          ],
        );
        ok++;
      } on FileSystemException {
        failed++;
      } on ProcessException {
        failed++;
      } on StateError {
        failed++;
      }
    }
    // ignore: avoid_print
    print('account_record outcome=${failed == 0 ? 'ok' : 'store_failed'} '
        'recorded=$ok failed=$failed');
    return <String, List<Map<String, Object?>>>{
      for (final Seat me in recorded)
        if (recorded.length > 1)
          me.seatToken: <Map<String, Object?>>[
            for (final Seat other in recorded)
              if (!identical(other, me))
                <String, Object?>{
                  'seat': other.seat,
                  'ref': _refs.mint(me.accountHash!, other.accountHash!),
                },
          ],
    };
  }
}
