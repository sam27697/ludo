// docs/PROTOCOL.md section 54: the server's own counts of how the game is
// used. Daily totals that name nobody and, for each install that played, a
// keyed hash with the days it played on.
//
// The hash is HMAC-SHA256 under LUDO_METRICS_SALT, a key of its own, so an
// entry here can never be matched to a strike record or an account. No name,
// room code, IP address, country or account ever reaches this file, and no
// hash ever reaches a log line, a frame or `weekly.json`. Nothing is sent
// anywhere. Time comes from the injected `Clock`.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'clock.dart';

/// The shortest `LUDO_METRICS_SALT` the server accepts.
const int minMetricsSaltLength = 32;

/// The files inside `LUDO_METRICS_DIR`: the store, and the weekly totals a
/// report reads.
const String metricsFileName = 'metrics.json';
const String metricsWeeklyFileName = 'weekly.json';

/// Item 5: a device entry goes this many days after its last game.
const int metricsDeviceDays = 60;

/// Item 5: how long one day's totals and one week's row are kept.
const int _countDays = 90;
const int _weekRows = 104;

/// Item 4: a week's row is worked out again until the seven days after its
/// last player have passed, then it stands.
const int _openWeekDays = 21;

/// Item 4: a day is a day in Damascus, UTC+3 all year.
const int _dayOffsetMs = 3 * 60 * 60 * 1000;
const int _dayMs = 24 * 60 * 60 * 1000;

const int _saveEveryMs = 60 * 1000;
const int _maxDevices = 100000;

final RegExp _whitespace = RegExp(r'\s');

/// The three kinds of room, `Room.mode`.
const String modeFriends = 'friends';
const String modeOpen = 'open';
const String modeComputer = 'computer';
const List<String> _modes = <String>[modeFriends, modeOpen, modeComputer];

class _Device {
  _Device(this.first, this.days);

  /// The first day it played; kept when [days] forgets it.
  final int first;

  /// The days it played on, ascending, at most [metricsDeviceDays] back.
  final List<int> days;
}

/// The counts and their store. Every change is held in memory and written at
/// most once a minute (temporary file, then rename), so counting never puts
/// a disk write between a player and a move.
class MetricsStore {
  /// Throws a [FormatException] naming the variable for a bad [salt], and a
  /// [FileSystemException] for a [dir] that cannot be written to.
  MetricsStore({
    required Clock clock,
    required String dir,
    required String salt,
    void Function(String line)? log,
  })  : _clock = clock,
        _dir = dir,
        _log = log ?? _printLine {
    if (salt.length < minMetricsSaltLength || salt.contains(_whitespace)) {
      throw const FormatException(
        'LUDO_METRICS_SALT is too short or holds whitespace: it must be at '
        'least $minMetricsSaltLength characters with none of them whitespace',
      );
    }
    _hmac = Hmac(sha256, utf8.encode(salt));
    _since = _today;
    _sweptDay = _today;
    _lastSaveMs = _nowMs;
    _load();
  }

  final Clock _clock;
  final String _dir;
  final void Function(String line) _log;
  late final Hmac _hmac;

  late int _since;
  late int _sweptDay;
  late int _lastSaveMs;
  bool _dirty = false;
  bool _closed = false;

  final Map<int, Map<String, int>> _days = <int, Map<String, int>>{};
  final Map<String, _Device> _devices = <String, _Device>{};
  final Map<int, Map<String, Object?>> _weeks = <int, Map<String, Object?>>{};

  static void _printLine(String line) {
    // ignore: avoid_print
    print(line);
  }

  int get _nowMs => _clock.now.millisecondsSinceEpoch;
  int get _today => (_nowMs + _dayOffsetMs) ~/ _dayMs;

  /// The first day of the Tuesday to Monday week [day] is in. Day 0 is
  /// Thursday 1 January 1970.
  static int _weekStart(int day) => day - (day + 2) % 7;

  static String _dateOf(int day) => DateTime.fromMillisecondsSinceEpoch(
        day * _dayMs,
        isUtc: true,
      ).toIso8601String().substring(0, 10);

  // -------------------------------------------------------------------
  // The events, item 2
  // -------------------------------------------------------------------

  void roomCreated({required String mode, required int seats}) =>
      _count('room_created mode=$mode seats=$seats');

  void playerJoined({required String via}) => _count('player_joined via=$via');

  /// [installs] holds one entry per human seat, null for a seat whose app
  /// sent no install id.
  void gameStarted({
    required String mode,
    required List<String?> installs,
    required int computers,
    required bool rematch,
  }) {
    _count(
      'game_started mode=$mode humans=${installs.length} '
      'computers=$computers rematch=${rematch ? 1 : 0}',
    );
    for (final String? install in installs) {
      if (install == null || !_played(install)) {
        _count('player_without_id');
      }
    }
  }

  void gameFinished({
    required String mode,
    required Duration length,
    required int rolls,
  }) {
    _count('game_finished mode=$mode');
    _count('finished_minutes mode=$mode', length.inMinutes);
    _count('finished_rolls mode=$mode', rolls);
  }

  /// [reason] is `absence` (every other player left), `idle` (nobody was
  /// connected any more) or `restart` (the server stopped).
  void gameAbandoned({
    required String mode,
    required String reason,
    required Duration length,
    required int rolls,
  }) {
    _count('game_abandoned mode=$mode reason=$reason');
    _count('abandoned_minutes mode=$mode', length.inMinutes);
    _count('abandoned_rolls mode=$mode', rolls);
  }

  void lobbyExpired({
    required String mode,
    required int humans,
    required bool rematch,
  }) =>
      _count(
        'lobby_expired mode=$mode humans=$humans '
        'rematch=${rematch ? 1 : 0}',
      );

  /// [lost] is a connection the network ended (an unanswered ping, a reset, no
  /// close frame); otherwise the app closed it.
  void connectionLost({required String mode, required bool lost}) =>
      _count('connection_lost mode=$mode by=${lost ? 'network' : 'app'}');

  void connectionResumed({required String mode}) =>
      _count('connection_resumed mode=$mode');

  void _count(String key, [int by = 1]) {
    if (_closed || by == 0) {
      return;
    }
    final Map<String, int> day = _days.putIfAbsent(
      _today,
      () => <String, int>{},
    );
    day[key] = (day[key] ?? 0) + by;
    _dirty = true;
  }

  /// Notes that [install] played today. False when the store is full.
  bool _played(String install) {
    if (_closed) {
      return true;
    }
    final int today = _today;
    final String key = _hmac.convert(utf8.encode(install)).toString();
    final _Device? held = _devices[key];
    if (held == null) {
      if (_devices.length >= _maxDevices) {
        return false;
      }
      _devices[key] = _Device(today, <int>[today]);
      _dirty = true;
    } else if (!held.days.contains(today)) {
      held.days
        ..add(today)
        ..sort();
      _dirty = true;
    }
    return true;
  }

  // -------------------------------------------------------------------
  // Housekeeping
  // -------------------------------------------------------------------

  /// Rides the registry's housekeeping sweep: item 5's deletes when the day
  /// turns, and the write that is owed.
  void sweep() {
    if (_closed) {
      return;
    }
    if (_today != _sweptDay) {
      _sweptDay = _today;
      _dirty = true;
      _expire();
    }
    if (_dirty && _nowMs - _lastSaveMs >= _saveEveryMs) {
      _save();
    }
  }

  /// Writes what is owed and counts nothing from here on, so the sockets a
  /// stopping server closes are not counted as lost connections.
  void close() {
    if (_closed) {
      return;
    }
    _save();
    _closed = true;
  }

  void _expire() {
    final int today = _today;
    // The rows still open are worked out from what is about to be deleted.
    _workOutWeeks();
    _days.removeWhere((int day, Object? _) => day <= today - _countDays);
    for (final _Device device in _devices.values) {
      device.days.removeWhere((int day) => day <= today - metricsDeviceDays);
    }
    _devices.removeWhere((String _, _Device device) => device.days.isEmpty);
    final List<int> starts = _weeks.keys.toList()..sort();
    while (starts.length > _weekRows) {
      _weeks.remove(starts.removeAt(0));
    }
  }

  // -------------------------------------------------------------------
  // The weekly rows, item 4
  // -------------------------------------------------------------------

  void _workOutWeeks() {
    final int today = _today;
    for (int start = _weekStart(today);
        start > today - _openWeekDays - 7 && start + 7 > _since;
        start -= 7) {
      _weeks[start] = _weekRow(start, today);
    }
  }

  Map<String, Object?> _weekRow(int start, int today) {
    int players = 0;
    int fresh = 0;
    int backDay1 = 0;
    int backDay7 = 0;
    int backWithin7 = 0;
    bool inWeek(int day) => day >= start && day < start + 7;
    for (final _Device device in _devices.values) {
      if (device.days.any(inWeek)) {
        players++;
      }
      final int first = device.first;
      if (!inWeek(first)) {
        continue;
      }
      fresh++;
      if (device.days.contains(first + 1)) {
        backDay1++;
      }
      if (device.days.contains(first + 7)) {
        backDay7++;
      }
      if (device.days.any((int d) => d > first && d <= first + 7)) {
        backWithin7++;
      }
    }
    int sum(String event, [String? field]) {
      int total = 0;
      for (int day = start; day < start + 7; day++) {
        for (final MapEntry<String, int> e
            in (_days[day] ?? const <String, int>{}).entries) {
          final List<String> parts = e.key.split(' ');
          if (parts.first == event &&
              (field == null || field.split(' ').every(parts.contains))) {
            total += e.value;
          }
        }
      }
      return total;
    }

    return <String, Object?>{
      'from': _dateOf(start),
      'to': _dateOf(start + 6),
      // False for a week still running or one counting began inside of.
      'full_week': today >= start + 7 && start >= _since,
      'players': players,
      'new_players': fresh,
      'back_day_1': backDay1,
      'back_day_7': backDay7,
      'back_within_7_days': backWithin7,
      // Day 7 of the week's last new player has passed.
      'back_final': today >= start + 14,
      'friend_rooms': sum('room_created', 'mode=$modeFriends'),
      'friend_rooms_played': sum('game_started', 'mode=$modeFriends rematch=0'),
      'games': <String, Object?>{
        for (final String mode in _modes)
          mode: <String, Object?>{
            'started': sum('game_started', 'mode=$mode'),
            'finished': sum('game_finished', 'mode=$mode'),
            'abandoned': sum('game_abandoned', 'mode=$mode'),
            'finished_minutes': sum('finished_minutes', 'mode=$mode'),
          },
      },
      'connections_lost': sum('connection_lost'),
      'connections_lost_network': sum('connection_lost', 'by=network'),
      'connections_resumed': sum('connection_resumed'),
      'players_without_id': sum('player_without_id'),
    };
  }

  // -------------------------------------------------------------------
  // The files
  // -------------------------------------------------------------------

  File get _file => File('$_dir/$metricsFileName');

  void _load() {
    Directory(_dir).createSync(recursive: true);
    final File probe = File('${_file.path}.probe.$pid');
    probe.writeAsStringSync('', flush: true);
    probe.deleteSync();
    final File file = _file;
    if (!file.existsSync()) {
      // The start of counting is itself worth keeping: it says which week is
      // the first full one.
      _save();
      return;
    }
    try {
      _read(jsonDecode(file.readAsStringSync()));
    } on FormatException {
      _days.clear();
      _devices.clear();
      _weeks.clear();
      _since = _today;
      final String name = '$metricsFileName.bad-$_nowMs';
      file.renameSync('$_dir/$name');
      _log(
        'error: metrics store did not parse, moved aside to $name, '
        'starting empty',
      );
    }
    _expire();
    _save();
  }

  void _read(Object? doc) {
    if (doc is! Map<String, Object?> || doc['v'] != 1) {
      throw const FormatException('unexpected shape');
    }
    final Object? since = doc['since'];
    final Object? days = doc['days'];
    final Object? devices = doc['devices'];
    final Object? weeks = doc['weeks'];
    if (since is! int ||
        days is! Map<String, Object?> ||
        devices is! Map<String, Object?> ||
        weeks is! Map<String, Object?>) {
      throw const FormatException('unexpected shape');
    }
    _since = since;
    for (final MapEntry<String, Object?> e in days.entries) {
      final Object? counts = e.value;
      if (counts is! Map<String, Object?> ||
          !counts.values.every((Object? n) => n is int)) {
        throw const FormatException('unexpected day');
      }
      _days[int.parse(e.key)] = <String, int>{
        for (final MapEntry<String, Object?> c in counts.entries)
          c.key: c.value! as int,
      };
    }
    for (final MapEntry<String, Object?> e in devices.entries) {
      final Object? raw = e.value;
      if (raw is! Map<String, Object?>) {
        throw const FormatException('unexpected device');
      }
      final Object? first = raw['first'];
      final Object? played = raw['days'];
      if (first is! int ||
          played is! List<Object?> ||
          !played.every((Object? d) => d is int)) {
        throw const FormatException('unexpected device');
      }
      _devices[e.key] = _Device(first, played.cast<int>().toList()..sort());
    }
    for (final MapEntry<String, Object?> e in weeks.entries) {
      final Object? row = e.value;
      if (row is! Map<String, Object?>) {
        throw const FormatException('unexpected week');
      }
      _weeks[int.parse(e.key)] = row;
    }
  }

  void _save() {
    _workOutWeeks();
    _lastSaveMs = _nowMs;
    final List<int> starts = _weeks.keys.toList()..sort();
    try {
      _write(metricsFileName, <String, Object?>{
        'v': 1,
        'since': _since,
        'days': <String, Object?>{
          for (final MapEntry<int, Map<String, int>> e in _days.entries)
            '${e.key}': e.value,
        },
        'devices': <String, Object?>{
          for (final MapEntry<String, _Device> e in _devices.entries)
            e.key: <String, Object?>{
              'first': e.value.first,
              'days': e.value.days,
            },
        },
        'weeks': <String, Object?>{
          for (final int start in starts) '$start': _weeks[start],
        },
      });
      _write(metricsWeeklyFileName, <String, Object?>{
        'v': 1,
        'counting_since': _dateOf(_since),
        'days_are': 'UTC+3',
        'weeks': <Object?>[for (final int start in starts) _weeks[start]],
      });
      _dirty = false;
    } on FileSystemException catch (error) {
      // Counting goes on from memory and the next sweep tries again.
      _dirty = true;
      _log('error: metrics store write failed reason=${error.message}');
    }
  }

  void _write(String name, Map<String, Object?> body) {
    final File temporary = File('$_dir/$name.tmp.$pid');
    temporary.writeAsStringSync(jsonEncode(body), flush: true);
    temporary.renameSync('$_dir/$name');
  }
}

/// `LUDO_METRICS_DIR` and `LUDO_METRICS_SALT`, item 1: an empty salt is
/// counting off, whatever the directory says.
MetricsStore? configureMetrics({
  required Clock clock,
  String? dir,
  String? salt,
}) {
  if (salt == null || salt.isEmpty) {
    return null;
  }
  if (dir == null || dir.isEmpty) {
    throw const FormatException(
      'LUDO_METRICS_DIR is empty but LUDO_METRICS_SALT is set',
    );
  }
  return MetricsStore(clock: clock, dir: dir, salt: salt);
}
