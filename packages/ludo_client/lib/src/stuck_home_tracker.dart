// What the game screen holds for the stuck-at-home sticker: the counter
// (stuck_home_counter.dart), the sticker up now and its timer. The screen
// hands it every frame it applies and redraws when told to; it reads only
// frames and the room the client already has, and decides nothing about
// the game.

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'capture_sticker.dart';
import 'net/snapshot.dart';
import 'stuck_home_counter.dart';

class StuckHomeTracker {
  StuckHomeTracker({required this.onChanged, StuckHomeCounter? counter})
    : counter = counter ?? StuckHomeCounter();

  /// Called whenever [shown] changes, so the screen redraws.
  final VoidCallback onChanged;

  final StuckHomeCounter counter;

  StuckSticker? _shown;
  int _serial = 0;
  Timer? _timer;

  /// The sticker up now, or null.
  StuckSticker? get shown => _shown;

  /// One frame the room controller applied, [room] being the room after it.
  /// A live `turn_passed` with no legal move while every unfinished token of
  /// its seat is in the yard counts one more turn for that seat; from the
  /// counter's threshold on, each such turn shows the sticker. Any frame
  /// whose room shows a seat with a token out ends that seat's run. A frame
  /// ignored by a resync ([desynced]) counts nothing, and `game_over` takes
  /// the sticker down for the end card.
  void onFrame({
    required String type,
    required Map<String, Object?> data,
    required RoomSnapshot? room,
    required bool desynced,
  }) {
    if (room == null) {
      return;
    }
    if (type == 'game_over') {
      hide();
    }
    if (type == 'turn_passed' && !desynced && room.state == RoomState.playing) {
      final Object? seat = data['seat'];
      final Object? reason = data['reason'];
      List<int>? tokens;
      for (final SeatState s in room.seats) {
        if (s.seat == seat) {
          tokens = s.tokens;
        }
      }
      if (seat is int && tokens != null) {
        final int count = counter.turnPassed(
          seat: seat,
          reason: reason is String ? reason : null,
          tokens: tokens,
        );
        if (counter.shows(seat)) {
          _show(seat, count);
        }
      }
    }
    for (final SeatState s in room.seats) {
      counter.syncTokens(s.seat, s.tokens);
    }
    final StuckSticker? up = _shown;
    if (up != null && counter.countOf(up.seat) == 0) {
      hide();
    }
  }

  void _show(int seat, int count) {
    _timer?.cancel();
    _serial++;
    final int serial = _serial;
    _shown = StuckSticker(seat: seat, count: count, serial: serial);
    _timer = Timer(kStuckStickerLife, () {
      _timer = null;
      if (_shown?.serial == serial) {
        _shown = null;
        onChanged();
      }
    });
    onChanged();
  }

  /// Takes the sticker down now.
  void hide() {
    _timer?.cancel();
    _timer = null;
    if (_shown == null) {
      return;
    }
    _shown = null;
    onChanged();
  }

  /// A new game: nothing carries over.
  void reset() {
    counter.clear();
    hide();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
