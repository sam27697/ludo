// docs/PROTOCOL.md section 42 items 3, 4, 7, 8 and 10: the typed chat mute
// ladder and the file it is kept in.
//
// A record is kept per install, as the HMAC-SHA256 of `chat:` followed by the
// install under the same salt as the strike store (the prefix keeps the two
// stores from ever sharing a key). A record holds a level, the moment a mute
// ends and the moment of the last blocked line, and nothing else: no name, no
// room, no text. The ladder counts blocked lines: the first only warns, the
// second mutes 10 minutes, the third 1 hour, the fourth 24 hours, the fifth
// switches chat off for good. Time comes from the injected `Clock`, never
// from `DateTime.now()`.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'clock.dart';
import 'strike_store.dart' show minStrikeSaltLength;

/// The file inside `LUDO_STRIKE_DIR`.
const String chatFileName = 'chat.json';

/// Item 8: the level at which chat is off for good.
const int chatOffLevel = 5;

/// Item 8: a record at level 1 to 4 drops one level after this long without a
/// blocked line.
const Duration chatLevelDecay = Duration(days: 30);

/// Item 8: a record at the off level drops to 0 after this long.
const Duration chatOffDecay = Duration(days: 365);

/// Item 10: records kept in the store.
const int _maxRecords = 100000;

final RegExp _whitespace = RegExp(r'\s');

/// The mute each blocked line from the second on gives, by the level the
/// record reaches.
const Map<int, Duration> _muteFor = <int, Duration>{
  2: Duration(minutes: 10),
  3: Duration(hours: 1),
  4: Duration(hours: 24),
};

/// What a mute or a block tells the sender: `state` is `muted`, `off` or (for
/// a blocked line that mutes nothing) `warned`; `untilMs` is epoch
/// milliseconds, null when there is no end.
class ChatMute {
  const ChatMute({
    required this.state,
    required this.untilMs,
    required this.level,
  });

  final String state;
  final int? untilMs;

  /// The ladder level the record stands at, 1 to 5. It is the only thing a
  /// log line may say about a blocked line.
  final int level;
}

class _Record {
  int level = 0;
  int muteUntilMs = 0;
  int lastBlockMs = 0;

  Map<String, Object?> toJson() => <String, Object?>{
        'level': level,
        'mute_until': muteUntilMs,
        'last_block': lastBlockMs,
      };
}

class ChatStore {
  /// [dir] set without a valid [salt] (at least [minStrikeSaltLength]
  /// characters, no whitespace) throws a [FormatException] naming the
  /// variable. Neither set: an in-memory store with a random salt per
  /// process.
  ChatStore({
    required Clock clock,
    String? salt,
    String? dir,
    Random? random,
    void Function(String line)? log,
  })  : _clock = clock,
        _dir = dir,
        _log = log ?? _printLine,
        _salt = _resolveSalt(salt, dir, random) {
    _hmac = Hmac(sha256, utf8.encode(_salt));
    if (dir != null) {
      _load();
    }
  }

  final Clock _clock;
  final String? _dir;
  final void Function(String line) _log;
  final String _salt;
  late final Hmac _hmac;

  final Map<String, _Record> _records = <String, _Record>{};

  static void _printLine(String line) {
    // ignore: avoid_print
    print(line);
  }

  static String _resolveSalt(String? salt, String? dir, Random? random) {
    if (salt != null && salt.isNotEmpty) {
      if (salt.length < minStrikeSaltLength || salt.contains(_whitespace)) {
        throw const FormatException(
          'LUDO_STRIKE_SALT is too short or holds whitespace: it must be at '
          'least $minStrikeSaltLength characters with none of them '
          'whitespace',
        );
      }
      return salt;
    }
    if (dir != null) {
      throw const FormatException(
        'LUDO_STRIKE_SALT is not set: LUDO_STRIKE_DIR needs a salt of at '
        'least $minStrikeSaltLength characters',
      );
    }
    final Random source = random ?? Random.secure();
    return List<String>.generate(
      minStrikeSaltLength,
      (int _) => source.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  /// The keyed hash of an install for this store, lower-case hex. The message
  /// is `chat:` then the install, so it never equals the strike store's.
  String key(String install) =>
      _hmac.convert(utf8.encode('chat:$install')).toString();

  /// How many records are held. For tests and housekeeping only.
  int get recordCount => _records.length;

  int get _nowMs => _clock.now.millisecondsSinceEpoch;

  /// Item 4: the mute that stops this install now, or null. A record that
  /// has aged is brought up to date first. Nothing is counted.
  ChatMute? muteFor(String install) {
    final String k = key(install);
    final _Record? record = _records[k];
    if (record == null) {
      return null;
    }
    final int now = _nowMs;
    _age(k, record, now);
    final _Record? kept = _records[k];
    if (kept == null) {
      return null;
    }
    if (kept.level >= chatOffLevel) {
      return ChatMute(state: 'off', untilMs: null, level: kept.level);
    }
    if (kept.muteUntilMs > now) {
      return ChatMute(
        state: 'muted',
        untilMs: kept.muteUntilMs,
        level: kept.level,
      );
    }
    return null;
  }

  /// Items 7 and 8: records one blocked line against [install] and returns
  /// what the sender is told: `warned` for the first, `muted` with the end of
  /// the mute for the second to the fourth, `off` for the fifth.
  ChatMute recordBlock(String install) {
    final String k = key(install);
    final int now = _nowMs;
    _Record? record = _records[k];
    if (record != null) {
      _age(k, record, now);
      record = _records[k];
    }
    record ??= _records[k] = _Record();
    record.level =
        record.level + 1 > chatOffLevel ? chatOffLevel : record.level + 1;
    record.lastBlockMs = now;
    final ChatMute result;
    if (record.level >= chatOffLevel) {
      record.muteUntilMs = 0;
      result = ChatMute(state: 'off', untilMs: null, level: record.level);
    } else if (record.level == 1) {
      record.muteUntilMs = 0;
      result = ChatMute(state: 'warned', untilMs: null, level: record.level);
    } else {
      record.muteUntilMs = now + _muteFor[record.level]!.inMilliseconds;
      result = ChatMute(
        state: 'muted',
        untilMs: record.muteUntilMs,
        level: record.level,
      );
    }
    _log('chat_store event=block level=${record.level}');
    _trimRecords();
    _save();
    return result;
  }

  /// Housekeeping on the registry's one-second sweep: the ageing of item 8.
  void sweep() {
    final int now = _nowMs;
    bool changed = false;
    for (final String k in List<String>.of(_records.keys)) {
      if (_age(k, _records[k]!, now, save: false)) {
        changed = true;
      }
    }
    if (changed) {
      _save();
    }
  }

  /// Item 8's ageing of one record. A record at level 1 to 4 drops one level
  /// for each full [chatLevelDecay] since its last blocked line (the clock of
  /// the record moves on by that much, so the next drop is another period
  /// away); a record at the off level drops to 0 only once more than
  /// [chatOffDecay] has passed. A record that reaches 0 is deleted. Returns
  /// whether anything changed.
  bool _age(String k, _Record record, int now, {bool save = true}) {
    bool changed = false;
    if (record.level >= chatOffLevel) {
      if (now - record.lastBlockMs > chatOffDecay.inMilliseconds) {
        record.level = 0;
        changed = true;
      }
    } else {
      while (record.level > 0 &&
          now - record.lastBlockMs > chatLevelDecay.inMilliseconds) {
        record.level--;
        record.lastBlockMs += chatLevelDecay.inMilliseconds;
        changed = true;
      }
    }
    if (record.level == 0) {
      _records.remove(k);
      changed = true;
    }
    if (changed && save) {
      _save();
    }
    return changed;
  }

  /// Item 10: at most [_maxRecords] records; the oldest record that is not
  /// off goes first.
  void _trimRecords() {
    while (_records.length > _maxRecords) {
      String? oldest;
      int oldestMs = 0;
      for (final MapEntry<String, _Record> e in _records.entries) {
        if (e.value.level >= chatOffLevel) {
          continue;
        }
        if (oldest == null || e.value.lastBlockMs < oldestMs) {
          oldest = e.key;
          oldestMs = e.value.lastBlockMs;
        }
      }
      if (oldest == null) {
        return;
      }
      _records.remove(oldest);
    }
  }

  File? get _file => _dir == null ? null : File('$_dir/$chatFileName');

  void _load() {
    final File file = _file!;
    Directory(_dir!).createSync(recursive: true);
    _probeWrite();
    if (!file.existsSync()) {
      return;
    }
    try {
      final Object? decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, Object?> || decoded['v'] != 1) {
        throw const FormatException('unexpected shape');
      }
      final Object? records = decoded['records'];
      if (records is! Map<String, Object?>) {
        throw const FormatException('unexpected shape');
      }
      final Map<String, _Record> loaded = <String, _Record>{};
      for (final MapEntry<String, Object?> e in records.entries) {
        final Object? raw = e.value;
        if (raw is! Map<String, Object?>) {
          throw const FormatException('unexpected record');
        }
        final Object? level = raw['level'];
        final Object? muteUntil = raw['mute_until'];
        final Object? lastBlock = raw['last_block'];
        if (level is! int ||
            level < 1 ||
            level > chatOffLevel ||
            muteUntil is! int ||
            lastBlock is! int) {
          throw const FormatException('unexpected record');
        }
        loaded[e.key] = _Record()
          ..level = level
          ..muteUntilMs = muteUntil
          ..lastBlockMs = lastBlock;
      }
      _records.addAll(loaded);
      _trimRecords();
    } on FormatException {
      _moveAside(file);
    }
  }

  /// Writes and removes one uniquely named file in the directory, so a
  /// directory that cannot be written to fails at start, not at the first
  /// blocked line.
  void _probeWrite() {
    final File probe = File('${_file!.path}.probe.${_tempSuffix()}');
    probe.writeAsStringSync('', flush: true);
    probe.deleteSync();
  }

  static int _tempCounter = 0;

  String _tempSuffix() => '$pid.${_nowMs}.${_tempCounter++}';

  void _moveAside(File file) {
    final String target = '${file.path}.bad-$_nowMs';
    file.renameSync(target);
    _records.clear();
    _log('error: chat store did not parse, moved aside to '
        '$chatFileName.bad-$_nowMs, starting empty');
  }

  void _save() {
    final File? file = _file;
    if (file == null) {
      return;
    }
    final Map<String, Object?> body = <String, Object?>{
      'v': 1,
      'records': <String, Object?>{
        for (final MapEntry<String, _Record> e in _records.entries)
          e.key: e.value.toJson(),
      },
    };
    final File temporary = File('${file.path}.tmp.${_tempSuffix()}');
    try {
      temporary.writeAsStringSync(jsonEncode(body), flush: true);
      temporary.renameSync(file.path);
    } on FileSystemException catch (error) {
      // The ladder keeps running from memory; the failure is loud, and the
      // next change tries the write again.
      _log('error: chat store write failed reason=${error.message}');
    }
  }
}
