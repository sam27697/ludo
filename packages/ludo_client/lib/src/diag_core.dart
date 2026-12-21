// Order X307, the plain Dart core of the diagnostic log (no Flutter, so
// the wire code can log on the bare VM). The Flutter side, the logcat sink
// and the error handlers, is diag_log.dart. The diagnostic log that real-device test runs read through
// `adb logcat -s LudoDiag:V`. One line per event, always in the shape
//
//     <level> <area> <event> key=value key=value ...
//
// where <level> is E, W, I or D. E and W lines are always written, release
// builds included: an uncaught framework error, an uncaught async error, and
// the failure sites that used to call debugPrint. I and D lines are written
// only by a build made with `--dart-define=LUDO_DIAG=true` ([kDiagVerbose]).
//
// Lines reach logcat through the `app.fayad.ludo/diag` channel, where
// MainActivity.kt hands each one to android.util.Log under the tag LudoDiag
// at the line's own priority. Not dart:developer's log(): that writes to the
// VM service, which a release build does not have, so nothing reaches
// logcat. Not print(): it cannot choose a tag or a priority, and every line
// would land under `flutter` mixed with the engine's own output.
//
// Nothing personal is ever written: no names, chat text, account keys, seat
// tokens, seeds, install id, emails or IP addresses. Call sites pass only
// codes, counts, seat indexes and states; [DiagLog.format] also blanks any
// field whose key names such a thing, and scrubs every value for emails, IP
// addresses and long token-like strings before truncating it.

import 'dart:collection';

import 'package:meta/meta.dart';

/// True only in a build made with `--dart-define=LUDO_DIAG=true`.
const bool kDiagVerbose = bool.fromEnvironment('LUDO_DIAG');

/// The four levels, in falling severity. [letter] is what a line starts
/// with; E and W are always written, I and D only when verbose.
enum DiagLevel {
  e('E'),
  w('W'),
  i('I'),
  d('D');

  const DiagLevel(this.letter);

  final String letter;

  bool get alwaysOn => this == DiagLevel.e || this == DiagLevel.w;
}

/// Where a finished line goes. The default hands it to the platform.
typedef DiagSink = void Function(DiagLevel level, String line);

/// The log itself. Static: there is one logcat and one ring buffer per
/// process, and the error handlers that write to it are global too.
abstract final class DiagLog {
  /// How many of the most recent lines [recent] keeps.
  static const int capacity = 200;

  /// The longest a single value may be once scrubbed.
  static const int maxValueLength = 120;

  /// Whether I and D lines are written. [kDiagVerbose] in the app; a test
  /// may turn it on and must turn it back.
  static bool verbose = kDiagVerbose;

  /// Where lines go by default. Plain Dart here, so the wire code that logs
  /// stays free of Flutter (tool/wire_smoke.dart runs it on the bare VM);
  /// diag_log.dart's [installDiagHandlers] points it at logcat.
  static DiagSink platformSink = consoleSink;

  /// Where lines go. A test swaps it for a list and restores [platformSink].
  static DiagSink sink = _toPlatform;

  static void _toPlatform(DiagLevel level, String line) =>
      platformSink(level, line);

  /// The sink before the app installs the logcat one: the console in a
  /// debug or profile build, nothing in a release build.
  static void consoleSink(DiagLevel level, String line) {
    if (!_releaseMode) {
      // ignore: avoid_print
      print(line);
    }
  }

  static const bool _releaseMode = bool.fromEnvironment('dart.vm.product');

  static final ListQueue<String> _ring = ListQueue<String>(capacity);

  /// The last [capacity] lines written, oldest first.
  static List<String> get recent => List<String>.unmodifiable(_ring);

  /// Forgets every kept line. For tests.
  @visibleForTesting
  static void clear() => _ring.clear();

  /// Writes one line when [level] is on; otherwise does nothing at all.
  static void log(
    DiagLevel level,
    String area,
    String event, [
    Map<String, Object?> fields = const <String, Object?>{},
  ]) {
    if (!level.alwaysOn && !verbose) {
      return;
    }
    final String line = format(level, area, event, fields);
    if (_ring.length == capacity) {
      _ring.removeFirst();
    }
    _ring.addLast(line);
    try {
      sink(level, line);
    } catch (_) {
      // A log that fails must never become a second error.
    }
  }

  /// The line for one event: `<level> <area> <event> key=value ...`.
  static String format(
    DiagLevel level,
    String area,
    String event, [
    Map<String, Object?> fields = const <String, Object?>{},
  ]) {
    final StringBuffer out = StringBuffer()
      ..write(level.letter)
      ..write(' ')
      ..write(_word(area))
      ..write(' ')
      ..write(_word(event));
    fields.forEach((String key, Object? value) {
      final String k = _word(key);
      out
        ..write(' ')
        ..write(k)
        ..write('=')
        ..write(_isSensitiveKey(k) ? _redacted : _value(value));
    });
    return out.toString();
  }

  static const String _redacted = '<redacted>';
  static const String _emptyValue = '""';

  static final RegExp _notWord = RegExp(r'[^a-z0-9_]+');

  static String _word(String raw) {
    final String w = raw.toLowerCase().replaceAll(_notWord, '_');
    return w.isEmpty ? '_' : w;
  }

  // Keys that name something personal or secret: their value is never
  // written, whatever it is.
  static const Set<String> _sensitiveExact = <String>{
    'name',
    'names',
    'nick',
    'chat',
    'text',
    'message_text',
    'key',
    'account_key',
    'install',
    'install_id',
    'ip',
    'addr',
    'address',
    'url',
    'link',
    'room',
    'room_code',
  };

  static const List<String> _sensitiveParts = <String>[
    'token',
    'seed',
    'secret',
    'password',
    'email',
    'sdp',
    'candidate',
    'credential',
    'username',
  ];

  static bool _isSensitiveKey(String key) {
    if (_sensitiveExact.contains(key)) {
      return true;
    }
    for (final String part in _sensitiveParts) {
      if (key.contains(part)) {
        return true;
      }
    }
    return false;
  }

  static final RegExp _email = RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+');
  static final RegExp _ipv4 = RegExp(r'\b\d{1,3}(\.\d{1,3}){3}\b');
  static final RegExp _ipv6 = RegExp(
    r'\b[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){2,7}\b',
  );
  static final RegExp _tokenish = RegExp(r'[A-Za-z0-9+/=_-]{20,}');
  static final RegExp _digit = RegExp(r'[0-9]');
  static final RegExp _letter = RegExp(r'[A-Za-z]');
  static final RegExp _space = RegExp(r'\s+');

  /// Scrubs one value: emails, IP addresses and long runs that mix letters
  /// and digits (tokens, seeds, keys, ids) become `<redacted>`, whitespace
  /// folds to one space, and the result is cut to [maxValueLength]. A value
  /// with a space, a quote or an equals sign is quoted, with its own double
  /// quotes turned single, so a line always splits back into its fields.
  static String _value(Object? value) {
    String s = value == null ? 'null' : value.toString();
    s = s.replaceAll(_email, _redacted);
    s = s.replaceAll(_ipv4, _redacted);
    s = s.replaceAllMapped(_ipv6, (Match m) {
      final String hit = m[0]!;
      // A clock time or a file:line:column is not an address; a real one
      // has a double colon or at least four groups.
      final bool looksLikeIp =
          hit.contains('::') || ':'.allMatches(hit).length >= 3;
      return looksLikeIp ? _redacted : hit;
    });
    s = s.replaceAllMapped(_tokenish, (Match m) {
      final String hit = m[0]!;
      return _digit.hasMatch(hit) && _letter.hasMatch(hit) ? _redacted : hit;
    });
    s = s.replaceAll(_space, ' ').trim();
    if (s.length > maxValueLength) {
      s = '${s.substring(0, maxValueLength)}...';
    }
    if (s.isEmpty) {
      return _emptyValue;
    }
    if (s.contains(' ') || s.contains('"') || s.contains('=')) {
      final String quoted = '"${s.replaceAll('"', "'")}"';
      return quoted;
    }
    return s;
  }
}

/// An always-on error line.
void diagE(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) => DiagLog.log(DiagLevel.e, area, event, fields);

/// An always-on warning line.
void diagW(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) => DiagLog.log(DiagLevel.w, area, event, fields);

/// A verbose information line.
void diagI(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) => DiagLog.log(DiagLevel.i, area, event, fields);

/// A verbose debug line.
void diagD(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) => DiagLog.log(DiagLevel.d, area, event, fields);

/// The fields that describe a caught or uncaught error: its type, its
/// message (scrubbed and cut like every value), and, given a stack, the
/// first frame from this app, or the first frame at all.
Map<String, Object?> diagError(Object error, [StackTrace? stack]) {
  final Map<String, Object?> out = <String, Object?>{
    'err': error.runtimeType.toString(),
    'msg': _describeError(error),
  };
  final String? at = stack == null ? null : diagTopFrame(stack);
  if (at != null) {
    out['at'] = at;
  }
  return out;
}

// A PlatformException (from flutter/services) carries its code and message;
// read them without importing Flutter, so this file stays plain Dart.
String _describeError(Object error) {
  if (error.runtimeType.toString() == 'PlatformException') {
    final dynamic e = error;
    try {
      final Object? code = e.code;
      final Object? message = e.message;
      return <Object?>[code, message ?? ''].join(' ');
    } catch (_) {
      // Fall through to toString.
    }
  }
  return error.toString();
}

/// The first stack frame inside this app's own code, or the first frame
/// when none is; null for an empty trace.
String? diagTopFrame(StackTrace stack) {
  final List<String> frames = stack
      .toString()
      .split('\n')
      .map((String l) => l.trim())
      .where((String l) => l.isNotEmpty)
      .toList();
  if (frames.isEmpty) {
    return null;
  }
  final String pick = frames.firstWhere(
    (String l) => l.contains('package:ludo_client/'),
    orElse: () => frames.first,
  );
  // "#3      Foo.bar (package:ludo_client/src/x.dart:12:5)" -> the part in
  // brackets is enough to find the line.
  final int open = pick.lastIndexOf('(');
  final int close = pick.lastIndexOf(')');
  final String place = open >= 0 && close > open
      ? pick.substring(open + 1, close)
      : pick;
  return place.replaceFirst('package:ludo_client/', '');
}
