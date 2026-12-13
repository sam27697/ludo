// docs/PROTOCOL.md sections 36.1, 36.4 and 44: one JSON file per account.
//
// The file's name is HMAC-SHA256(key = salt, message = "google:" + sub) as 64
// lowercase hex characters, and that is the account's only id. The file is
// version 2 (section 44.2): name, times, key hashes, friend code, friends,
// counters and history. Two subdirectories sit beside the account files:
// `keys/<sha256 hex of a key>` holds an account hash and `codes/<CODE>` holds
// an account hash. Neither the raw `sub`, a key, a code, a name nor a hash is
// ever written to a log line or an error message here; a failure surfaces as
// the I/O exception the operating system raised, for the caller to log by
// class only.
//
// Every method is synchronous, so two calls never interleave in this isolate.
// Time comes from the injected `Clock`.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import 'clock.dart';
import 'points.dart';
import 'room_code.dart' show roomCodeAlphabet;

/// Section 36.2: the shortest `LUDO_ACCOUNT_SALT` the server accepts.
const int minAccountSaltLength = 32;

/// Section 44.1: the most keys one account holds.
const int maxAccountKeys = 5;

/// Section 44.3: the most friends one account holds.
const int maxFriends = 200;

/// Section 44.2: the most history entries one account holds.
const int maxHistory = 100;

/// Section 44.3.1: the length of a friend code.
const int friendCodeLength = 8;

/// The outcome of [AccountStore.addFriend].
enum FriendAdd { added, already, self, full, noSuchAccount }

final RegExp _hashPattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _keyPattern = RegExp(r'^[A-Za-z0-9_-]{43}$');

class AccountStore {
  AccountStore({
    required Directory dir,
    required String salt,
    required Clock clock,
  })  : _dir = dir,
        _hmac = Hmac(sha256, utf8.encode(salt)),
        _clock = clock {
    _prepare();
  }

  final Directory _dir;
  final Hmac _hmac;
  final Clock _clock;
  final Random _random = Random.secure();

  /// Start-time preparation: the directory exists, is mode 0700 whether it is
  /// new or old, and takes a file (a probe is created and removed). Any
  /// failure is a [FileSystemException] (a missing or failing chmod included).
  void _prepare() {
    if (!_dir.existsSync()) {
      _dir.createSync(recursive: true);
    }
    _chmod('700', _dir.path);
    for (final Directory sub in <Directory>[_keysDir, _codesDir]) {
      if (!sub.existsSync()) {
        sub.createSync();
      }
      _chmod('700', sub.path);
    }
    final File probe = File('${_dir.path}/.probe-${_token()}');
    probe.writeAsStringSync('', flush: true);
    probe.deleteSync();
  }

  String _token() => _random.nextInt(1 << 32).toRadixString(16);

  /// Section 36.1.3: the account's file name, 64 lowercase hex characters.
  String hashOf(String sub) =>
      _hmac.convert(utf8.encode('google:$sub')).toString();

  /// Creates the account, or updates its name and last sign-in time and keeps
  /// its creation time and every other field. A new account, or a version 1
  /// file, gets a friend code. Throws on I/O failure.
  void upsert(String sub, String name) {
    final String hash = hashOf(sub);
    final int now = _clock.now.millisecondsSinceEpoch;
    final Map<String, Object?>? existing = _load(hash);
    final Map<String, Object?> account = existing ?? _blank(now);
    account['name'] = name;
    account['last_ms'] = now;
    _ensureCode(hash, account);
    _writeAccount(hash, account);
  }

  /// Removes the account's file, its key files, its friend code file and its
  /// hash from every other account's friend list. True when an account file
  /// was removed, false when there was none. Throws on I/O failure.
  bool delete(String sub) {
    final String hash = hashOf(sub);
    final File target = File('${_dir.path}/$hash');
    if (!target.existsSync()) {
      return false;
    }
    final Map<String, Object?>? account = _load(hash, migrate: false);
    if (account != null) {
      for (final Object? keyHash in _list(account['keys'])) {
        if (keyHash is String && _hashPattern.hasMatch(keyHash)) {
          _deleteIfExists(File('${_keysDir.path}/$keyHash'));
        }
      }
      final Object? code = account['friend_code'];
      if (code is String && _isCode(code)) {
        _deleteIfExists(File('${_codesDir.path}/$code'));
      }
    }
    target.deleteSync();
    for (final FileSystemEntity entry in _dir.listSync(followLinks: false)) {
      if (entry is! File) {
        continue;
      }
      final String name = entry.uri.pathSegments.last;
      if (!_hashPattern.hasMatch(name)) {
        continue;
      }
      final Map<String, Object?>? other = _load(name, migrate: false);
      if (other == null) {
        continue;
      }
      final List<Object?> friends = _list(other['friends']);
      if (friends.contains(hash)) {
        other['friends'] = friends.where((Object? f) => f != hash).toList();
        _writeAccount(name, other);
      }
    }
    return true;
  }

  /// Section 44.1: a new key for an existing account, 43 characters of
  /// base64url. Only its SHA-256 is kept. The sixth key removes the oldest.
  /// Throws [StateError] when the account does not exist.
  String issueKey(String sub) {
    final String hash = hashOf(sub);
    final Map<String, Object?>? account = _load(hash);
    if (account == null) {
      throw StateError('no such account');
    }
    final Random secure = _random;
    final List<int> bytes = List<int>.generate(
      32,
      (_) => secure.nextInt(256),
      growable: false,
    );
    final String key = base64Url.encode(bytes).replaceAll('=', '');
    final String keyHash = sha256.convert(utf8.encode(key)).toString();
    _writeSmall(_keysDir, keyHash, hash);
    final List<Object?> keys = _list(account['keys']);
    keys.add(keyHash);
    while (keys.length > maxAccountKeys) {
      final Object? oldest = keys.removeAt(0);
      if (oldest is String && _hashPattern.hasMatch(oldest)) {
        _deleteIfExists(File('${_keysDir.path}/$oldest'));
      }
    }
    account['keys'] = keys;
    _writeAccount(hash, account);
    return key;
  }

  /// Section 44.4: the viewer's id for a friend, the first 16 hex characters
  /// of HMAC-SHA256(salt, "friend:" + viewer hash + ":" + friend hash).
  String friendId(String viewerHash, String friendHash) => _hmac
      .convert(utf8.encode('friend:$viewerHash:$friendHash'))
      .toString()
      .substring(0, 16);

  /// Section 44.3.1: whether [text], upper-cased, is a friend code.
  bool isFriendCode(String text) => _isCode(text.toUpperCase());

  /// The account hash a key belongs to, or null (unknown, malformed or the
  /// file is gone).
  String? accountForKey(String key) {
    if (!_keyPattern.hasMatch(key)) {
      return null;
    }
    final String keyHash = sha256.convert(utf8.encode(key)).toString();
    final String? hash = _readSmall(_keysDir, keyHash);
    if (hash == null || !_hashPattern.hasMatch(hash)) {
      return null;
    }
    if (!File('${_dir.path}/$hash').existsSync()) {
      return null;
    }
    return hash;
  }

  /// The version 2 map of section 44.2, or null when there is no file. A
  /// version 1 file is migrated and written back as version 2 by this call.
  Map<String, Object?>? read(String hash) => _load(hash);

  /// The account hash a friend code belongs to. Case-insensitive; null when
  /// the text is not 8 characters of the room-code alphabet, or unknown.
  String? accountForCode(String code) {
    final String upper = code.toUpperCase();
    if (!_isCode(upper)) {
      return null;
    }
    final String? hash = _readSmall(_codesDir, upper);
    if (hash == null || !_hashPattern.hasMatch(hash)) {
      return null;
    }
    if (!File('${_dir.path}/$hash').existsSync()) {
      return null;
    }
    return hash;
  }

  /// Section 44.3.2: one way, no acceptance.
  FriendAdd addFriend(String hash, String friendHash) {
    if (hash == friendHash) {
      return FriendAdd.self;
    }
    final Map<String, Object?>? account = _load(hash);
    if (account == null) {
      throw StateError('no such account');
    }
    if (!_hashPattern.hasMatch(friendHash) ||
        !File('${_dir.path}/$friendHash').existsSync()) {
      return FriendAdd.noSuchAccount;
    }
    final List<Object?> friends = _list(account['friends']);
    if (friends.contains(friendHash)) {
      return FriendAdd.already;
    }
    if (friends.length >= maxFriends) {
      return FriendAdd.full;
    }
    friends.add(friendHash);
    account['friends'] = friends;
    _writeAccount(hash, account);
    return FriendAdd.added;
  }

  /// Takes [friendHash] out of the list of [hash] only. True when it was
  /// there.
  bool removeFriend(String hash, String friendHash) {
    final Map<String, Object?>? account = _load(hash);
    if (account == null) {
      throw StateError('no such account');
    }
    final List<Object?> friends = _list(account['friends']);
    if (!friends.remove(friendHash)) {
      return false;
    }
    account['friends'] = friends;
    _writeAccount(hash, account);
    return true;
  }

  /// Section 44.5: records one finished game. Returns `place_points`, which
  /// is `pointsForWin` with the level before the game on a win and 0 on a
  /// loss. Throws [StateError] when the account does not exist.
  int recordGame(
    String hash, {
    required int atMs,
    required int seats,
    required bool won,
    required int humanOpponents,
    required String verifyUrl,
    required List<({String name, bool friend})> opponents,
  }) {
    final Map<String, Object?>? account = _load(hash);
    if (account == null) {
      throw StateError('no such account');
    }
    final int points = account['points']! as int;
    final int placePoints = won
        ? pointsForWin(
            humanOpponents: humanOpponents,
            levelBefore: levelFor(points),
          )
        : 0;
    account['points'] = points + placePoints;
    if (won) {
      account['wins'] = (account['wins']! as int) + 1;
    } else {
      account['losses'] = (account['losses']! as int) + 1;
    }
    account['games'] = (account['games']! as int) + 1;
    final List<Object?> history = _list(account['history']);
    history.insert(0, <String, Object?>{
      'at_ms': atMs,
      'seats': seats,
      'won': won,
      'place_points': placePoints,
      'verify_url': verifyUrl,
      'opponents': <Object?>[
        for (final o in opponents)
          <String, Object?>{'name': o.name, 'friend': o.friend},
      ],
    });
    if (history.length > maxHistory) {
      history.removeRange(maxHistory, history.length);
    }
    account['history'] = history;
    _writeAccount(hash, account);
    return placePoints;
  }

  Directory get _keysDir => Directory('${_dir.path}/keys');
  Directory get _codesDir => Directory('${_dir.path}/codes');

  bool _isCode(String text) {
    if (text.length != friendCodeLength) {
      return false;
    }
    for (int i = 0; i < text.length; i++) {
      if (!roomCodeAlphabet.contains(text[i])) {
        return false;
      }
    }
    return true;
  }

  Map<String, Object?> _blank(int now) => <String, Object?>{
        'v': 2,
        'name': '',
        'created_ms': now,
        'last_ms': now,
        'keys': <Object?>[],
        'friend_code': '',
        'friends': <Object?>[],
        'points': 0,
        'wins': 0,
        'losses': 0,
        'games': 0,
        'history': <Object?>[],
      };

  /// A mutable copy of a list field, empty when absent or of another type.
  List<Object?> _list(Object? value) =>
      value is List ? List<Object?>.of(value) : <Object?>[];

  /// The account as a complete version 2 map, or null when there is no file
  /// or it holds no readable JSON object. With [migrate], a file that was
  /// not complete version 2 gets its friend code and is written back.
  Map<String, Object?>? _load(String hash, {bool migrate = true}) {
    if (!_hashPattern.hasMatch(hash)) {
      return null;
    }
    final File file = File('${_dir.path}/$hash');
    if (!file.existsSync()) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) {
      return null;
    }
    final Map<String, Object?> raw = decoded;
    final int now = _clock.now.millisecondsSinceEpoch;
    final Map<String, Object?> base = _blank(now);
    final Map<String, Object?> account = <String, Object?>{};
    base.forEach((String field, Object? fallback) {
      final Object? found = raw[field];
      final bool fits = fallback is int
          ? found is int
          : fallback is String
              ? found is String
              : found is List;
      account[field] = fits ? found : fallback;
    });
    final bool complete = decoded['v'] == 2 &&
        account['friend_code'] != '' &&
        _isCode(account['friend_code']! as String);
    account['v'] = 2;
    if (!complete && migrate) {
      _ensureCode(hash, account);
      _writeAccount(hash, account);
    }
    return account;
  }

  /// Gives the account a friend code when it has none, and writes the code
  /// file. A collision draws again.
  void _ensureCode(String hash, Map<String, Object?> account) {
    final Object? current = account['friend_code'];
    if (current is String && _isCode(current)) {
      return;
    }
    while (true) {
      final String code = String.fromCharCodes(<int>[
        for (int i = 0; i < friendCodeLength; i++)
          roomCodeAlphabet.codeUnitAt(_random.nextInt(roomCodeAlphabet.length)),
      ]);
      if (File('${_codesDir.path}/$code').existsSync()) {
        continue;
      }
      _writeSmall(_codesDir, code, hash);
      account['friend_code'] = code;
      return;
    }
  }

  void _writeAccount(String hash, Map<String, Object?> account) {
    _writeAtomic(_dir, hash, jsonEncode(account));
  }

  void _writeSmall(Directory dir, String name, String content) {
    _writeAtomic(dir, name, content);
  }

  String? _readSmall(Directory dir, String name) {
    final File file = File('${dir.path}/$name');
    if (!file.existsSync()) {
      return null;
    }
    return file.readAsStringSync();
  }

  void _deleteIfExists(File file) {
    if (file.existsSync()) {
      file.deleteSync();
    }
  }

  /// Empty and mode 0600 before any content exists, so the content is never
  /// readable by others; then renamed over the target.
  void _writeAtomic(Directory dir, String name, String body) {
    final File temporary = File('${dir.path}/.tmp-${_token()}');
    try {
      temporary.createSync(exclusive: true);
      _chmod('600', temporary.path);
      temporary.writeAsStringSync(body, flush: true);
      temporary.renameSync('${dir.path}/$name');
    } on Object {
      if (temporary.existsSync()) {
        temporary.deleteSync();
      }
      rethrow;
    }
  }

  /// Dart has no chmod of its own; the image carries coreutils. A failure is
  /// an I/O failure like any other.
  void _chmod(String mode, String path) {
    final ProcessResult result;
    try {
      result = Process.runSync('chmod', <String>[mode, path]);
    } on ProcessException {
      throw FileSystemException('chmod could not run', path);
    }
    if (result.exitCode != 0) {
      throw FileSystemException('chmod failed', path);
    }
  }
}
