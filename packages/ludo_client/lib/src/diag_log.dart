// Order X307: the diagnostic log that real-device test runs read through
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

import 'dart:async';
import 'dart:ui' show ErrorCallback;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'diag_core.dart';
import 'diag_core.dart' as core show diagD, diagE, diagI, diagW;

export 'diag_core.dart' hide diagD, diagE, diagI, diagW;

// The level calls the app's Flutter code uses. Each first points the core's
// default sink at logcat (and debugPrint outside release), so a line from
// Flutter code goes where it did before the core was split out, even before
// [installDiagHandlers] runs (in a widget test, say). The wire code calls
// the core's own versions and stays free of Flutter.
void _useLogcat() {
  if (identical(DiagLog.platformSink, DiagLog.consoleSink)) {
    DiagLog.platformSink = diagLogcatSink;
  }
}

/// An always-on error line.
void diagE(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) {
  _useLogcat();
  core.diagE(area, event, fields);
}

/// An always-on warning line.
void diagW(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) {
  _useLogcat();
  core.diagW(area, event, fields);
}

/// A verbose information line.
void diagI(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) {
  _useLogcat();
  core.diagI(area, event, fields);
}

/// A verbose debug line.
void diagD(
  String area,
  String event, [
  Map<String, Object?> fields = const <String, Object?>{},
]) {
  _useLogcat();
  core.diagD(area, event, fields);
}

/// The channel MainActivity.kt answers with `log` and `verbose`.
const MethodChannel diagChannel = MethodChannel('app.fayad.ludo/diag');

/// The default [sink]: logcat through MainActivity.kt. A debug or profile
/// build also mirrors the line to debugPrint, so `flutter run` and tests
/// see it; a release build writes it only once, under LudoDiag.
void diagLogcatSink(DiagLevel level, String line) {
  if (!kReleaseMode) {
    debugPrint(line);
  }
  unawaited(
    diagChannel
        .invokeMethod<void>('log', <String, Object?>{
          'level': level.letter,
          'line': line,
        })
        .catchError((Object _) {
          // No platform side (a test, a desktop run): debugPrint above
          // already carried it where one exists.
        }),
  );
}

bool _handlersInstalled = false;
_DiagLifecycle? _lifecycle;
Timer? _jankTimer;
int _framesSeen = 0;
int _framesSlow = 0;
int _worstMs = 0;

/// A frame longer than this counts as jank in the per-minute summary.
const Duration kDiagJankFrame = Duration(milliseconds: 32);

/// Installs the global error handlers, once. Each one chains to the handler
/// that was there before, so Flutter's own presentation (the red screen and
/// the console dump in debug) is kept. With [verbose] it also starts the
/// lifecycle and frame-timing lines and tells the platform side to write its
/// own D lines.
void installDiagHandlers({bool verbose = kDiagVerbose}) {
  if (_handlersInstalled) {
    return;
  }
  _handlersInstalled = true;
  DiagLog.platformSink = diagLogcatSink;

  final FlutterExceptionHandler? previousFlutter = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    diagE('flutter', 'error', <String, Object?>{
      'lib': details.library ?? '',
      ...diagError(details.exception, details.stack),
    });
    previousFlutter?.call(details);
  };

  final PlatformDispatcher dispatcher = PlatformDispatcher.instance;
  final ErrorCallback? previousAsync = dispatcher.onError;
  dispatcher.onError = (Object error, StackTrace stack) {
    diagE('async', 'uncaught', diagError(error, stack));
    // Not handled here: false lets the engine report it as it always did.
    return previousAsync?.call(error, stack) ?? false;
  };

  if (!verbose) {
    return;
  }
  DiagLog.verbose = true;
  unawaited(
    diagChannel
        .invokeMethod<void>('verbose', <String, Object?>{'on': true})
        .catchError((Object _) {}),
  );
  final _DiagLifecycle observer = _DiagLifecycle();
  _lifecycle = observer;
  WidgetsBinding.instance.addObserver(observer);
  SchedulerBinding.instance.addTimingsCallback(diagOnFrameTimings);
  _jankTimer = Timer.periodic(const Duration(minutes: 1), (_) {
    diagJankSummary();
  });
  diagI('app', 'diag_on');
}

/// Undoes [installDiagHandlers]'s flag and verbose hooks so a test can
/// install again. The error handlers themselves are the test's to restore.
@visibleForTesting
void resetDiagHandlersForTest() {
  _handlersInstalled = false;
  final _DiagLifecycle? observer = _lifecycle;
  if (observer != null) {
    WidgetsBinding.instance.removeObserver(observer);
    SchedulerBinding.instance.removeTimingsCallback(diagOnFrameTimings);
  }
  _lifecycle = null;
  _jankTimer?.cancel();
  _jankTimer = null;
  _framesSeen = 0;
  _framesSlow = 0;
  _worstMs = 0;
}

/// Counts frames for the per-minute summary. Registered with the scheduler
/// only in a verbose build.
@visibleForTesting
void diagOnFrameTimings(List<FrameTiming> timings) {
  for (final FrameTiming t in timings) {
    _framesSeen++;
    final Duration span = t.totalSpan;
    if (span > kDiagJankFrame) {
      _framesSlow++;
    }
    final int ms = span.inMilliseconds;
    if (ms > _worstMs) {
      _worstMs = ms;
    }
  }
}

/// Writes the frame summary for the last minute and starts a new one. A
/// minute with no frames (the app idle or in the background) writes nothing.
@visibleForTesting
void diagJankSummary() {
  if (_framesSeen == 0) {
    return;
  }
  diagD('perf', 'frames', <String, Object?>{
    'total': _framesSeen,
    'over_32ms': _framesSlow,
    'worst_ms': _worstMs,
  });
  _framesSeen = 0;
  _framesSlow = 0;
  _worstMs = 0;
}

class _DiagLifecycle with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    diagD('app', 'lifecycle', <String, Object?>{'state': state.name});
  }
}

/// Writes a D line for every route pushed, popped, removed or replaced. A
/// route is named by its kind (page, sheet, dialog) and its settings name
/// when it has one; the depth says how many routes are on the stack.
class DiagRouteObserver extends NavigatorObserver {
  static const String _noRoute = 'none';
  int _depth = 0;

  static String _kind(Route<dynamic>? route) {
    if (route == null) {
      return _noRoute;
    }
    final String type = route.runtimeType.toString();
    final int generic = type.indexOf('<');
    return generic > 0 ? type.substring(0, generic) : type;
  }

  // Only the first path segment: anything after it could carry an id.
  static String _firstSegment(String name) {
    final List<String> parts = name
        .split('?')
        .first
        .split('/')
        .where((String p) => p.isNotEmpty)
        .toList();
    return parts.isEmpty ? '/' : '/${parts.first}';
  }

  void _line(String event, Route<dynamic>? route) {
    final String? name = route?.settings.name;
    diagD('ui', 'route', <String, Object?>{
      'op': event,
      'kind': _kind(route),
      if (name != null) 'route': _firstSegment(name),
      'depth': _depth,
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _depth++;
    _line('push', route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_depth > 0) {
      _depth--;
    }
    _line('pop', route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_depth > 0) {
      _depth--;
    }
    _line('remove', route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _line('replace', newRoute);
  }
}
