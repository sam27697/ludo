// X307: the diagnostic log that device test runs read from logcat under the
// tag LudoDiag (lib/src/diag_log.dart).
//
// Covered here: the one-line format, the redaction of personal and secret
// values and the cut of long ones, the ring buffer's size, the verbose gate
// being off in a build without LUDO_DIAG, and the two global error handlers
// writing one E line each while still calling the handler that was there
// before them.

import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/diag_log.dart';

final RegExp _shape = RegExp(
  r'^[EWID] [a-z0-9_]+ [a-z0-9_]+( [a-z0-9_]+=\S+)*$',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> written;
  late List<DiagLevel> levels;

  setUp(() {
    written = <String>[];
    levels = <DiagLevel>[];
    DiagLog.clear();
    DiagLog.verbose = false;
    DiagLog.sink = (DiagLevel level, String line) {
      levels.add(level);
      written.add(line);
    };
  });

  tearDown(() {
    DiagLog.sink = DiagLog.platformSink;
    DiagLog.verbose = kDiagVerbose;
    DiagLog.clear();
  });

  group('format', () {
    test('level letter, area, event, then key=value pairs in order', () {
      final String line = DiagLog.format(
        DiagLevel.w,
        'net',
        'reconnect_failed',
        <String, Object?>{'code': 'RATE_LIMITED', 'try': 2, 'auto': true},
      );
      expect(line, 'W net reconnect_failed code=RATE_LIMITED try=2 auto=true');
      expect(_shape.hasMatch(line), isTrue, reason: line);
    });

    test('a line with no fields is just level, area and event', () {
      expect(DiagLog.format(DiagLevel.d, 'voice', 'pause'), 'D voice pause');
    });

    test('area, event and keys are folded to lower snake case', () {
      expect(
        DiagLog.format(
          DiagLevel.i,
          'Net Work',
          'Socket-Open',
          <String, Object?>{'Retry After': 3},
        ),
        'I net_work socket_open retry_after=3',
      );
    });

    test('a value with spaces or quotes is quoted and stays one field', () {
      final String line = DiagLog.format(
        DiagLevel.e,
        'flutter',
        'error',
        <String, Object?>{'msg': 'A "bad"\nthing  happened', 'n': null},
      );
      expect(line, "E flutter error msg=\"A 'bad' thing happened\" n=null");
      expect(line.contains('\n'), isFalse);
    });

    test('an empty value is written as two quotes', () {
      expect(
        DiagLog.format(DiagLevel.d, 'net', 'protocol_error', <String, Object?>{
          'code': '',
        }),
        'D net protocol_error code=""',
      );
    });
  });

  group('no personal or secret data', () {
    test('keys that name personal or secret things are never written', () {
      final String line = DiagLog.format(
        DiagLevel.w,
        'x',
        'y',
        <String, Object?>{
          'name': 'Layla',
          'chat': 'see you at 9',
          'seat_token': 'abc',
          'seed': 'deadbeef',
          'account_key': 'k1',
          'install_id': 'i1',
          'email': 'a@b.co',
          'ip': '10.0.0.1',
          'sdp': 'v=0',
          'room_code': 'ABCD',
        },
      );
      for (final String secret in <String>[
        'Layla',
        'see you',
        'abc',
        'deadbeef',
        'k1',
        'i1',
        'a@b.co',
        '10.0.0.1',
        'v=0',
        'ABCD',
      ]) {
        expect(line.contains(secret), isFalse, reason: '$secret in $line');
      }
      expect('<redacted>'.allMatches(line).length, 10, reason: line);
    });

    test('emails, IPv4, IPv6 and token-like strings inside values go', () {
      final String line = DiagLog.format(
        DiagLevel.e,
        'async',
        'uncaught',
        <String, Object?>{
          'msg':
              'SocketException: failed host 192.168.1.20 port 443 for '
              'player@example.com via fe80::1ff:fe23:4567:890a token '
              'q8Zk3vT1xY9mN2pL7rB5wE0u',
        },
      );
      expect(line, isNot(contains('192.168.1.20')));
      expect(line, isNot(contains('player@example.com')));
      expect(line, isNot(contains('fe80::1ff')));
      expect(line, isNot(contains('q8Zk3vT1xY9mN2pL7rB5wE0u')));
      expect(line, contains('SocketException'));
    });

    test('code paths, line numbers and plain identifiers are kept', () {
      final String line = DiagLog.format(
        DiagLevel.e,
        'flutter',
        'error',
        <String, Object?>{
          'at': 'src/net/room_controller.dart:1450:7',
          'err': '_TypeError',
        },
      );
      expect(line, contains('at=src/net/room_controller.dart:1450:7'));
      expect(line, contains('err=_TypeError'));
    });

    test('a long value is cut to the limit', () {
      final String long = List<String>.filled(50, 'word').join(' ');
      final String line = DiagLog.format(
        DiagLevel.w,
        'a',
        'b',
        <String, Object?>{'msg': long},
      );
      final String value = line.substring(line.indexOf('msg=') + 4);
      // The cut value, its three dots and two quotes.
      expect(value.length, DiagLog.maxValueLength + 3 + 2);
      expect(value, endsWith('..."'));
    });

    test('diagError names the type, the message and the app frame', () {
      final StackTrace stack = StackTrace.fromString(
        '#0      Foo.bar (package:flutter/src/widgets/framework.dart:10:3)\n'
        '#1      Baz.qux (package:ludo_client/src/game_screen.dart:42:9)\n',
      );
      final Map<String, Object?> f = diagError(StateError('boom'), stack);
      expect(f['err'], 'StateError');
      expect(f['msg'], 'Bad state: boom');
      expect(f['at'], 'src/game_screen.dart:42:9');
    });

    test('diagError on a PlatformException carries its code', () {
      final Map<String, Object?> f = diagError(
        PlatformException(code: 'NO_VIBRATOR', message: 'nope'),
      );
      expect(f['msg'], 'NO_VIBRATOR nope');
    });
  });

  group('ring buffer', () {
    test('keeps exactly the last 200 lines, oldest first', () {
      for (int i = 0; i < 250; i++) {
        diagW('t', 'n', <String, Object?>{'i': i});
      }
      final List<String> kept = DiagLog.recent;
      expect(DiagLog.capacity, 200);
      expect(kept, hasLength(200));
      expect(kept.first, 'W t n i=50');
      expect(kept.last, 'W t n i=249');
      expect(written, hasLength(250));
    });
  });

  group('verbose gate', () {
    test('a build without LUDO_DIAG has the gate off', () {
      expect(kDiagVerbose, isFalse);
    });

    test('with the gate off, E and W are written and I and D are not', () {
      diagE('a', 'e');
      diagW('a', 'w');
      diagI('a', 'i');
      diagD('a', 'd');
      expect(written, <String>['E a e', 'W a w']);
      expect(DiagLog.recent, <String>['E a e', 'W a w']);
    });

    test('with the gate on, all four levels are written', () {
      DiagLog.verbose = true;
      diagE('a', 'e');
      diagW('a', 'w');
      diagI('a', 'i');
      diagD('a', 'd');
      expect(written, <String>['E a e', 'W a w', 'I a i', 'D a d']);
      expect(levels, DiagLevel.values);
    });

    test('a sink that throws never becomes a second error', () {
      DiagLog.sink = (DiagLevel level, String line) => throw StateError('x');
      expect(() => diagE('a', 'b'), returnsNormally);
      expect(DiagLog.recent, <String>['E a b']);
    });
  });

  group('error handlers', () {
    late FlutterExceptionHandler? savedFlutter;
    late ErrorCallback? savedAsync;

    setUp(() {
      savedFlutter = FlutterError.onError;
      savedAsync = PlatformDispatcher.instance.onError;
    });

    tearDown(() {
      FlutterError.onError = savedFlutter;
      PlatformDispatcher.instance.onError = savedAsync;
      resetDiagHandlersForTest();
    });

    test('a framework error writes one E line and reaches the old handler', () {
      final List<FlutterErrorDetails> before = <FlutterErrorDetails>[];
      FlutterError.onError = before.add;
      installDiagHandlers(verbose: false);

      final FlutterErrorDetails details = FlutterErrorDetails(
        exception: StateError('layout went wrong'),
        stack: StackTrace.fromString(
          '#0      X.y (package:ludo_client/src/board.dart:7:1)',
        ),
        library: 'rendering library',
      );
      FlutterError.onError!(details);

      expect(written, hasLength(1));
      expect(levels.single, DiagLevel.e);
      expect(written.single, startsWith('E flutter error '));
      expect(written.single, contains('err=StateError'));
      expect(written.single, contains('at=src/board.dart:7:1'));
      expect(before, <FlutterErrorDetails>[details]);
    });

    test('an uncaught async error writes one E line and chains', () {
      final List<Object> before = <Object>[];
      PlatformDispatcher.instance.onError = (Object e, StackTrace s) {
        before.add(e);
        return true;
      };
      installDiagHandlers(verbose: false);

      final ArgumentError error = ArgumentError('late');
      final bool handled = PlatformDispatcher.instance.onError!(
        error,
        StackTrace.empty,
      );

      expect(handled, isTrue, reason: 'the old handler decides');
      expect(before, <Object>[error]);
      expect(written, hasLength(1));
      expect(written.single, startsWith('E async uncaught err=ArgumentError'));
    });

    test('with no old async handler the error is left unhandled', () {
      PlatformDispatcher.instance.onError = null;
      installDiagHandlers(verbose: false);
      final bool handled = PlatformDispatcher.instance.onError!(
        StateError('x'),
        StackTrace.empty,
      );
      expect(handled, isFalse);
      expect(written, hasLength(1));
    });

    test('installing twice wraps once', () {
      int calls = 0;
      FlutterError.onError = (_) => calls++;
      installDiagHandlers(verbose: false);
      installDiagHandlers(verbose: false);
      FlutterError.onError!(FlutterErrorDetails(exception: StateError('x')));
      expect(written, hasLength(1));
      expect(calls, 1);
    });

    test('without verbose the handlers do not turn the gate on', () {
      installDiagHandlers(verbose: false);
      expect(DiagLog.verbose, isFalse);
      diagD('a', 'b');
      expect(written, isEmpty);
    });
  });

  group('verbose hooks', () {
    tearDown(resetDiagHandlersForTest);

    FrameTiming frame(int ms) => FrameTiming(
      vsyncStart: 0,
      buildStart: 0,
      buildFinish: 1000,
      rasterStart: 1000,
      rasterFinish: ms * 1000,
      rasterFinishWallTime: ms * 1000,
    );

    test('the frame summary counts frames over 32 ms and then resets', () {
      DiagLog.verbose = true;
      diagJankSummary();
      expect(written, isEmpty, reason: 'no frames, no line');
      diagOnFrameTimings(<FrameTiming>[frame(10), frame(40), frame(90)]);
      diagJankSummary();
      expect(written, <String>[
        'D perf frames total=3 over_32ms=2 worst_ms=90',
      ]);
      diagJankSummary();
      expect(written, hasLength(1), reason: 'counts start again from zero');
    });

    testWidgets('route changes are D lines with kind and depth', (
      WidgetTester tester,
    ) async {
      DiagLog.verbose = true;
      final DiagRouteObserver observer = DiagRouteObserver();
      final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        WidgetsApp(
          navigatorKey: nav,
          color: const Color(0xFF000000),
          navigatorObservers: <NavigatorObserver>[observer],
          onGenerateRoute: (RouteSettings s) => PageRouteBuilder<void>(
            settings: s,
            pageBuilder: (_, _, _) => const SizedBox(),
          ),
        ),
      );
      nav.currentState!.pushNamed('/room/SECRET?x=1');
      await tester.pumpAndSettle();
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      final List<String> routes = written
          .where((String l) => l.startsWith('D ui route'))
          .toList();
      expect(routes, <String>[
        'D ui route op=push kind=PageRouteBuilder route=/ depth=1',
        'D ui route op=push kind=PageRouteBuilder route=/room depth=2',
        'D ui route op=pop kind=PageRouteBuilder route=/room depth=1',
      ]);
      for (final String l in routes) {
        expect(l, isNot(contains('SECRET')));
      }
    });
  });
}
